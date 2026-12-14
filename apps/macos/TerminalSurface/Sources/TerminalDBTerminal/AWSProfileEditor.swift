import AppKit

// Compile-only placeholder for the AWS profile editor. The panel calls this
// API; the real implementation replaces this file at integration.
final class AWSProfileEditor: NSObject {
    struct Host {
        var window: () -> NSWindow?
        var catalog: () -> [String: Any]          // the panel's current catalog
        var canMutate: () -> Bool
        // Sends one service operation and calls back on the main thread.
        var send: (_ operation: String, _ payload: [String: Any], _ completion: @escaping ([String: Any]) -> Void) -> Void
        var changed: () -> Void                   // a mutation succeeded: refresh now
    }
    private let host: Host
    init(host: Host) { self.host = host; super.init() }
    func addSignIn() {}                           // Add…: new SSO sign-in or console-login profile
    func addProfiles(signInID: String) {}         // pick accounts and roles for an existing SSO sign-in
    func editSignIn(signInID: String) {}
    func deleteSignIn(signInID: String) {}
    func editProfile(profileID: String) {}
    func deleteProfile(profileID: String) {}
}
