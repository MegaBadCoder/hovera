import Foundation
import simd

private let maxPitch = 80 * Double.pi / 180
private let minDistance = 0.4
private let maxDistance = 6.0
private let minWidth = 0.2
private let maxWidth = 5.0
private let defaultGap = 2 * Double.pi / 180

private func wrap(_ angle: Double) -> Double {
    atan2(sin(angle), cos(angle))
}

/// Пространственная сцена: позы виртуальных экранов вокруг головы, не более `maxScreens`.
public final class SpatialScene {
    public let maxScreens = 4
    public private(set) var screens: [ScreenPose] {
        willSet {
            focus = nil
            swapSource = nil
        }
    }
    public private(set) var grabbed: Int?
    /// Индекс первого экрана для обмена взглядом; `nil`, если выбор не начат.
    public private(set) var swapSource: Int?

    /// Выбирает первый экран или обменивает его со вторым. Повторный выбор первого отменяет обмен.
    /// Отсутствующее попадание сохраняет выбор. Возвращает `true` только после обмена.
    @discardableResult
    public func selectSwapTarget(_ index: Int?) -> Bool {
        guard let index, screens.indices.contains(index) else { return false }
        guard let source = swapSource else {
            grabbed = nil
            swapSource = index
            return false
        }
        swapSource = nil
        return swapScreens(source, index)
    }

    /// Отменяет ожидание второго экрана, не меняя раскладку.
    public func cancelSwap() {
        swapSource = nil
    }

    /// Временная увеличенная панель; `nil` означает обычную раскладку.
    public private(set) var focus: ScreenFocus?

    /// Показывает увеличенную панель `index`; исходные позы и их сериализация не меняются.
    public func beginFocus(_ index: Int, uv: SIMD2<Double>, head: simd_quatd, origin: SIMD3<Double>) {
        guard screens.indices.contains(index) else { return }
        grabbed = nil
        cancelSwap()
        focus = ScreenFocus(screen: index, source: screens[index], uv: uv, head: head, origin: origin)
    }

    /// Возвращает обычную раскладку.
    public func endFocus() {
        focus = nil
    }

    /// Меняет пространственные места двух панелей, сохраняя их соотношения сторон; отпускает захват.
    /// Возвращает `false` для отсутствующих или одинаковых индексов.
    @discardableResult
    public func swapScreens(_ first: Int, _ second: Int) -> Bool {
        guard screens.indices.contains(first), screens.indices.contains(second), first != second else { return false }
        let firstAspect = screens[first].aspect
        let secondAspect = screens[second].aspect
        screens.swapAt(first, second)
        screens[first].aspect = firstAspect
        screens[second].aspect = secondAspect
        grabbed = nil
        return true
    }

    private var grabOffset = (yaw: 0.0, pitch: 0.0)

    public init(screens: [ScreenPose]) {
        precondition((1...4).contains(screens.count), "количество экранов должно быть от 1 до 4")
        self.screens = screens
    }

    /// Раскладка по умолчанию: `count` экранов дистанцией 1.5 м и шириной 1 м,
    /// расположенных в ряд по центру взгляда с зазором 2° между угловыми краями.
    public static func defaultLayout(count: Int, aspect: Double) -> [ScreenPose] {
        let distance = 1.5
        let width = 1.0
        let angularWidth = 2 * atan(width / 2 / distance)
        let leftEdge = (Double(count) * angularWidth + Double(count - 1) * defaultGap) / 2
        return (0..<count).map { index in
            let yaw = leftEdge - angularWidth / 2 - Double(index) * (angularWidth + defaultGap)
            return ScreenPose(yaw: yaw, pitch: 0, distance: distance, width: width, aspect: aspect)
        }
    }

    /// Добавляет экран в направлении взгляда, копируя дистанцию/ширину/aspect последнего экрана.
    ///
    /// - Returns: `false`, если уже достигнут `maxScreens`.
    @discardableResult
    public func addScreen(head: simd_quatd) -> Bool {
        guard screens.count < maxScreens else { return false }
        let gaze = head.yawPitch
        let last = screens[screens.count - 1]
        screens.append(ScreenPose(yaw: gaze.yaw, pitch: gaze.pitch, distance: last.distance, width: last.width, aspect: last.aspect))
        return true
    }

