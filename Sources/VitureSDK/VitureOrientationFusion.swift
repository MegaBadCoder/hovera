import Foundation
import simd

/// Ориентация VIO с кратковременным продолжением поворота по гироскопу.
///
/// До первой устойчивой позы используется ориентация SDK без интеграции гироскопа.
/// При потере устойчивости сохраняется относительное вращение по доступным
/// измерениям SDK. Самостоятельное продолжение по гироскопу ограничено во времени.
/// При восстановлении значительное расхождение с новой опорой устраняется плавно.
public struct VitureOrientationFusion: Sendable {
    /// Максимальная длительность поворота по гироскопу без устойчивой позы, секунды.
    public static let maximumGyroDuration = 0.25
    /// Ниже этой угловой скорости гироскоп считается стоящим и уточняется его ноль, рад/с.
    public var biasLearnSpeed = 0.05
    /// Постоянная времени обучения нуля гироскопа, секунды.
    public var biasTimeConstant = 4.0
    /// Время последнего принятого измерения или поворота по гироскопу, секунды.
    public private(set) var lastOrientationTime: Double?

    private struct Reference: Sendable {
        let pose: simd_quatd
        let output: simd_quatd
        let time: Double
    }

    private var orientation: simd_quatd?
    private var bias = SIMD3<Double>.zero
    private var lastUpdate: Double?
    private var lastStableTime: Double?
    private var lastStableRate: SIMD3<Double>?
    private var reference: Reference?
    private var alignment: simd_quatd?
    private var correctionRate = 0.0
    private static let maximumSampleGap = 0.1
    private static let maximumTurnRate = 16.0
    private static let minimumGyroSpeed = 0.02
    private static let motionToleranceFactor = 4.0
    private static let immediateCorrection = 0.5 * Double.pi / 180
    private static let maximumCorrectionRate = 1.0
    private static let correctionTimeConstant = 0.12
    private static let maximumRecoveryStep = 1.0 / 60
    private static let movingCorrectionFraction = 0.04

    public init() {}

    /// Текущий выученный ноль гироскопа, рад/с.
    public var gyroBias: SIMD3<Double> { bias }

    /// Сбрасывает состояние; например при переносе опоры мира.
    public mutating func reset() {
        orientation = nil
        lastUpdate = nil
        lastStableTime = nil
        lastStableRate = nil
        lastOrientationTime = nil
        reference = nil
        alignment = nil
        correctionRate = 0
    }

    /// Возвращает оставшийся допустимый горизонт предсказания в секундах.
    /// - Parameter time: монотонное время кадра в той же шкале, что и `update`.
    /// - Returns: время до окончания окна после устойчивой позы; без неё — ноль.
    public func remainingPredictionTime(at time: Double) -> Double {
        guard let lastStableTime else { return 0 }
        return max(0, min(Self.maximumGyroDuration, lastStableTime + Self.maximumGyroDuration - time))
    }

