import ApplicationServices
import CoreGraphics
import Foundation

public enum Permissions {
    public enum Kind { case screenRecording, accessibility }

    /// Screen Recording (ScreenCaptureKit).
    public static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Accessibility (listen-only event tap incl. keyboard, and AX element lookups).
    public static var accessibility: Bool { AXIsProcessTrusted() }

    public static var allGranted: Bool { screenRecording && accessibility }

    /// Shows the system prompt (first time only) and adds the app to the list in System Settings.
    @discardableResult
    public static func requestScreenRecording() -> Bool { CGRequestScreenCaptureAccess() }

    @discardableResult
    public static func requestAccessibility() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    public static func settingsURL(_ kind: Kind) -> URL {
        switch kind {
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        }
    }
}
