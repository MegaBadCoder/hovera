import CoreGraphics
import RayDeskCore
import CGVirtualDisplayPrivate

final class VirtualScreen {
    /// Код изготовителя, которым помечаются виртуальные экраны приложения.
    static let vendorID: UInt32 = 0x5244

    enum ModeError: Error { case unavailable, rejected, unconfirmed }

    private let display: CGVirtualDisplay
    let serialNumber: UInt32
    private(set) var refreshRate: Double?

    var displayID: CGDirectDisplayID { display.displayID }

    init(index: Int, family: GlassesDisplayFamily? = nil) {
        serialNumber = UInt32(index + 1)

        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = "RayDesk \(index + 1)"
        descriptor.maxPixelsWide = UInt32(VirtualResolution.ultraHD.width)
        descriptor.maxPixelsHigh = UInt32(VirtualResolution.ultraHD.height)
        descriptor.sizeInMillimeters = CGSize(width: 600, height: 600 * 9 / 16.0)
        descriptor.vendorID = Self.vendorID
        descriptor.productID = UInt32(index + 1)
        descriptor.serialNum = serialNumber
        display = CGVirtualDisplay(descriptor: descriptor)

        updateRefreshRate(family: family)
    }

    @discardableResult
    func updateRefreshRate(family: GlassesDisplayFamily?) -> Bool {
        let target = family?.targetRefreshRate ?? 60
        guard refreshRate != target else { return false }
        guard display.apply(Self.settings(family: family)) else {
            log("virtual display \(serialNumber): macOS отклонила режим \(Int(target)) Hz")
            return false
        }
        refreshRate = target
        return true
    }

    static func settings(family: GlassesDisplayFamily?) -> CGVirtualDisplaySettings {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        let sizes = VirtualResolution.allCases.reversed().filter { $0.scale == 2 }
        settings.modes = sizes.map {
            CGVirtualDisplayMode(width: UInt32($0.width), height: UInt32($0.height), refreshRate: family?.targetRefreshRate ?? 60)
        }
        return settings
    }

    private func matches(_ mode: CGDisplayMode, _ target: VirtualResolution) -> Bool {
        mode.width == target.width && mode.height == target.height &&
        mode.pixelWidth == target.pixelWidth && mode.pixelHeight == target.pixelHeight &&
        abs(mode.refreshRate - (refreshRate ?? 60)) < 0.5
    }

    private func isIndependentDisplay(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayIsActive(id) != 0 && CGDisplayIsInMirrorSet(id) == 0 &&
        CGDisplayVendorNumber(id) == Self.vendorID && CGDisplaySerialNumber(id) == serialNumber
    }

    func isActive(_ target: VirtualResolution, on id: CGDirectDisplayID) -> Bool {
        guard isIndependentDisplay(id), let current = CGDisplayCopyDisplayMode(id), matches(current, target)
        else { return false }
        return CGDisplayBounds(id).size == CGSize(width: target.width, height: target.height)
    }

    @MainActor
    func activate(_ target: VirtualResolution, on id: CGDirectDisplayID) async throws {
        var requested = false
        for _ in 0..<60 {
            try Task.checkCancellation()
            if isActive(target, on: id) { return }
            if !requested, isIndependentDisplay(id) {
                let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
                let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
                if let mode = modes.first(where: { matches($0, target) }) {
                    try select(mode, on: id)
                    requested = true
                }
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw requested ? ModeError.unconfirmed : ModeError.unavailable
    }

    private func select(_ mode: CGDisplayMode, on id: CGDirectDisplayID) throws {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { throw ModeError.rejected }
        guard CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            throw ModeError.rejected
        }
        guard CGCompleteDisplayConfiguration(config, .forAppOnly) == .success else { throw ModeError.rejected }
    }
}
