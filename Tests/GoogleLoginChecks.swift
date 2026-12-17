import Foundation
import AppKit

@main struct GoogleLoginChecks {
    struct BrowserIntercept: Error {}
    @MainActor static func main() async throws {
        let root = "http://127.0.0.1:53682/auth?state="
        let state = "example-state_123456"
        guard BraveLogin.launchURL(in:"NOTICE: " + root + state)?.absoluteString == root + state,
              BraveLogin.launchURL(in:root + state + "&redirect=other") == nil,
              BraveLogin.launchURL(in:root + "bad") == nil,
              BraveLogin.launchURL(in:"https://example.com/auth?state=" + state) == nil,
              BraveLogin.launchURL(in:"http://127.0.0.1:53682/?code=" + state) == nil else {
            throw Problem("Unexpected launch URL accepted or valid URL rejected.")
        }
        print("PASS  Only accepts the expected loopback sign-in link")
        guard let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier:BraveLogin.bundleID),
              Bundle(url:browser)?.bundleIdentifier == "com.brave.Browser" else { throw Problem("Brave is missing.") }
        print("PASS  Brave Browser resolves by bundle identifier")
        let dir = fm.temporaryDirectory.child("CloudShelfTests-" + UUID().uuidString)
        try directory(dir)
        defer { try? fm.removeItem(at:dir) }
        let custom = Google(base:dir)
        try directory(dir.child("Tools"))
        if let rclone = Google(base:support).helper {
            try fm.createSymbolicLink(at:dir.child("Tools/rclone"),withDestinationURL:rclone)
        }
        do {
            _ = try await custom.signIn(.google("No client"),existing:[])
            throw Problem("Sign-in without a personal client succeeded")
        } catch let e as Problem where e.localizedDescription.contains("Shared sign-in is disabled") {
            print("PASS  No Google login through the rate-limited shared client")
        }
        let config = dir.child("test.conf")
        let dummy = "[shelf]\ntype = drive\nclient_id = example.apps.googleusercontent.com\nclient_secret = example\nscope = drive.file\nconfig_auth_no_browser = true\nauth_url = \(BraveLogin.authEndpoint)\n"
        try dummy.write(to:config,atomically:true,encoding:.utf8)
        guard let helper = Google(base:support).helper else { throw Problem("rclone required.") }
        // Intercept the browser call and stop before any request reaches Google.
        do {
            try await BraveLogin.authorize(helper:helper,config:config) { _ in throw BrowserIntercept() }
            throw Problem("Missing authorization link")
        } catch is BrowserIntercept { print("PASS  Live rclone handoff intercepted before browser launch") }
        let task = Task {
            try await BraveLogin.authorize(helper:helper,config:config) { _ in
                withUnsafeCurrentTask { current in current?.cancel() }
            }
        }
        do {
            try await task.value
            throw Problem("Canceled login succeeded")
        } catch is CancellationError { print("PASS  Cancel releases the sign-in listener without account changes") }
    }
}
