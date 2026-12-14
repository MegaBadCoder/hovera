import Foundation

/// Поправка между заявленным временем кадра и моментом, когда кадр показан.
///
/// Дисплейному линку известен только заявленный момент (`CADisplayLink.targetTimestamp`):
/// когда система собирается показать кадр. Фактическое время показа сообщает Metal в
/// `MTLDrawable.presentedHandler`. Разница между ними — та задержка, которую надо
/// предсказывать в ориентации, чтобы картинка совпала с головой.
///
/// Измерения приходят с фонового потока Metal, поэтому класс потокобезопасен.
public final class PresentationClock: @unchecked Sendable {
    /// Наибольшая поправка, которая принимается в расчёт, секунды.
    ///
    /// Задержка композитора на дисплее очков доходит до 30 мс и больше; меньший
    /// потолок просто скрывал реальное значение от предсказания.
    public let maxOffset: Double
    /// Доля нового измерения в сглаженной поправке.
    public let smoothing: Double

    private let lock = NSLock()
    private var measured: Double?
    private var cadence: DisplayLinkSamples?

    private struct DisplayLinkSamples {
        let period: Double
        private var lastTarget: Double?
        private var previous: Double?
        private var older: Double?

        init(period: Double) { self.period = period }

        mutating func update(target: Double, offset: Double, estimate: Double?) -> Double? {
            guard lastTarget.map({ target > $0 }) ?? true else { return estimate }
            if let lastTarget, target - lastTarget >= 0.1 {
                previous = nil
                older = nil
            }
            defer {
                lastTarget = target
                older = previous
                previous = offset
            }
            guard let previous, let older else { return estimate }
            let median = min(max(older, previous), max(min(older, previous), offset))
            guard let estimate else { return median }
            let limit = period * 0.1
            return estimate + min(limit, max(-limit, (median - estimate) * 0.25))
        }
    }

    /// - Parameters:
    ///   - maxOffset: потолок поправки, секунды.
    ///   - smoothing: доля нового измерения в сглаженной поправке, 0…1.
    public init(maxOffset: Double = 0.060, smoothing: Double = 0.1) {
        self.maxOffset = maxOffset
        self.smoothing = smoothing
    }

    convenience init(refreshPeriod: Double?) {
        self.init()
        if let refreshPeriod, refreshPeriod.isFinite, refreshPeriod > 0 {
            cadence = DisplayLinkSamples(period: refreshPeriod)
        }
    }

    /// Сглаженная поправка, секунды; `nil`, пока не пришло ни одного измерения.
    public var offset: Double? {
        lock.lock()
        defer { lock.unlock() }
        return measured
    }

    /// Добавляет измерение.
    ///
    /// - Parameters:
    ///   - target: время, на которое кадр заявлял дисплейный линк, секунды.
    ///   - presented: время, в которое кадр фактически показан, секунды; ноль означает отсутствие показа и игнорируется.
    public func observe(target: Double, presented: Double) {
        guard target.isFinite, presented.isFinite, presented > 0 else { return }
        let sample = min(maxOffset, max(0, presented - target))
        lock.lock()
        if cadence != nil {
            measured = cadence?.update(target: target, offset: sample, estimate: measured)
        } else {
            measured = measured.map { $0 + (sample - $0) * smoothing } ?? sample
        }
        lock.unlock()
    }

    /// Время, к которому кадр будет показан, если его начать рисовать на `target`.
    ///
    /// Пока измерений не было, возвращает `target`: поведение без измерения.
    public func presentTime(target: Double) -> Double {
        target + (offset ?? 0)
    }
}