    /// Удаляет последний экран.
    ///
    /// - Returns: `false`, если остался только один экран.
    @discardableResult
    public func removeLastScreen() -> Bool {
        guard screens.count > 1 else { return false }
        let removedIndex = screens.count - 1
        screens.removeLast()
        if grabbed == removedIndex {
            grabbed = nil
        }
        return true
    }

    /// Ставит экран `index` в направлении взгляда и снимает поворот в плоскости.
    public func place(_ index: Int, head: simd_quatd) {
        let gaze = head.yawPitch
        screens[index].yaw = gaze.yaw
        screens[index].pitch = gaze.pitch
        screens[index].roll = 0
    }

    /// Захватывает или отпускает экран `index` под текущим взглядом.
    public func toggleGrab(_ index: Int, head: simd_quatd) {
        endFocus()
        cancelSwap()
        if grabbed == index {
            grabbed = nil
            return
        }
        let gaze = head.yawPitch
        grabOffset = (wrap(screens[index].yaw - gaze.yaw), screens[index].pitch - gaze.pitch)
        grabbed = index
    }

    /// Берёт экран `index` и сразу ставит его в центр взгляда: смещение захвата нулевое, поэтому
    /// при движении головы экран остаётся ровно перед глазами. Расстояние, ширина и поворот в
    /// плоскости не меняются.
    ///
    /// - Parameters:
    ///   - index: номер экрана.
    ///   - head: ориентация головы в момент захвата.
    public func grabCentered(_ index: Int, head: simd_quatd) {
        guard screens.indices.contains(index) else { return }
        endFocus()
        cancelSwap()
        let gaze = head.yawPitch
        screens[index].yaw = gaze.yaw
        screens[index].pitch = min(maxPitch, max(-maxPitch, gaze.pitch))
        grabOffset = (0, 0)
        grabbed = index
    }

    /// Обновляет позу захваченного экрана по текущему взгляду.
    public func tick(head: simd_quatd) {
        guard let grabbed else { return }
        let gaze = head.yawPitch
        screens[grabbed].yaw = gaze.yaw + grabOffset.yaw
        screens[grabbed].pitch = min(maxPitch, max(-maxPitch, gaze.pitch + grabOffset.pitch))
    }

    /// Выстраивает все экраны в ряд по центру взгляда, как в `defaultLayout`, сохраняя
    /// их количество и соотношение сторон. Начало луча взгляда `origin` задано в метрах.
    /// Сбрасывает индивидуальные повороты и отпускает захваченный экран.
    public func gatherInFront(head: simd_quatd, origin: SIMD3<Double> = .zero) {
        let gaze = head.yawPitch
        let layout = SpatialScene.defaultLayout(count: screens.count, aspect: screens[0].aspect)
        for index in screens.indices {
            var panel = layout[index]
            panel.yaw += gaze.yaw
            panel.pitch = gaze.pitch
            panel.aspect = screens[index].aspect
            screens[index] = translated(panel, by: origin)
        }
        grabbed = nil
    }

