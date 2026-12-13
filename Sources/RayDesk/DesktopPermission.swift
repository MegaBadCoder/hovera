import AppKit
import ApplicationServices

final class DesktopPermission {
    let isGranted: () -> Bool
    private let request: () -> Void
    private let openSettings: () -> Void
    private(set) var didRequest = false

    init(isGranted: @escaping () -> Bool, request: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.isGranted = isGranted
        self.request = request
        self.openSettings = openSettings
    }

    func select() {
        guard !isGranted() else { return }
        if didRequest {
            openSettings()
        } else {
            didRequest = true
            request()
        }
    }

    static func screenRecording() -> DesktopPermission {
        DesktopPermission(isGranted: CGPreflightScreenCaptureAccess, request: {
            _ = CGRequestScreenCaptureAccess()
        }, openSettings: {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        })
    }

    static func accessibility() -> DesktopPermission {
        DesktopPermission(isGranted: AXIsProcessTrusted, request: {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        }, openSettings: {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        })
    }
}
