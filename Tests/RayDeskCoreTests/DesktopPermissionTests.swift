import AppKit
import Testing
@testable import RayDesk

@MainActor
struct DesktopPermissionTests {
    @Test func repeatedChecksAndMenuRebuildsNeverRequestAccess() throws {
        _ = NSApplication.shared
        var granted = false
        var requests = 0
        var settings = 0
        let delegate = AppDelegate()
        delegate.screenAccess = DesktopPermission(isGranted: { granted }, request: { requests += 1 },
                                                  openSettings: { settings += 1 })
        for _ in 0..<5 {
            let menu = delegate.buildMenu()
            let item = try #require(menu.items.first { $0.action == NSSelectorFromString("selectScreenAccess") })
            #expect(!item.isHidden)
        }
        #expect(requests == 0)
        #expect(settings == 0)
        let menu = delegate.buildMenu()
        let item = try #require(menu.items.first { $0.action == NSSelectorFromString("selectScreenAccess") })
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(requests == 1)
        #expect(settings == 0)
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(requests == 1)
        #expect(settings == 1)
        granted = true
        _ = delegate.buildMenu()
        #expect(item.isHidden)
        delegate.screenAccess.select()
        #expect(requests == 1)
        #expect(settings == 1)
    }

    @Test func mouseSetupWaitsForAnExplicitMenuSelection() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        var requests = 0
        delegate.accessibilityAccess = DesktopPermission(isGranted: { false }, request: { requests += 1 },
                                                         openSettings: { Issue.record("Повторный запрос") })
        delegate.setupMouseTap()
        let menu = delegate.buildMenu()
        let item = try #require(menu.items.first { $0.action == NSSelectorFromString("selectAccessibility") })
        #expect(requests == 0)
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(requests == 1)
    }

    @Test func permissionChangesDoNotOpenSettings() {
        var granted = false
        let access = DesktopPermission(isGranted: { granted }, request: { Issue.record("Незапрошенный диалог") },
                                       openSettings: { Issue.record("Самопроизвольное открытие настроек") })
        #expect(!access.isGranted())
        granted = true
        #expect(access.isGranted())
        access.select()
        granted = false
        #expect(!access.isGranted())
        #expect(!access.didRequest)
    }
}
