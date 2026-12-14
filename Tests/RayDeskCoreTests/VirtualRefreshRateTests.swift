import AppKit
import RayDeskCore
import RayDeskLocalization
import Testing
@testable import RayDesk

@Test(arguments: [GlassesDisplayFamily.viture, .rayNeo])
func virtualMonitorsAdvertiseRetinaSizesAt120Hz(family: GlassesDisplayFamily) {
    let settings = VirtualScreen.settings(family: family)
    #expect(settings.hiDPI == 1)
    #expect(settings.modes.map { Int($0.width) } == [1920, 1600, 1440, 1280, 960])
    #expect(settings.modes.allSatisfy { $0.refreshRate == 120 && $0.width * 9 == $0.height * 16 })
}

@Test func unknownGlassesKeepSixtyHertz() {
    #expect(VirtualScreen.settings(family: nil).modes.allSatisfy { $0.refreshRate == 60 })
}

@Test func virtualDisplayProfilesMatchLogicalSizeAndCapturePixels() {
    let modes = VirtualResolution.allCases
    #expect(modes.map(\.percent) == [200, 150, 133, 120, 100, 100, 75, 50])
    #expect(modes.map(\.pixelWidth) == [1920, 2560, 2880, 3200, 3840, 1920, 2560, 3840])
    #expect(modes.map(\.pixelHeight) == [1080, 1440, 1620, 1800, 2160, 1080, 1440, 2160])
    #expect(modes.allSatisfy { $0.width * 9 == $0.height * 16 })
}

@Test func resolutionBelongsToEachScreenAndToleratesInvalidPreferences() throws {
    let name = "test.hovera.resolutions.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(VirtualResolution.saved(for: 0, in: defaults) == .standard)
    VirtualResolution.reading.save(for: 0, in: defaults)
    VirtualResolution.tv.save(for: 2, in: defaults)
    defaults.set("invalid", forKey: "virtualScreen.2.resolution")
    #expect(VirtualResolution.saved(for: 0, in: defaults) == .reading)
    #expect(VirtualResolution.saved(for: 1, in: defaults) == .standard)
    #expect(VirtualResolution.saved(for: 2, in: defaults) == .tv)
    #expect(VirtualResolution.saved(for: 3, in: defaults) == .standard)
}

@MainActor
@Test func resolutionMenuListsEachScreenWithOneCheckedSize() throws {
    _ = NSApplication.shared
    let delegate = AppDelegate()
    let menu = delegate.buildMenu()
    let resolutions = try #require(menu.items.compactMap(\.submenu).flatMap(\.items)
        .first { $0.title == t(.menuResolution) }?.submenu)
    delegate.menuNeedsUpdate(resolutions)
    #expect((1...4).contains(resolutions.items.count))
    var indices = Set<Int>()
    for entry in resolutions.items {
        let options = try #require(entry.submenu).items.filter { !$0.isSeparatorItem }
        let index = try #require(options.first?.tag)
        indices.insert(index)
        #expect(options.allSatisfy { $0.tag == index && $0.target === delegate })
        #expect(options.compactMap { $0.representedObject as? String } == VirtualResolution.allCases.map(\.rawValue))
        #expect(options.filter { $0.state == .on }.count == 1)
        #expect(options.first { $0.state == .on }?.representedObject as? String == VirtualResolution.saved(for: index).rawValue)
    }
    #expect(indices == Set(resolutions.items.indices))
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["HOVERA_TEST_RESOLUTIONS"] == "1",
               "Проверяет переключение режимов на временном виртуальном дисплее macOS"))