    /// Добавляет отсчёт и возвращает ориентацию для отрисовки.
    ///
    /// - Parameters:
    ///   - pose: ориентация от VIO, если SDK её отдал.
    ///   - stable: статус устойчивости VIO.
    ///   - gyro: угловая скорость по осям тела, рад/с; `nil`, если IMU ещё не пришёл.
    ///   - time: время отсчёта, секунды.
    ///   - still: голова стоит по гироскопу; в темноте это единственный признак покоя,
    ///     потому что VIO там может быть неустойчив постоянно.
    /// - Returns: ориентация для кадра.
    public mutating func update(pose: simd_quatd?, stable: Bool, gyro: SIMD3<Double>?, time: Double,
                                still: Bool = false) -> simd_quatd? {
        guard time.isFinite, time >= (lastUpdate ?? time) else { return orientation }
        let previousTime = lastUpdate ?? time
        let dt = max(0, min(Self.maximumSampleGap, time - previousTime))
        lastUpdate = time
        let pose = pose.flatMap { abs(simd_length_squared($0.vector) - 1) < 0.001 ? simd_normalize($0) : nil }
        let gyro = gyro.flatMap { length($0) <= Self.maximumTurnRate ? $0 : nil }

        if let gyro, dt > 0, (stable || still), length(gyro) < biasLearnSpeed {
            let alpha = 1 - exp(-dt / max(0.01, biasTimeConstant))
            bias += (gyro - bias) * alpha
        }

        let rate = gyro.map { $0 - bias }
        if let pose, stable {
            if let lastStableTime, let orientation,
               previousTime > lastStableTime || time - lastStableTime > Self.maximumSampleGap,
               !consistentTurn(pose, rate: rate, from: previousTime, to: time) {
                let expected = Self.advanced(orientation, rate: rate, duration: min(dt, Self.maximumRecoveryStep))
                let difference = simd_normalize(expected * pose.inverse)
                alignment = Self.angle(difference) > Self.immediateCorrection ? difference : nil
                correctionRate = 0
            }
            let output = align(pose, dt: min(dt, Self.maximumRecoveryStep), rate: rate)
            orientation = output
            lastOrientationTime = time
            lastStableTime = time
            lastStableRate = rate
            reference = Reference(pose: pose, output: output, time: time)
            return output
        }

        guard let lastStableTime else {
            if let pose {
                orientation = pose
                lastOrientationTime = time
            }
            return orientation
        }
        guard let current = orientation else { return nil }

        if let reference, let pose, time - reference.time <= Self.maximumSampleGap {
            let delta = simd_normalize(reference.pose.inverse * pose)
            let angle = Self.angle(delta)
            if angle > 1e-9, Self.plausible(delta, angle: angle, rate: rate, duration: time - reference.time) {
                let output = simd_normalize(reference.output * delta)
                orientation = output
                lastOrientationTime = time
                self.reference = Reference(pose: pose, output: output, time: time)
                return output
            }
            if angle > 1e-9 || (rate.map { length($0) } ?? 0) < Self.minimumGyroSpeed { self.reference = nil }
        } else if let reference, time - reference.time > Self.maximumSampleGap {
            self.reference = nil
        }
        let integrationEnd = min(time, lastStableTime + Self.maximumGyroDuration)
        let integrationTime = max(0, integrationEnd - (time - dt))
        let output = Self.advanced(current, rate: rate, duration: integrationTime)
        if rate != nil, integrationTime > 0 {
            orientation = output
            lastOrientationTime = integrationEnd
        }
        if reference == nil, let pose { reference = Reference(pose: pose, output: output, time: time) }
        return output
    }

    private func consistentTurn(_ pose: simd_quatd, rate: SIMD3<Double>?, from start: Double, to end: Double) -> Bool {
        let dt = end - start
        guard start == lastStableTime, dt <= Self.maximumGyroDuration, let reference,
              let lastStableRate, let rate, length(rate - lastStableRate) < 0.2 else { return false }
        let mean = (lastStableRate + rate) * 0.5
        guard length(mean) >= Self.minimumGyroSpeed else { return false }
        let expected = Self.advanced(reference.pose, rate: mean, duration: dt)
        return Self.angle(expected * pose.inverse) < Self.immediateCorrection + 0.1 * length(mean) * dt
    }

    private static func advanced(_ orientation: simd_quatd, rate: SIMD3<Double>?, duration: Double) -> simd_quatd {
        guard let rate, duration > 0 else { return orientation }
        let speed = length(rate)
        guard speed * duration > 1e-9 else { return orientation }
        return simd_normalize(orientation * simd_quatd(angle: speed * duration, axis: rate / speed))
    }

    private static func angle(_ delta: simd_quatd) -> Double {
        2 * atan2(length(delta.imag), abs(delta.real))
    }

    private static func plausible(_ delta: simd_quatd, angle: Double, rate: SIMD3<Double>?, duration: Double) -> Bool {
        guard duration > 0, angle <= maximumTurnRate * duration else { return false }
        guard let rate else { return true }
        let speed = length(rate)
        let predictedAngle = speed * duration
        let axis = delta.real < 0 ? -delta.imag : delta.imag
        return speed >= minimumGyroSpeed && dot(axis, rate) > 0.5 * length(axis) * speed
            && angle >= predictedAngle / motionToleranceFactor
            && angle <= predictedAngle * motionToleranceFactor + 0.001
    }

    private mutating func align(_ pose: simd_quatd, dt: Double, rate: SIMD3<Double>?) -> simd_quatd {
        guard let alignment else { return pose }
        let angle = Self.angle(alignment)
        guard angle > 1e-7 else {
            self.alignment = nil
            return pose
        }
        let speed = rate.map { length($0) } ?? 0
        let rest = max(0, 1 - speed / 0.05)
        let limit = min(Self.maximumCorrectionRate, Self.movingCorrectionFraction * speed + rest * rest)
        correctionRate = min(limit, correctionRate + 4 * dt)
        let fraction = min(1 - exp(-dt / Self.correctionTimeConstant), correctionRate * dt / angle)
        let correction = simd_slerp(alignment, simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), fraction)
        self.alignment = correction
        return simd_normalize(correction * pose)
    }
}