    /// Ставит все экраны дугой вплотную друг к другу, сохраняя их порядок слева направо.
    ///
    /// Средний экран встаёт по направлению взгляда на медианном расстоянии, без поворотов в
    /// плоскости и вокруг вертикали; остальные крепятся к соседям краями способом `join`.
    /// При `.hinge` это тройной монитор: все экраны получают ширину среднего и стоят вертикально,
    /// поэтому стыки ровные по всей длине и боковые не перекашиваются. При `.gaze` ширины
    /// сохраняются, наклон у всех — как у среднего. Отпускает захваченный экран.
    /// Зазор `margin` задаётся в метрах виртуального пространства, по умолчанию 0.
    public func arrangeInArc(head: simd_quatd, join: ScreenJoin, margin: Double = 0) {
        let gaze = head.yawPitch
        let distances = screens.map(\.distance).sorted()
        let order = screens.indices.sorted { wrap(screens[$0].yaw - gaze.yaw) > wrap(screens[$1].yaw - gaze.yaw) }
        let middle = order.count / 2
        let anchor = order[middle]
        screens[anchor].yaw = gaze.yaw
        screens[anchor].pitch = gaze.pitch
        screens[anchor].distance = distances[distances.count / 2]
        screens[anchor].roll = 0
        screens[anchor].pan = 0
        if join == .hinge {
            screens[anchor].tilt = gaze.pitch
            for index in screens.indices {
                screens[index].width = screens[anchor].width
            }
        }
        for position in stride(from: middle - 1, through: 0, by: -1) {
            screens[order[position]] = attached(screens[order[position]], to: screens[order[position + 1]], on: .left, join: join, margin: margin)
        }
        for position in (middle + 1)..<order.count {
            screens[order[position]] = attached(screens[order[position]], to: screens[order[position - 1]], on: .right, join: join, margin: margin)
        }
        grabbed = nil
    }

    /// Собирает соседние экраны вокруг `anchor`, сохраняя его размеры.
    /// Если задано положение зрителя `gridOrigin` в метрах и центр сетки попадает
    /// на выбранный экран, выравнивает его по сетке. В остальных случаях сохраняет позу.
    /// Выбранный экран становится средним; остальные сохраняют взаимный порядок
    /// вдоль его горизонтальной оси и стыкуются способом `join`. Захват отпускается.
    /// Зазор `margin` задаётся в метрах виртуального пространства, по умолчанию 0.
    public func arrangeInArc(around anchor: Int, join: ScreenJoin, margin: Double = 0,
                             gridOrigin: SIMD3<Double>? = nil) {
        guard screens.indices.contains(anchor) else { return }
        if let origin = gridOrigin,
           screens[anchor].intersect(rayDirection: SIMD3(0, 0, -1), rayOrigin: origin) != nil {
            let centered = gridPanel(screens[anchor], from: origin)
            screens = screens.map { translated($0, by: -origin) }
            screens[anchor] = centered
            attachNeighbors(around: anchor, join: join, margin: margin)
            screens = screens.map { translated($0, by: origin) }
            return
        }
        attachNeighbors(around: anchor, join: join, margin: margin)
    }

    private func attachNeighbors(around anchor: Int, join: ScreenJoin, margin: Double) {
        let fixed = screens[anchor]
        var order = screens.indices.filter { $0 != anchor }.sorted {
            let lhs = dot(screens[$0].center - fixed.center, fixed.right)
            let rhs = dot(screens[$1].center - fixed.center, fixed.right)
            return lhs == rhs ? $0 < $1 : lhs < rhs
        }
        let middle = screens.count / 2
        order.insert(anchor, at: middle)
        for position in stride(from: middle - 1, through: 0, by: -1) {
            screens[order[position]] = attached(screens[order[position]], to: screens[order[position + 1]], on: .left, join: join, margin: margin)
        }
        for position in (middle + 1)..<order.count {
            screens[order[position]] = attached(screens[order[position]], to: screens[order[position - 1]], on: .right, join: join, margin: margin)
        }
        grabbed = nil
        endFocus()
        cancelSwap()
    }

    /// Поворачивает прямоугольник экрана вокруг нормали через его центр.
    /// - Parameters:
    ///   - index: индекс экрана; отсутствующий индекс игнорируется.
    ///   - angle: угол в радианах, положительный — против часовой стрелки со стороны зрителя.
    /// Положение центра, нормаль и размеры сохраняются; поворачивается также содержимое экрана.
    public func rotateInPlane(_ index: Int, by angle: Double) {
        guard screens.indices.contains(index), angle.isFinite else { return }
        var pose = screens[index]
        let rotation = simd_quatd(angle: angle, axis: pose.normal)
        let rotated = ScreenPose(center: pose.center, right: rotation.act(pose.right), up: rotation.act(pose.up),
                                 width: pose.width, aspect: pose.aspect)
        pose.tilt = rotated.tilt
        pose.roll = rotated.roll
        pose.pan = rotated.pan
        screens[index] = pose
    }

