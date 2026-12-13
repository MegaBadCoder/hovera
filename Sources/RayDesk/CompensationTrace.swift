import Foundation

final class CompensationTrace {
    static let configured: CompensationTrace? = {
        guard let path = ProcessInfo.processInfo.environment["HOVERA_COMPENSATION_TRACE"], !path.isEmpty else { return nil }
        return CompensationTrace(url: URL(fileURLWithPath: path), duration: 45)
    }()

    static var active: CompensationTrace? {
        guard let configured else { return nil }
        configured.lock.lock()
        defer { configured.lock.unlock() }
        return configured.finished ? nil : configured
    }

    private static let columns = [
        "read_time", "source_time", "target_time", "used_horizon", "maximum_horizon", "stable", "epoch", "sync", "adaptive",
        "rest_smoothing", "rest_correction", "scanout_duration", "bottom_to_top", "vertical_fov", "display_width", "display_height",
        "position_x", "position_y", "position_z",
        "raw_qx", "raw_qy", "raw_qz", "raw_qw", "command_qx", "command_qy", "command_qz", "command_qw",
        "top_qx", "top_qy", "top_qz", "top_qw", "bottom_qx", "bottom_qy", "bottom_qz", "bottom_qw",
        "omega_x", "omega_y", "omega_z", "frame_created", "gyro_x", "gyro_y", "gyro_z",
        "imu_time", "imu_native_time", "imu_arrival_time", "trusted_gyro", "presented_time"
    ]

    private let url: URL
    private let duration: Double
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "raydesk.compensation-trace", qos: .utility)
    private var rows: [[Double]] = []
    private var started = false
    private var finished = false

    init(url: URL, duration: Double) {
        self.url = url
        self.duration = duration
        rows.reserveCapacity(6000)
    }

    func record(_ values: [Double]) {
        precondition(values.count == Self.columns.count)
        lock.lock()
        guard !finished else { lock.unlock(); return }
        let armTimer = !started
        started = true
        rows.append(values)
        let full = rows.count >= 12000
        lock.unlock()
        if armTimer { queue.asyncAfter(deadline: .now() + duration) { [self] in finish() } }
        if full { queue.async { [self] in finish() } }
    }

    private func finish() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let captured = rows
        rows = []
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = ([Self.columns.joined(separator: ",")] + captured.map {
                $0.map { String($0) }.joined(separator: ",")
            }).joined(separator: "\n") + "\n"
            guard !FileManager.default.fileExists(atPath: url.path) else {
                NSLog("RayDesk compensation trace: destination already exists")
                return
            }
            try Data(text.utf8).write(to: url, options: .atomic)
            NSLog("RayDesk compensation trace: %d rows saved to %@", captured.count, url.path)
        } catch {
            NSLog("RayDesk compensation trace failed: %@", String(describing: error))
        }
    }
}