func liveVirtualResolutionSwitch() async throws {
    _ = NSApplication.shared
    let origin = (NSScreen.screens.map(\.frame.maxX).max() ?? 1920) + 100
    let screen = VirtualScreen(index: 8016, family: .viture)
    defer { withExtendedLifetime(screen) {} }
    let id = screen.displayID
    var config: CGDisplayConfigRef?
    try #require(CGBeginDisplayConfiguration(&config) == .success)
    guard CGConfigureDisplayOrigin(config, id, Int32(origin), 0) == .success else {
        CGCancelDisplayConfiguration(config)
        throw VirtualScreen.ModeError.rejected
    }
    try #require(CGCompleteDisplayConfiguration(config, .forAppOnly) == .success)
    if let initial = CGDisplayCopyDisplayMode(id) {
        print("mode test initial \(initial.width)×\(initial.height) backing \(initial.pixelWidth)×\(initial.pixelHeight)")
    }
    let capture = CGPreflightScreenCaptureAccess() ? DisplayCapture() : nil
    defer { capture?.stop() }
    print("mode test capture enabled: \(capture != nil)")
    for target in [.standard] + VirtualResolution.allCases + [.standard] {
        try await screen.activate(target, on: id)
        try await capture?.start(displayID: id, width: target.pixelWidth, height: target.pixelHeight, verifyFirstFrame: true)
        try await Task.sleep(for: .milliseconds(90))
        let mode = try #require(CGDisplayCopyDisplayMode(id))
        print("mode test \(target.dimensions) -> \(mode.width)×\(mode.height) backing \(mode.pixelWidth)×\(mode.pixelHeight) at \(mode.refreshRate) Hz")
        #expect(screen.isActive(target, on: id))
        #expect(mode.width == target.width && mode.height == target.height)
        #expect(mode.pixelWidth == target.pixelWidth && mode.pixelHeight == target.pixelHeight)
        #expect(abs(mode.refreshRate - 120) < 0.5)
        #expect(CGDisplayIsInMirrorSet(id) == 0)
        #expect(CGDisplaySerialNumber(id) == screen.serialNumber)
    }
}

@MainActor
@Test func resolutionChangeSavesOnlyAfterAConfirmedFrameAndRestoresOnFailure() async throws {
    let name = "test.hovera.resolutions.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let choose = ResolutionChange(index: 1, previous: .standard, selection: .large)
    try await choose.apply(in: defaults) { mode, verify in
        #expect(verify)
        #expect(mode == .large)
        #expect(VirtualResolution.saved(for: 1, in: defaults) == .standard)
    } failed: { _, _ in Issue.record("Ошибка при выборе доступного режима") }
    #expect(VirtualResolution.saved(for: 1, in: defaults) == .large)
    var attempts: [VirtualResolution] = []
    var failures: [VirtualResolution] = []
    let change = ResolutionChange(index: 1, previous: .large, selection: .tv)
    try await change.apply(in: defaults) { mode, verify in
        attempts.append(mode)
        #expect(verify)
        if mode == .tv { throw DisplayCapture.CaptureError.unconfirmedFrame }
    } failed: { mode, _ in failures.append(mode) }
    #expect(attempts == [.tv, .large])
    #expect(failures == [.tv])
    #expect(VirtualResolution.saved(for: 1, in: defaults) == .large)
    #expect(VirtualResolution.saved(for: 0, in: defaults) == .standard)
}

@MainActor
@Test func resolutionChangeFallsBackWhenPreviousModeIsAlsoUnavailable() async throws {
    let name = "test.hovera.resolutions.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    VirtualResolution.medium.save(for: 2, in: defaults)
    for selection in [VirtualResolution.tv, nil] {
        let change = ResolutionChange(index: 2, previous: .medium, selection: selection)
        var attempts: [VirtualResolution] = []
        try await change.apply(in: defaults) { mode, verify in
            attempts.append(mode)
            if verify { throw VirtualScreen.ModeError.unavailable }
            #expect(mode == .standard)
        } failed: { _, _ in }
        #expect(attempts == (selection == nil ? [.medium, .standard] : [.tv, .medium, .standard]))
        #expect(VirtualResolution.saved(for: 2, in: defaults) == .medium)
    }
}