    /// Наклоняет все экраны вместе на `angle` (плюс — верх от зрителя), каждый вокруг своей
    /// горизонтальной оси; наклон каждого ограничен ±60°.
    public func tiltAll(by angle: Double) {
        for index in screens.indices {
            screens[index] = tilted(screens[index], by: angle)
        }
    }

    /// Поворачивает экран `index` вокруг вертикали на `angle` — см. `turned(_:among:by:)`.
    public func turn(_ index: Int, by angle: Double) {
        screens[index] = turned(index, among: screens, by: angle)
    }

    /// Изменяет дистанцию экрана `index`, умножая на `factor`, в пределах 0.4…6 м.
    public func adjustDistance(_ index: Int, by factor: Double) {
        screens[index].distance = min(maxDistance, max(minDistance, screens[index].distance * factor))
    }

    /// Изменяет ширину экрана `index`, умножая на `factor`, в пределах 0.2…5 м.
    public func adjustWidth(_ index: Int, by factor: Double) {
        screens[index].width = min(maxWidth, max(minWidth, screens[index].width * factor))
    }

    /// Поворачивает всю раскладку вокруг вертикали.
    ///
    /// Нужен, когда мир нельзя повернуть фильтром: на VITURE ориентацию задаёт VIO
    /// очков, и поворот фильтра на картинку не влияет — двигать надо сами экраны.
    ///
    /// - Parameter angle: угол, радианы, плюс — влево.
    public func rotateWorld(by angle: Double) {
        for index in screens.indices {
            screens[index].yaw = wrap(screens[index].yaw + angle)
        }
        grabOffset.yaw = wrap(grabOffset.yaw + angle)
    }

    /// Средний курс раскладки — куда смотрит её центр.
    public var centerYaw: Double {
        guard !screens.isEmpty else { return 0 }
        let sumSin = screens.reduce(0.0) { $0 + sin($1.yaw) } / Double(screens.count)
        let sumCos = screens.reduce(0.0) { $0 + cos($1.yaw) } / Double(screens.count)
        return atan2(sumSin, sumCos)
    }

    /// Сдвигает экран `index` на `yaw` влево и `pitch` вверх от его текущего направления.
    ///
    /// Захваченный экран сдвигается вместе со смещением захвата: без этого следующий `tick`
    /// вернул бы его к прежнему месту относительно взгляда.
    ///
    /// - Parameters:
    ///   - index: номер экрана.
    ///   - yaw: сдвиг по горизонтали, радианы, плюс — влево.
    ///   - pitch: сдвиг по вертикали, радианы, плюс — вверх; наклон ограничен ±80°.
    public func nudge(_ index: Int, yaw: Double, pitch: Double) {
        guard screens.indices.contains(index) else { return }
        screens[index].yaw = wrap(screens[index].yaw + yaw)
        screens[index].pitch = min(maxPitch, max(-maxPitch, screens[index].pitch + pitch))
        if grabbed == index {
            grabOffset = (wrap(grabOffset.yaw + yaw), grabOffset.pitch + pitch)
        }
    }

    /// Напрямую заменяет позу экрана `index` (используется при перетаскивании мышью в приложении).
    public func setPose(_ index: Int, _ pose: ScreenPose) {
        screens[index] = pose
    }

    /// Кодирует позы экранов в JSON.
    public func encoded() -> Data {
        try! JSONEncoder().encode(screens)
    }

    /// Декодирует позы экранов из JSON.
    ///
    /// - Returns: декодированные позы (не более `maxScreens`, лишние отбрасываются), либо
    ///   `defaultLayout(count:aspect:)`, если `data` отсутствует, не декодируется или пуст.
    public static func decode(_ data: Data?, default count: Int, aspect: Double) -> [ScreenPose] {
        guard let data, let decoded = try? JSONDecoder().decode([ScreenPose].self, from: data), !decoded.isEmpty else {
            return defaultLayout(count: count, aspect: aspect)
        }
        return Array(decoded.prefix(4))
    }
}
