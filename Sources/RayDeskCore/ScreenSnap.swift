import Foundation
import simd

/// Боковая сторона экрана.
public enum ScreenSide: Sendable {
    case left, right

    var sign: Double { self == .right ? 1 : -1 }
    var opposite: ScreenSide { self == .right ? .left : .right }
}

/// Как соседние экраны стыкуются краями.
public enum ScreenJoin: String, CaseIterable, Sendable {
    /// Стык по взгляду: экраны встают вплотную по углу поворота, с общей высотой, расстоянием
    /// и наклоном; остаются ровными, но при наклоне верх и низ стыка слегка расходятся.
    case gaze
    /// Стык петлёй: экран поворачивается вокруг края соседа, край общий по всей длине;
    /// боковые экраны наклонённой дуги чуть поворачиваются в своей плоскости.
    case hinge
}

/// Итог прилипания. Сосед отсутствует при свободном движении и при привязке к центру сетки.
public struct SnapResult: Equatable, Sendable {
    public var pose: ScreenPose
    public var neighbor: Int?
}

/// Половина угловой ширины экрана по горизонтали, видимая из головы, радианы.
public func horizontalHalfAngle(_ pose: ScreenPose) -> Double {
    atan(pose.width / 2 / (pose.distance * cos(pose.pitch)))
}

/// Середина бокового края экрана в мировых осях, метры.
public func edgeMidpoint(_ pose: ScreenPose, _ side: ScreenSide) -> SIMD3<Double> {
    pose.center + pose.right * (side.sign * pose.width / 2)
}

/// Ставит экран вплотную к стороне `side` соседа.
///
/// При стыке `.gaze` экран встаёт рядом по углу поворота и берёт у соседа высоту взгляда,
/// расстояние и наклон, без поворотов в плоскости и вокруг вертикали. При стыке `.hinge`
/// экран поворачивается вокруг края соседа, как створка на петле, пока не посмотрит на голову:
/// общий край совпадает по всей длине. Ширина и соотношение сторон экрана сохраняются.
///
/// - Parameters:
///   - pose: экран, который прикрепляется.
///   - neighbour: экран, к которому прикрепляется.
///   - side: сторона соседа, к которой прикрепляется экран.
///   - join: способ стыковки.
///   - margin: неотрицательный зазор в метрах виртуального пространства; по умолчанию 0.
public func attached(_ pose: ScreenPose, to neighbour: ScreenPose, on side: ScreenSide, join: ScreenJoin, margin: Double = 0) -> ScreenPose {
    let margin = margin.isFinite ? max(0, margin) : 0
    switch join {
    case .gaze:
        var result = pose
        result.pitch = neighbour.pitch
        result.distance = neighbour.distance
        result.tilt = neighbour.tilt
        result.roll = 0
        result.pan = 0
        result.yaw = neighbour.yaw - side.sign * (horizontalHalfAngle(neighbour) + horizontalHalfAngle(result))
        guard margin > 0 else { return result }
        return translated(result, by: neighbour.right * (side.sign * margin))
    case .hinge:
        let hinge = edgeMidpoint(neighbour, side) + neighbour.right * (side.sign * margin)
        let right = neighbour.right
        let toward = neighbour.normal
        let s = side.sign
        let er = dot(hinge, right)
        let en = dot(hinge, toward)
        let ratio = max(-1, min(1, -s * pose.width / 2 / hypot(er, en)))
        let alpha = atan2(en, er)
        let turn = [acos(ratio) - alpha, -acos(ratio) - alpha].map { remainder($0, 2 * .pi) }.min { abs($0) < abs($1) }!
        let newRight = right * cos(turn) - toward * sin(turn)
        let center = hinge + newRight * (s * pose.width / 2)
        return ScreenPose(center: center, right: newRight, up: neighbour.up, width: pose.width, aspect: pose.aspect)
    }
}

func translated(_ pose: ScreenPose, by offset: SIMD3<Double>) -> ScreenPose {
    if offset == .zero { return pose }
    return ScreenPose(center: pose.center + offset, right: pose.right, up: pose.up,
                      width: pose.width, aspect: pose.aspect)
}

func gridPanel(_ pose: ScreenPose, from origin: SIMD3<Double>) -> ScreenPose {
    ScreenPose(yaw: 0, pitch: 0, distance: length(pose.center - origin), width: pose.width, aspect: pose.aspect)
}

