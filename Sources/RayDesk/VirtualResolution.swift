import Foundation
import RayDeskLocalization

enum VirtualResolution: String, CaseIterable {
    case tv = "960x540@2"
    case large = "1280x720@2"
    case medium = "1440x810@2"
    case reading = "1600x900@2"
    case retina = "1920x1080@2"
    case standard = "1920x1080"
    case spacious = "2560x1440"
    case ultraHD = "3840x2160"

    var width: Int {
        switch self {
        case .tv: 960
        case .large: 1280
        case .medium: 1440
        case .reading: 1600
        case .retina, .standard: 1920
        case .spacious: 2560
        case .ultraHD: 3840
        }
    }

    var height: Int { width * 9 / 16 }
    var scale: Int {
        switch self {
        case .standard, .spacious, .ultraHD: 1
        default: 2
        }
    }
    var pixelWidth: Int { width * scale }
    var pixelHeight: Int { height * scale }
    var percent: Int { Int((100 * Double(Self.standard.width) / Double(width)).rounded()) }
    var dimensions: String { "\(width)×\(height)" + (scale == 2 ? " HiDPI" : "") }

    var title: String {
        let suffix: String
        switch self {
        case .standard: suffix = t(.resolutionDefault)
        case .tv: suffix = t(.resolutionTV)
        case .spacious, .ultraHD: suffix = t(.resolutionSpace)
        default: suffix = ""
        }
        return ["\(percent)%", dimensions, suffix].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func saved(for index: Int, in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key(for: index)).flatMap(Self.init(rawValue:)) ?? .standard
    }

    func save(for index: Int, in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key(for: index))
    }

    private static func key(for index: Int) -> String {
        "virtualScreen.\(index + 1).resolution"
    }
}

struct ResolutionChange {
    let index: Int
    let previous: VirtualResolution
    let selection: VirtualResolution?

    @MainActor
    func apply(in defaults: UserDefaults = .standard,
               activate: (VirtualResolution, Bool) async throws -> Void,
               failed: (VirtualResolution, Error) -> Void) async throws {
        let target = selection ?? VirtualResolution.saved(for: index, in: defaults)
        let attempts = selection == nil ? [target] : [target, previous]
        for (step, mode) in attempts.enumerated() {
            try Task.checkCancellation()
            do {
                try await activate(mode, true)
                try Task.checkCancellation()
                if step == 0 { selection?.save(for: index, in: defaults) }
                return
            } catch {
                try Task.checkCancellation()
                if step == 0 { failed(mode, error) }
            }
        }
        try await activate(.standard, false)
    }
}
