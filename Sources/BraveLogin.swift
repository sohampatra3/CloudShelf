import AppKit
import Foundation

/// rclone owns the short-lived localhost listener, OAuth state and token exchange.
/// Only its loopback launch URL goes to Brave. No sign-in output goes to app logs.
enum BraveLogin {
    static let bundleID = "com.brave.Browser"
    static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth?prompt=select_account%20consent"

    static func launchURL(in line: String) -> URL? {
        guard let last = line.split(whereSeparator: { $0.isWhitespace }).last,
              last.range(of: #"^http://127\.0\.0\.1:53682/auth\?state=[a-zA-Z0-9_-]{16,256}$"#,options:.regularExpression) != nil
        else { return nil }
        return URL(string:String(last))
    }

    @MainActor static func open(_ url: URL) async throws {
        guard let brave = NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID) else {
            throw Problem("Install Brave Browser to sign in to Google Drive.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        try Task.checkCancellation()
        do { _ = try await NSWorkspace.shared.open([url],withApplicationAt:brave,configuration:config) }
        catch { throw Problem("Couldn’t open Brave. Launch Brave Browser and try again.") }
    }

    static func authorize(helper: URL, config: URL, launch: (URL) async throws -> Void = open) async throws {
        let process = Process()
        process.executableURL = helper
        process.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","HOME":home.path]
        process.arguments = [
            "--config",config.path,"--ask-password=false","--log-level","NOTICE",
            "config","update","shelf","scope","drive.file","config_is_local","true",
            "config_auth_no_browser","true","--no-output"
        ]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = pipe
        try Task.checkCancellation()
        try process.run()
        let timeout = Task {
            try await Task.sleep(for:.seconds(300))
            if process.isRunning { process.terminate() }
        }
        defer {
            timeout.cancel()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            var opened = false
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                if !opened, let url = launchURL(in:line) {
                    try await launch(url)
                    opened = true
                }
            }
            process.waitUntilExit()
            try Task.checkCancellation()
            guard opened else {
                throw Problem("Couldn’t start Google sign-in. Close any other rclone sign-in and try again.")
            }
            guard process.terminationStatus == 0 else {
                throw Problem("Google sign-in was declined or timed out. Check your own Google OAuth client or use Google Drive for desktop.")
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
