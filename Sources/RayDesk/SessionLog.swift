import Foundation

final class SessionLog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "raydesk.log", qos: .utility)
    private let url: URL
    private let limit: UInt64
    private let formatter = DateFormatter()
    private var handle: FileHandle?
    private var size: UInt64 = 0

    init(url: URL, limit: UInt64) {
        self.url = url
        self.limit = limit
        formatter.dateFormat = "H:mm:ss"
    }

    func append(_ message: String) {
        let time = Date()
        queue.async { [self] in
            let data = Data("\(formatter.string(from: time)) \(message)\n".utf8)
            do {
                if handle == nil { try openFile() }
                if size > 0, size + UInt64(data.count) > limit {
                    try rotate()
                    try openFile()
                }
                try handle?.write(contentsOf: data)
                size += UInt64(data.count)
            } catch {
                handle = nil
                NSLog("RayDesk log: %@", error.localizedDescription)
            }
        }
    }

    func flush() {
        queue.sync {
            try? handle?.close()
            handle = nil
        }
    }

    private func openFile() throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url, options: .withoutOverwriting)
        }
        let file = try FileHandle(forWritingTo: url)
        size = try file.seekToEnd()
        handle = file
    }

    private func rotate() throws {
        try handle?.close()
        handle = nil
        let previous = url.appendingPathExtension("1")
        if FileManager.default.fileExists(atPath: previous.path) {
            _ = try FileManager.default.replaceItemAt(previous, withItemAt: url)
        } else {
            try FileManager.default.moveItem(at: url, to: previous)
        }
    }
}

let sessionLog: SessionLog? = {
    guard ["Hovera", "RayDesk"].contains(ProcessInfo.processInfo.processName) else { return nil }
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/RayDesk.log")
    return SessionLog(url: url, limit: 32 * 1024 * 1024)
}()

func log(_ message: String) {
    sessionLog?.append(message)
}