private func snapCandidates(_ pose: ScreenPose, to neighbour: ScreenPose, join: ScreenJoin, margin: Double) -> [ScreenPose] {
    var candidates: [ScreenPose] = []
    for side in [ScreenSide.left, .right] {
        let base = attached(pose, to: neighbour, on: side, join: join, margin: margin)
        candidates.append(base)
        for vertical in [-1.0, 1.0] {
            let target = edgeMidpoint(neighbour, side) + neighbour.up * (vertical * neighbour.height / 2)
                + neighbour.right * (side.sign * margin)
            let source = edgeMidpoint(base, side.opposite) + base.up * (vertical * base.height / 2)
            candidates.append(translated(base, by: target - source))
            let diagonalSource = edgeMidpoint(base, side.opposite) - base.up * (vertical * base.height / 2)
            candidates.append(translated(base, by: target + neighbour.up * (vertical * margin) - diagonalSource))
        }
    }
    for vertical in [-1.0, 1.0] {
        for horizontal in [0.0, -1.0, 1.0] {
            let center = neighbour.center
                + neighbour.up * (vertical * ((neighbour.height + pose.height) / 2 + margin))
                + neighbour.right * (horizontal * (neighbour.width - pose.width) / 2)
            candidates.append(ScreenPose(center: center, right: neighbour.right, up: neighbour.up,
                                         width: pose.width, aspect: pose.aspect))
        }
    }
    return candidates
}

/// Привязывает экран к соседу сбоку, сверху, снизу или по диагонали, выравнивая края и углы.
/// Размеры перемещаемого экрана сохраняются. Выбирается ближайшая целевая поза по направлению
/// на центр от зрителя. За пределами порога или при отключении поза не меняется.
/// - Parameters:
///   - pose: свободная поза перемещаемого экрана.
///   - index: индекс экрана в `screens`, исключаемый из поиска соседей.
///   - screens: позы всех экранов.
///   - threshold: максимальное угловое смещение центра при привязке, радианы.
///   - join: способ боковой стыковки; вертикальный стек сохраняет ориентацию соседа.
///   - margin: зазор по осям соседа в метрах; отрицательные и нечисловые значения заменяются нулём.
///   - enabled: разрешает автоматическое прилипание; по умолчанию включено.
///   - gridOrigin: положение зрителя в метрах для привязки к свободному центру сетки.
///     Порог проверяется по каждой оси. При `nil` доступны только стыки с соседями.
public func snapped(_ pose: ScreenPose, index: Int, among screens: [ScreenPose], threshold: Double,
                    join: ScreenJoin, margin: Double = 0, enabled: Bool = true,
                    gridOrigin: SIMD3<Double>? = nil) -> SnapResult {
    guard enabled, threshold.isFinite, threshold > 0 else { return SnapResult(pose: pose, neighbor: nil) }
    if let origin = gridOrigin {
        let delta = pose.center - origin
        if delta.z < 0, atan2(abs(delta.x), -delta.z) < threshold, atan2(abs(delta.y), -delta.z) < threshold,
           !screens.indices.contains(where: {
               $0 != index && screens[$0].intersect(rayDirection: SIMD3(0, 0, -1), rayOrigin: origin) != nil
           }) {
            return SnapResult(pose: translated(gridPanel(pose, from: origin), by: origin), neighbor: nil)
        }
    }
    let origin = gridOrigin ?? .zero
    let localPose = translated(pose, by: -origin)
    let margin = margin.isFinite ? max(0, margin) : 0
    var best: (gap: Double, pose: ScreenPose, neighbor: Int)?
    for (other, neighbour) in screens.enumerated() where other != index {
        for candidate in snapCandidates(localPose, to: translated(neighbour, by: -origin), join: join, margin: margin) {
            let gap = acos(max(-1, min(1, dot(normalize(localPose.center), normalize(candidate.center)))))
            guard gap < threshold, gap + 1e-10 < (best?.gap ?? .infinity) else { continue }
            best = (gap, candidate, other)
        }
    }
    guard let best else { return SnapResult(pose: pose, neighbor: nil) }
    return SnapResult(pose: translated(best.pose, by: origin), neighbor: best.neighbor)
}

/// Поворачивает экран вокруг вертикали на `angle` (плюс — лицо экрана влево).
///
/// Если боковой край экрана совпадает с краем соседа (стык петлёй), экран поворачивается
/// вокруг этого общего края и стык не расходится; иначе — вокруг своей вертикальной оси
/// через центр.
///
/// - Parameters:
///   - index: индекс экрана в `screens`.
///   - screens: позы всех экранов.
///   - angle: угол поворота, радианы.
public func turned(_ index: Int, among screens: [ScreenPose], by angle: Double) -> ScreenPose {
    let pose = screens[index]
    var pivot = pose.center
    search: for (other, neighbour) in screens.enumerated() where other != index {
        for side in [ScreenSide.left, .right] {
            let shared = edgeMidpoint(pose, side)
            if length(shared - edgeMidpoint(neighbour, side.opposite)) < 0.005,
               abs(dot(pose.up, neighbour.up)) > 0.9999 {
                pivot = shared
                break search
            }
        }
    }
    let spin = simd_quatd(angle: angle, axis: pose.up)
    return ScreenPose(center: pivot + spin.act(pose.center - pivot), right: spin.act(pose.right), up: pose.up,
                      width: pose.width, aspect: pose.aspect)
}
