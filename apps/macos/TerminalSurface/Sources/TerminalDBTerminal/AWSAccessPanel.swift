import AppKit

private final class AWSAccessList: NSStackView {
    override var isFlipped: Bool { true }
}

// The message line under the list. It takes no room while it has nothing to say.
private final class AWSStatusField: NSTextField {
    override var stringValue: String { didSet { isHidden = stringValue.isEmpty } }
}

// Asks for one session length as a number and a unit. Save stays disabled,
// with the reason shown, until the length is one the service accepts.
private final class AWSSessionLengthSheet: NSObject, NSTextFieldDelegate {
    let alert = NSAlert()
    let field = NSTextField(string: "")
    let units = NSPopUpButton(frame: .zero, pullsDown: false)
    let message = NSTextField(labelWithString: "")

    init(title: String, duration: Double) {
        super.init()
        alert.messageText = "Session length for " + title
        alert.informativeText = "Enter the session length your AWS administrator set, from 15 minutes to 90 days. TerminalDB uses it to time when this sign-in ends."
        let entry = AWSSignInPresentation.lengthEntry(duration)
        field.stringValue = entry.text; field.alignment = .right; field.delegate = self
        field.identifier = .init("aws-session-length-value"); field.setAccessibilityLabel("Session length")
        units.addItems(withTitles: AWSSignInPresentation.lengthUnits.map(\.title)); units.selectItem(at: entry.unit)
        units.target = self; units.action = #selector(validate)
        units.identifier = .init("aws-session-length-unit"); units.setAccessibilityLabel("Session length unit")
        message.font = .systemFont(ofSize: 11); message.textColor = .systemOrange
        message.identifier = .init("aws-session-length-error")
        let line = NSStackView(views: [field, units]); line.orientation = .horizontal; line.spacing = 8
        field.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let stack = NSStackView(views: [line, message]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 50)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        validate()
    }

    func controlTextDidChange(_ notification: Notification) { validate() }

    @objc func validate() {
        let entry = AWSSignInPresentation.customDuration(field.stringValue, unit: units.indexOfSelectedItem)
        message.stringValue = entry.error ?? ""
        alert.buttons.first?.isEnabled = entry.seconds != nil
    }
}

@objc(TDBAWSAccessPanel)
public final class TDBAWSAccessPanel: NSObject, NSWindowDelegate, NSMenuDelegate {
    private static var current: TDBAWSAccessPanel?
    // Process-local metadata only: reopening Accounts can observe an auth job
    // this app explicitly started without persisting any authentication material.
    private static var localSignInToResume: String?
    private static var localSignInAttemptToResume: String?
    private static var localSignInUncertainToResume = false
    private static var localSignInAcknowledgedAt: Double?
    private lazy var panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 560),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    @objc public let view = NSView()
    @objc public var localSignInHandler: ((NSDictionary) -> Void)? {
        didSet { rowsSignature = ""; render() }
    }
    @objc public var statusDidChange: ((NSDictionary) -> Void)?
    private let host: TDBSessionClient
    private let embedded: Bool
    private let isLocalWorkstation: Bool
    private let workstationName: String
    private let workstationIdentifier: String
    private var active = false
    private var lifecycle = 0
    private var statusRequestPending = false
    private var snapshotState = "ready"
    private var snapshotStale = false
    private var allowedRemoteOperations: Set<String> = []
    private var remoteCanManage = false
    private var remoteRequiresControl = false
    private var remoteControlForTesting: Bool?
    private var hostConnectionForTesting: Bool?
    private var snapshotMessage: String?
    private var localAuthClient: TDBSessionClient?
    private var localAuthProfileID: String?
    private var localAuthAttempt: String?
    private var localAuthStarting = false
    private var localAuthObserved = false
    private var localAuthMonitoring = false
    private var localAuthSubmittedAt = 0.0
    private var localAuthWasSubmitted = false
    private var localAuthUncertain = false
    private var localAuthGeneration = 0
    private var localAuthCancelable = false
    private var localAuthStatusPending = false
    private var localAuthRequestForTesting: ((String, NSDictionary, @escaping (NSDictionary) -> Void) -> Void)?
    private let localAuthBanner = NSTextField(wrappingLabelWithString: "")
    private let localAuthCancel = NSButton(title: "Cancel Sign-In", target: nil, action: nil)
    private let localAuthSharing = NSButton(title: "AWS Sharing on This Mac…", target: nil, action: nil)
    private let localAuthSection = NSStackView()
    private var statusRequestForTesting: ((String, @escaping (NSDictionary) -> Void) -> Void)?
    private let sharingButton = NSButton(title: "Sharing…", target: nil, action: nil)
    private let backButton = NSButton(title: "Profiles", target: nil, action: nil)
    private let pageTitle = NSTextField(labelWithString: "")
    private let pageHeader = NSStackView()
    private let helpButton = NSButton(title: "About Shared Access", target: nil, action: nil)
    private let agent = TDBSessionClient()
    private let list = AWSAccessList()
    private let scroll = NSScrollView()
    private let status = AWSStatusField(wrappingLabelWithString: "")
    // "Updating…" is shown only when a refresh takes longer than this.
    private var staleNoticeDelay: TimeInterval = 1.2
    private var staleSince: Date?
    private var staleNoticeShown = false
    private var staleTimer: Timer?
    private var settledSignIns: [String: AWSSignInPresentation] = [:]
    private var attemptBefore: AWSSignInPresentation?
    private var attemptRunning = false
    private var lastManagedName: String?
    // Sign In to All: the sign-ins still to start, the one running, and
    // whether that one has been seen running.
    private let signInAllBar = NSStackView()
    private let signInAllText = NSTextField(labelWithString: "")
    private let signInAllButton = NSButton(title: "Sign In to All", target: nil, action: nil)
    // The one Sign In to All run for this Mac. The footer popover and the
    // app menu start the same run, so the page shows it whoever started it.
    private var chain = TDBAWSSignInChain.shared {
        didSet { rowsSignature = ""; if isViewLoadedForChain { render() } }
    }
    private var isViewLoadedForChain = false
    private var lastSnapshot: [String: Any] = [:]
    private let subtitle = NSTextField(wrappingLabelWithString: "")
    private let tabs = NSSegmentedControl(labels: ["Profiles", "Sharing"], trackingMode: .selectOne, target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel Sign-In", target: nil, action: nil)
    private var timer: Timer?
    private var rowsSignature = ""
    private var choices: [(String, NSButton)] = []
    private var actions: [String: () -> Void] = [:]
    private var buttonActions: [ObjectIdentifier: () -> Void] = [:]
    private var requestForTesting: ((String, [String: Any]) -> Void)?
    private var confirmInstallForTesting: ((String, String) -> Void)?
    private var syncForTesting: (() -> Void)?
    private var catalog: [String: Any] = [:]
    private var peerState: [String: Any] = [:]
    private var pending = false
    private var syncDraft: Set<String>?
    private var syncSaving = false
    private var closeAfterSync = false
    private var actionError: String?
    private var lastPhase: String?
    private var profileRows: [AWSProfilePresentation] = []
    private var trackingMenu = false
    // Nil when the execution Mac does not publish sign-ins (legacy flat list).
    private var signInRows: [AWSSignInPresentation]?
    private var disclosureStore = AWSSignInDisclosureStore.defaults()
    private let addButton = NSButton(title: "Add…", target: nil, action: nil)
    private var manageForTesting: ((String, String) -> Void)?
    private var customLengthForTesting: ((String, Double) -> Void)?
    private var lengthSheet: AWSSessionLengthSheet?
    private var confirmRemoveForTesting: ((String, Bool) -> Void)?
    private var alertForTesting: ((String, String) -> Void)?
    private var clockForTesting: Date?
    // Supplies a service reply to the editor's request path in a self-test.
    private var replyForTesting: ((String, [String: Any]) -> [String: Any])?
    // Requests from the editor that arrived while the status was being
    // refreshed or another request was finishing. Sent in order, never dropped.
    private struct QueuedRequest {
        var operation: String
        var payload: [String: Any]
        var deadline: Date
        var completion: ([String: Any]) -> Void
    }
    private var queued: [QueuedRequest] = []
    private var queueTimer: Timer?
    private static let queueWait: TimeInterval = 10
    private let configNotice = NSTextField(wrappingLabelWithString: "")
    // The note about the list. It is pinned under the list instead of being
    // its last row, so a list that overflows a little never leaves the note
    // cut through the middle of its line.
    private let listNote = AWSStatusField(wrappingLabelWithString: "")
    private let topEdge = NSBox(), bottomEdge = NSBox()
    private var listOverflows = false
    private var headerOffersCancel = false
    // Every panel a self-test builds reads one fixed clock, so wording that
    // counts minutes cannot change while the test runs.
    private static var sharedClockForTesting: Date?
    private var now: Date { clockForTesting ?? Self.sharedClockForTesting ?? Date() }

    @objc public static func present() {
        if let current { TDBActivation.presentAndActivate(current.panel); return }
        let view = TDBAWSAccessPanel(); current = view; view.show()
    }

    // AppKit geometry is exercised after NSApplication initializes, without
    // presenting a window, connecting a helper, or loading real account data.
    @objc public static func runInterfaceSelfTests() -> Bool {
        guard Thread.isMainThread else { return false }
        var checks = 0
        var failed = 0
        let keepGoing: Bool = ProcessInfo.processInfo.environment["TERMINALDB_SELFTEST_KEEP_GOING"] == "1"
        do {
            // With TERMINALDB_SELFTEST_KEEP_GOING=1 a failed check is reported and
            // the run goes on, so one run on another system lists every failure.
            func check(_ condition: Bool, _ detail: String) throws {
                if condition { checks += 1; return }
                guard keepGoing else { throw PeerFailure("AWS interface: " + detail) }
                failed += 1
                FileHandle.standardError.write(Data(("AWS interface regression failed: " + detail + "\n").utf8))
            }
            func object(_ profile: AWSProfileDescriptor) throws -> [String: Any] {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as! [String: Any]
            }
            func profile(_ name: String, _ account: String, role: String = "Developer") -> AWSProfileDescriptor {
                .init(name: name, kind: "sso", ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1", accountID: account, roleName: role, ssoSessionName: "workspace-sso")
            }
            let engineering = profile("engineering", "111111111111")
            let production = profile("production", "222222222222")
            let incoming = profile(String(repeating: "team-", count: 16), "333333333333", role: String(repeating: "LongRole", count: 20))
            let matchingNative = profile("native-match", "444444444444")
            let migrated = profile("migrated", "555555555555")
            let offline = profile("offline", "666666666666")
            let conflict = profile("conflict", "777777777777")
            let collision = profile("occupied", "888888888888")
            let consoleLogin = AWSProfileDescriptor(name: "admin-console", kind: "login", loginSession: "arn:aws:iam::999999999999:user/fixture-admin")
            // Ten seconds into a minute, so a test can cross a displayed-minute
            // boundary without crossing a wall-clock minute.
            let clock = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 + 10)
            let expiration = clock.timeIntervalSince1970 + 3600
            func account(_ descriptor: AWSProfileDescriptor, available: Bool = true, status: String = "Ready") throws -> [String: Any] {
                ["profileId": descriptor.id, "descriptor": try object(descriptor), "available": available, "status": status,
                 "expires": expiration, "sourceNames": ["Fixture Mac"]]
            }
            // What an older execution Mac publishes: no sign-ins.
            let base: [String: Any] = [
                "profiles": try [object(engineering), object(production), object(matchingNative), object(migrated), object(consoleLogin)],
                "configuredProfileIDs": [engineering.id, production.id, matchingNative.id, migrated.id, consoleLogin.id],
                "localProfileNames": ["engineering", "production", "native-match", "migrated", "occupied", "admin-console"],
                "sources": [production.id],
                "accounts": try [account(production), account(incoming), account(matchingNative), account(migrated),
                                  account(offline, available: false, status: "Expired"), account(conflict, available: false, status: "Choose Account Again"), account(collision)],
                "installed": [["profileId": migrated.id, "descriptor": try object(migrated), "targetName": "migrated"],
                              ["profileId": offline.id, "descriptor": try object(offline), "targetName": "offline"]],
                "sourceStatus": [:], "sourceChecks": [production.id: ["state": "signInRequired", "checkedAt": expiration - 3600, "expiresAt": expiration]], "signInProfile": "", "signInProfiles": [],
                "authentication": [engineering.id: ["state": "current", "sessionName": "workspace-sso", "expiresAt": expiration],
                                   production.id: ["state": "expired", "sessionName": "workspace-sso", "expiresAt": expiration - 7200],
                                   matchingNative.id: ["state": "expired", "sessionName": "workspace-sso"],
                                   migrated.id: ["state": "expired", "sessionName": "workspace-sso"]]
            ]
            let sessionID = String(repeating: "a", count: 64)
            let time = clock.timeIntervalSince1970
            func sso(_ state: String, end: Double? = nil, restart: Bool = true, source: String = "default", editable: Bool = true, configure: Bool = true) -> [String: Any] {
                var value: [String: Any] = ["id": sessionID, "kind": "sso", "name": "workspace-sso", "detail": "example.awsapps.com",
                    "startURL": "https://example.awsapps.com/start", "region": "us-east-1",
                    "profileIds": [engineering.id, production.id, matchingNative.id, migrated.id].sorted(), "state": state, "endIsEstimate": true,
                    "duration": 28800.0, "durationSource": source, "canRestart": restart, "canConfigure": configure, "editable": editable,
                    "start": ["profileId": engineering.id]]
                if let end { value["signedInAt"] = end - 28800; value["expectedEnd"] = end }
                if state == "signedOut" { value["endedAt"] = time - 600 }
                return value
            }
            func console(_ state: String = "signedIn", end: Double? = nil) -> [String: Any] {
                var value: [String: Any] = ["id": consoleLogin.id, "kind": "console", "name": "admin-console", "detail": "fixture-admin", "startURL": "", "region": "",
                    "profileIds": [consoleLogin.id], "state": state, "endIsEstimate": false, "canRestart": false, "canConfigure": false, "editable": true,
                    "start": ["profileId": consoleLogin.id]]
                if state == "signedIn" { value["expectedEnd"] = end ?? time + 11 * 3600 }
                return value
            }
            func signedCatalog(_ sso: [String: Any], console other: [String: Any]? = nil) -> [String: Any] {
                var value = base; value["signIns"] = [sso, other ?? console()]; value["configWritable"] = true; value["configIssue"] = ""
                return value
            }
            let healthy = sso("signedIn", end: time + 3 * 3600 + 12 * 60)
            let untouchedDefaults = TDBSharedPreferences.defaults.stringArray(forKey: "TDBAWSExpandedSignIns")
            let disclosures = AWSSignInDisclosureStore.memory()
            let view = TDBAWSAccessPanel(); view.hostConnectionForTesting = true; defer { view.panel.close() }
            view.clockForTesting = clock; view.disclosureStore = disclosures
            Self.sharedClockForTesting = clock; defer { Self.sharedClockForTesting = nil }
            view.catalog = signedCatalog(sso("signedOut")); view.peerState = ["awsPeers": ["fixture-peer"]]
            view.panel.contentView?.layoutSubtreeIfNeeded(); view.render()
            func descendant(_ root: NSView, _ identifier: String) -> NSView? {
                if root.identifier?.rawValue == identifier { return root }
                for child in root.subviews { if let value = descendant(child, identifier) { return value } }
                return nil
            }
            func allSubviews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allSubviews) }
            func profileRows(_ panel: TDBAWSAccessPanel? = nil) -> [NSView] { (panel ?? view).list.arrangedSubviews.filter { $0.identifier?.rawValue == "aws-profile-row" } }
            func headers(_ panel: TDBAWSAccessPanel? = nil) -> [NSView] { (panel ?? view).list.arrangedSubviews.filter { $0.identifier?.rawValue == "aws-session-row" } }
            func row(_ name: String, in panel: TDBAWSAccessPanel? = nil) throws -> NSView {
                guard let value = profileRows(panel).first(where: { (descendant($0, "aws-profile-name") as? NSTextField)?.stringValue == name }) else {
                    throw PeerFailure("AWS interface: missing fixture row " + name)
                }
                return value
            }
            func hasRow(_ name: String, in panel: TDBAWSAccessPanel? = nil) -> Bool { (try? row(name, in: panel)) != nil }
            func control(_ name: String, _ identifier: String = "aws-profile-primary", in panel: TDBAWSAccessPanel? = nil) throws -> NSView {
                guard let value = descendant(try row(name, in: panel), identifier) else { throw PeerFailure("AWS interface: missing fixture control " + identifier) }
                return value
            }
            func primary(_ name: String, in panel: TDBAWSAccessPanel? = nil) -> NSButton? {
                (try? row(name, in: panel)).flatMap { descendant($0, "aws-profile-primary") as? NSButton }
            }
            func statusField(_ name: String, in panel: TDBAWSAccessPanel? = nil) throws -> NSTextField {
                guard let value = try control(name, "aws-profile-state", in: panel) as? NSTextField else { throw PeerFailure("AWS interface: missing status line") }
                return value
            }
            func statusText(_ name: String, in panel: TDBAWSAccessPanel? = nil) throws -> String { try statusField(name, in: panel).stringValue }
            func identityText(_ name: String, in panel: TDBAWSAccessPanel? = nil) throws -> String {
                (try control(name, "aws-profile-identity", in: panel) as? NSTextField)?.stringValue ?? ""
            }
            func menu(_ name: String, in panel: TDBAWSAccessPanel? = nil) throws -> NSMenu {
                guard let value = (try control(name, "aws-profile-actions", in: panel) as? NSButton)?.menu else { throw PeerFailure("AWS interface: missing row menu") }
                return value
            }
            func titles(_ menu: NSMenu) -> [String] { menu.items.flatMap { [$0.title] + ($0.submenu.map(titles) ?? []) } }
            func item(_ menu: NSMenu, _ title: String) -> NSMenuItem? { menu.items.first { $0.title == title } }
            func perform(_ menu: NSMenu, _ title: String) throws {
                guard let index = menu.items.firstIndex(where: { $0.title == title }) else { throw PeerFailure("AWS interface: missing menu item " + title) }
                try check(menu.items[index].isEnabled, "menu item enabled: " + title)
                menu.performActionForItem(at: index)
            }
            let ssoTitle = "workspace-sso", consoleTitle = "admin-console"
            func header(_ title: String = "workspace-sso", _ panel: TDBAWSAccessPanel? = nil) -> NSView? {
                headers(panel).first { (descendant($0, "aws-session-name") as? NSTextField)?.stringValue == title }
            }
            func headerField(_ identifier: String, _ title: String = "workspace-sso", _ panel: TDBAWSAccessPanel? = nil) -> NSTextField? {
                header(title, panel).flatMap { descendant($0, identifier) as? NSTextField }
            }
            func headerText(_ identifier: String, _ title: String = "workspace-sso", _ panel: TDBAWSAccessPanel? = nil) -> String { headerField(identifier, title, panel)?.stringValue ?? "" }
            func headerButton(_ title: String = "workspace-sso", _ panel: TDBAWSAccessPanel? = nil) -> NSButton? { header(title, panel).flatMap { descendant($0, "aws-session-primary") as? NSButton } }
            func headerMenu(_ title: String = "workspace-sso", _ panel: TDBAWSAccessPanel? = nil) -> NSMenu? { (header(title, panel).flatMap { descendant($0, "aws-session-actions") } as? NSButton)?.menu }
            func disclosure(_ panel: TDBAWSAccessPanel? = nil) -> NSButton? { header(ssoTitle, panel).flatMap { descendant($0, "aws-session-disclosure") as? NSButton } }
            func attention(_ title: String = "workspace-sso", _ panel: TDBAWSAccessPanel? = nil) -> NSTextField? { headerField("aws-session-attention", title, panel) }
            func everyMenuTitle(_ panel: TDBAWSAccessPanel? = nil) -> [String] {
                allSubviews((panel ?? view).list).compactMap { ($0 as? NSButton)?.menu }.flatMap(titles)
            }
            func buttonTitles(_ root: NSView) -> [String] { allSubviews(root).compactMap { ($0 as? NSButton)?.title } }
            // Optional review images of the real panel. Fixture data only.
            let snapshotDirectory = ProcessInfo.processInfo.environment["TERMINALDB_AWS_UI_SNAPSHOTS"]
            if snapshotDirectory != nil { view.panel.appearance = NSAppearance(named: .darkAqua) }
            func snapshot(_ name: String, size: NSSize = NSSize(width: 700, height: 760)) {
                guard let snapshotDirectory, let content = view.panel.contentView else { return }
                view.panel.setContentSize(size); content.layoutSubtreeIfNeeded(); view.list.layoutSubtreeIfNeeded()
                guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
                content.cacheDisplay(in: content.bounds, to: image)
                guard let output = content.bitmapImageRepForCachingDisplay(in: content.bounds), let context = NSGraphicsContext(bitmapImageRep: output) else { return }
                NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
                NSColor(calibratedWhite: 0.11, alpha: 1).setFill(); content.bounds.fill()
                image.draw(in: content.bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
                try? output.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snapshotDirectory).appendingPathComponent(name + ".png"))
            }
            var requested: [(String, [String: Any])] = [], confirmations: [(String, String)] = [], managed: [(String, String)] = []
            var removals: [(String, Bool)] = [], alerts: [String] = []
            var syncRequests = 0
            view.requestForTesting = { requested.append(($0, $1)) }
            view.confirmInstallForTesting = { confirmations.append(($0, $1)) }
            view.manageForTesting = { managed.append(($0, $1)) }
            view.confirmRemoveForTesting = { removals.append(($0, $1)) }
            view.alertForTesting = { title, _ in alerts.append(title) }
            view.syncForTesting = { syncRequests += 1 }

            // Collapsed is the default: the list is the sign-ins, not seven profiles.
            try check(headers().count == 2 && profileRows().count == 5, "sign-ins lead and their profiles start collapsed")
            try check(!hasRow("engineering") && !hasRow("production") && !hasRow("native-match"), "collapsed SSO profiles are hidden")
            try check(disclosure()?.title == "3 profiles" && header(consoleTitle).flatMap { descendant($0, "aws-session-disclosure") } == nil, "only an SSO sign-in discloses a profile count")
            try check(!hasRow(consoleTitle), "a console login is one row, not a header and a row")
            try check(view.list.arrangedSubviews.filter { $0.identifier?.rawValue == "aws-group-heading" }.count == 1 && hasRow("migrated"), "received profiles keep an Other profiles group")
            snapshot("signed-out")
            disclosure()?.performClick(nil)
            try check(profileRows().count == 8 && hasRow("engineering") && disclosures.isExpanded(sessionID), "the disclosure shows the profiles and records the choice")
            try check(TDBSharedPreferences.defaults.stringArray(forKey: "TDBAWSExpandedSignIns") == untouchedDefaults, "the panel's tests use the in-memory disclosure store")

            // Every row and header: one line each, nothing overlapping, one
            // action column, and titles that fit their buttons.
            // A profile row: one line when healthy, two when it has a message
            // or a button. `content` is not flipped.
            func checkProfileRow(_ row: NSView, in content: NSView, clip: NSRect, width: Double, column: inout CGFloat?) throws {
                func rect(_ item: NSView) -> NSRect { item.superview!.convert(item.alignmentRect(forFrame: item.frame), to: content) }
                guard let title = descendant(row, "aws-profile-name") as? NSTextField, let identity = descendant(row, "aws-profile-identity") as? NSTextField,
                      let state = descendant(row, "aws-profile-state") as? NSTextField, let marker = descendant(row, "aws-profile-marker") as? NSTextField,
                      let more = descendant(row, "aws-profile-actions") else { throw PeerFailure("AWS interface: a profile row is missing a part") }
                let n = rect(title), i = rect(identity), s = rect(state), m = rect(more), r = rect(row)
                let action = descendant(row, "aws-profile-primary") as? NSButton
                let twoLines = action != nil || state.textColor == .systemOrange
                try check(descendant(row, "aws-profile-details") == nil, "rows have no Details button")
                try check(abs(r.height - (twoLines ? 62 : 34)) < 1, "a healthy profile is one line, and one with something to do is two, at width \(width)")
                for field in [title, identity, state] {
                    try check(field.maximumNumberOfLines == 1 && field.lineBreakMode != .byWordWrapping && field.lineBreakMode != .byClipping && field.toolTip?.isEmpty == false, "profile text stays on one line, with its full text in a tooltip, at width \(width)")
                }
                try check(title.font?.pointSize == 13 && identity.font?.pointSize == 12 && state.font?.pointSize == 12 && identity.lineBreakMode == .byTruncatingTail && title.lineBreakMode == .byTruncatingTail, "profile rows use one style")
                try check(n.width >= 40 && n.minX >= clip.minX - 1 && i.minX >= n.maxX && abs(n.midY - i.midY) < 3 && m.maxX <= clip.maxX + 1 && i.maxX <= m.minX
                          && n.minY >= r.minY && n.maxY <= r.maxY, "the name, then the account and role, share the first line at width \(width)")
                // The role gives way first, then the name. The account number
                // keeps room for all twelve digits.
                let digits: CGFloat = NSString(string: "000000000000").size(withAttributes: [.font: identity.font ?? NSFont.systemFont(ofSize: 12)]).width.rounded(.up) + 6
                let accountRoom: CGFloat = min(max(72, digits), identity.intrinsicContentSize.width)
                try check(title.intrinsicContentSize.width <= n.width + 1 || i.width <= accountRoom + 2, "the account and role give way before the name at width \(width)")
                try check(i.width >= accountRoom - 1, "the account number is never cut through at width \(width)")
                if !marker.isHidden {
                    let k = rect(marker)
                    try check(marker.stringValue == "Shared from This Mac" && k.minX >= i.maxX && k.maxX <= m.minX && abs(k.midY - n.midY) < 4 && marker.intrinsicContentSize.width <= k.width + 1, "the sharing marker sits at the right of the first line at width \(width)")
                }
                if twoLines {
                    try check(s.maxY <= n.minY + 2 && abs(s.minX - n.minX) < 2 && s.minY >= r.minY, "the message has its own line under the name at width \(width)")
                    if let action {
                        let a = rect(action)
                        try check(s.maxX <= a.minX - 8 && a.maxX <= m.minX - 4 && abs(a.midY - s.midY) < 3 && a.minY >= r.minY && a.maxY <= n.minY + 2, "the button sits beside the message at width \(width)")
                        try check(column.map { abs($0 - a.maxX) < 1 } ?? true, "row buttons share the headers' column at width \(width)")
                        try check(action.intrinsicContentSize.width <= a.width + 1, "the row button title fits at width \(width): " + action.title)
                        column = a.maxX
                    } else {
                        try check(abs(s.maxX - (m.minX - 8)) < 3, "a message without a button runs to the actions menu at width \(width)")
                    }
                } else {
                    try check(abs(s.midY - n.midY) < 3 && s.minX >= i.maxX && abs(s.maxX - (m.minX - 8)) < 3 && state.intrinsicContentSize.width <= s.width + 1, "the status sits whole at the right of a one-line row at width \(width)")
                }
                let spoken = row.accessibilityLabel() ?? ""
                try check(row.isAccessibilityElement() && spoken.hasPrefix(title.stringValue) && spoken.hasSuffix(state.stringValue) && (marker.isHidden || spoken.contains(marker.stringValue))
                          && title.accessibilityLabel() == spoken, "a row speaks its name, account, role and status as one label")
            }
            func checkLayout(_ width: Double, height: Double = 560) throws {
                view.panel.setContentSize(NSSize(width: width, height: height))
                guard let content = view.panel.contentView else { throw PeerFailure("AWS interface: missing content view") }
                content.layoutSubtreeIfNeeded(); view.list.layoutSubtreeIfNeeded()
                let clip = view.scroll.contentView.convert(view.scroll.contentView.bounds, to: content)
                var columnX: CGFloat?
                func rect(_ item: NSView) -> NSRect { item.superview!.convert(item.alignmentRect(forFrame: item.frame), to: content) }
                for row in headers() {
                    let session = true
                    guard let title = descendant(row, "aws-session-name") as? NSTextField,
                          let identity = descendant(row, "aws-session-kind") as? NSTextField,
                          let state = descendant(row, "aws-session-state") as? NSTextField,
                          let more = descendant(row, "aws-session-actions") else { throw PeerFailure("AWS interface: a row is missing a line") }
                    let nameRect = rect(title), identityRect = rect(identity), stateRect = rect(state), moreRect = rect(more)
                    let rowRect = row.superview!.convert(row.frame, to: content)
                    try check(descendant(row, "aws-profile-details") == nil, "rows have no Details button")
                    try check(nameRect.width >= 150 && nameRect.height >= 16 && stateRect.height >= 14 && !nameRect.intersects(stateRect), "row text geometry at width \(width)")
                    try check(!nameRect.intersects(identityRect) && !identityRect.intersects(stateRect) && nameRect.maxY <= rowRect.maxY && stateRect.minY >= rowRect.minY, "the three lines stack inside the row at width \(width)")
                    try check(moreRect.maxX <= clip.maxX + 1 && nameRect.minX >= clip.minX - 1, "row bounds at width \(width)")
                    for field in [title, identity, state] {
                        try check(field.maximumNumberOfLines == 1 && field.lineBreakMode != .byWordWrapping && field.lineBreakMode != .byClipping && field.toolTip?.isEmpty == false, "text truncates on one line, with its full text in a tooltip, at width \(width)")
                    }
                    // Headers and profiles share one type scale and one grid.
                    try check(title.font?.pointSize == 14 && identity.font?.pointSize == 12 && state.font?.pointSize == 12, "names, details and states use one style")
                    try check(abs((rowRect.maxY - nameRect.maxY) - 10) < 2, "names sit at the same height in headers and rows at width \(width)")
                    if let action = descendant(row, session ? "aws-session-primary" : "aws-profile-primary") as? NSButton {
                        let actionRect = rect(action)
                        try check(nameRect.maxX <= actionRect.minX - 8 && identityRect.maxX <= actionRect.minX - 8 && stateRect.maxX <= actionRect.minX - 8 && actionRect.maxX <= moreRect.minX - 4, "action column geometry at width \(width)")
                        try check(columnX.map { abs($0 - actionRect.maxX) < 1 } ?? true, "actions align at width \(width)")
                        try check(action.intrinsicContentSize.width <= actionRect.width + 1, "the button title fits at width \(width): " + action.title + " needs \(action.fittingSize.width) intrinsic \(action.intrinsicContentSize.width) has \(actionRect.width) frame \(action.frame.width) insets \(action.alignmentRectInsets.left + action.alignmentRectInsets.right) size \(action.controlSize.rawValue) font \(action.font?.pointSize ?? 0)")
                        try check(abs(actionRect.midY - (rowRect.maxY - 37)) < 2, "buttons sit at the same height in headers and rows at width \(width)")
                        columnX = actionRect.maxX
                    } else if !more.isHidden {
                        // No button: the text uses the room up to the menu.
                        for field in [title, identity, state] {
                            try check(abs(field.superview!.convert(field.frame, to: content).maxX - (moreRect.minX - 8)) < 3, "text without a button runs to the actions menu at width \(width)")
                        }
                    }
                    if let toggle = descendant(row, "aws-session-disclosure") {
                        let toggleRect = rect(toggle)
                        try check(!toggleRect.intersects(stateRect) && !toggleRect.intersects(nameRect) && toggleRect.minX >= clip.minX - 1 && toggleRect.maxX <= moreRect.minX
                                  && toggleRect.minY >= rowRect.minY && toggleRect.maxY <= rowRect.maxY, "disclosure geometry at width \(width)")
                        if let notice = descendant(row, "aws-session-attention") as? NSTextField, !notice.isHidden {
                            try check(rect(notice).minX >= toggleRect.maxX && rect(notice).maxX <= moreRect.minX && !rect(notice).intersects(stateRect), "attention sits beside the disclosure at width \(width)")
                        }
                    }
                }
                for row in profileRows() { try checkProfileRow(row, in: content, clip: clip, width: width, column: &columnX) }
                let addRect = view.addButton.convert(view.addButton.bounds, to: content), helpRect = view.helpButton.convert(view.helpButton.bounds, to: content)
                try check(!view.addButton.isHidden && content.bounds.contains(addRect) && !addRect.intersects(helpRect) && !addRect.intersects(clip), "Add sits in the footer at width \(width)")
                if view.listNote.stringValue.contains("“about”") {
                    try check(view.listNote.intrinsicContentSize.width <= clip.width - 12 && view.listNote.frame.height <= 17, "the estimate note fits on one line at width \(width)")
                }
                try check(view.subtitle.frame.height > 0 && !view.subtitle.convert(view.subtitle.bounds, to: content).intersects(clip), "the page description stays above the list at width \(width)")
            }
            for width in [600.0, 700.0, 1000.0] {
                try checkLayout(width)
                try check(profileRows().count == 8 && headers().count == 2, "fixture rows at width \(width)")
            }
            try check(headerText("aws-session-name") == "workspace-sso" && headerText("aws-session-name", consoleTitle) == "admin-console", "every sign-in shows its name as written")
            try check(headerText("aws-session-kind") == "SSO · example.awsapps.com" && headerText("aws-session-kind", consoleTitle) == "Console login · 999999999999 · user/fixture-admin", "every sign-in says what kind it is")
            try check(headerField("aws-session-name")?.font == headerField("aws-session-name", consoleTitle)?.font && headerField("aws-session-name")?.textColor == headerField("aws-session-name", consoleTitle)?.textColor
                      && headerField("aws-session-state")?.font == headerField("aws-session-state", consoleTitle)?.font, "SSO and console sign-ins share one header style")
            try check(!buttonTitles(view.view).contains("Details"), "no Details buttons anywhere")

            // Signed out: one visible Sign In for the whole sign-in.
            try check(headerText("aws-session-state") == "Signed out · ended " + AWSSignInPresentation.moment(time - 600, now: clock) && headerField("aws-session-state")?.toolTip?.contains("Sign in to renew 3 profiles.") == true, "signed-out header")
            try check(headerField("aws-session-state")?.toolTip?.contains("TerminalDB checks each profile after you sign in.") == true, "a signed-out header says when its profiles are checked")
            try check(headerField("aws-session-state")?.textColor == .systemOrange, "signed out stands out")
            try check(headerButton()?.title == "Sign In" && headerButton()?.isEnabled == true && headerButton()?.bezelColor == .controlAccentColor, "sign in is a first-class accent button")
            headerButton()?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.start" && requested.last?.1["profileId"] as? String == engineering.id && requested.last?.1.count == 1, "Sign In sends the sign-in's own start payload, without restart")
            for name in ["engineering", "production", "native-match"] {
                try check(primary(name)?.title != "Sign In" && primary(name)?.title != "Sign In Again", "grouped rows never repeat sign-in")
            }
            try check(try statusText("production") == "Access until " + AWSSignInPresentation.moment(expiration, now: clock) && (try statusField("production")).textColor == .systemOrange, "signed-out source shows when its issued access ends")
            try check(try statusText("engineering") == "Checked after sign-in" && (try statusField("engineering")).textColor != .systemOrange && primary("engineering") == nil, "a never-checked profile of a signed-out sign-in says when it is checked")
            try check(try statusText("migrated").hasPrefix("Ready"), "a receiver does not depend on this Mac's sign-in")
            try check(try identityText("production") == "222222222222 · Developer" && (try control("production", "aws-profile-marker") as? NSTextField)?.stringValue == "Shared from This Mac"
                      && (try control("production", "aws-profile-marker")).isHidden == false && (try control("engineering", "aws-profile-marker")).isHidden, "a shared profile carries a small marker")
            try check((try row("production")).accessibilityLabel() == "production, account 222222222222, role Developer, Shared from This Mac, " + (try statusText("production")), "the spoken label is complete")
            try check(try identityText("engineering") == "111111111111 · Developer", "a plain local profile shows no provenance")
            try check(try identityText("migrated") == "555555555555 · Developer · From Fixture Mac", "a received profile names its Mac")
            disclosure()?.performClick(nil)
            try check(attention()?.isHidden == true, "a signed-out header does not also count its profiles as needing attention")
            disclosure()?.performClick(nil)

            // A session with no profiles yet starts by its name.
            var bare = sso("signedOut"); bare["profileIds"] = [String](); bare["start"] = ["ssoSession": "workspace-sso"]
            view.catalog = signedCatalog(bare); view.render()
            try check(disclosure() == nil && headerField("aws-session-state")?.toolTip?.contains("Sign in, then add profiles.") == true, "an empty SSO sign-in still lists")
            headerButton()?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.start" && requested.last?.1["ssoSession"] as? String == "workspace-sso" && requested.last?.1["profileId"] == nil, "an empty sign-in starts by session name")

            // Signed in: the time left leads, with Reauthenticate beside it.
            view.catalog = signedCatalog(healthy); view.render()
            let endText = AWSSignInPresentation.moment(time + 3 * 3600 + 12 * 60, now: clock)
            try check(headerText("aws-session-state") == "Signed in · 3 h 12 min left · until about " + endText, "signed-in header shows the time left and an estimated end")
            try check(disclosure()?.title == "3 profiles" && header().flatMap { descendant($0, "aws-session-detail") } == nil, "the profile count is on the disclosure")
            try check(headerField("aws-session-state")?.toolTip?.contains("TerminalDB checks access automatically") == true && (try statusField("engineering")).toolTip?.contains("TerminalDB checks access automatically") == true
                      && view.subtitle.stringValue.contains("Access is checked automatically."), "automatic checking is explained without scrolling")
            try check(!allSubviews(view.list).compactMap { ($0 as? NSTextField)?.stringValue }.contains { $0.contains("checks access automatically") }, "the explanation is not a caption that scrolls away")
            try check(headerField("aws-session-state")?.textColor == .labelColor, "healthy sign-in is not orange")
            try check(headerButton()?.title == "Reauthenticate" && headerButton()?.bezelColor == nil, "a signed-in sign-in offers Reauthenticate")
            headerButton()?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.start" && requested.last?.1["profileId"] as? String == engineering.id && requested.last?.1["restart"] as? Bool == true, "Reauthenticate restarts the session without a confirmation")
            view.catalog = signedCatalog(sso("signedIn", end: time + 3 * 3600, restart: false)); view.render()
            headerButton()?.performClick(nil)
            try check(headerButton()?.title == "Reauthenticate" && requested.last?.0 == "aws.signIn.start" && requested.last?.1["restart"] == nil, "Reauthenticate is a plain sign-in when the session cannot restart")
            view.catalog = signedCatalog(healthy); view.render()
            try check(try statusText("production") == "Renewal paused · reauthenticate above" && (try statusText("engineering")) == "Checking…" && primary("engineering") == nil, "a signed-in profile without a result yet is being checked")
            try check(!allSubviews(view.list).compactMap { ($0 as? NSTextField)?.stringValue }.contains { $0.hasPrefix("Not checked") }, "no profile of a signed-in sign-in is a dead end")
            try check((try statusField("production")).toolTip?.contains("Last checked " + AWSSignInPresentation.moment(expiration - 3600, now: clock)) == true, "the last check time is a tooltip on the status line")
            disclosure()?.performClick(nil)
            try check(!hasRow("production") && attention()?.isHidden == false && attention()?.stringValue == "1 profile needs attention" && attention()?.textColor == .systemOrange, "a collapsed header rolls up attention")
            view.catalog["sourceChecks"] = [production.id: ["state": "accessDenied", "checkedAt": time - 60], engineering.id: ["state": "checkFailed", "checkedAt": time - 60]]; view.render()
            try check(attention()?.stringValue == "2 profiles need attention", "attention counts denied and failed profiles")
            snapshot("needs-attention")
            disclosure()?.performClick(nil)
            try check(attention()?.isHidden == true && (try statusText("production")).hasPrefix("Access denied") && (try statusText("engineering")).hasPrefix("Couldn’t check access"), "expanded rows carry their own attention")
            try check((try statusField("production")).toolTip?.contains("permissions") == true && (try statusField("production")).textColor == .systemOrange, "permission failures keep their full guidance")
            view.catalog["sourceChecks"] = [production.id: ["state": "ready", "checkedAt": time - 60, "expiresAt": expiration],
                                            engineering.id: ["state": "ready", "checkedAt": time - 60, "expiresAt": expiration]]; view.render()
            try check(try statusText("production") == "Ready" && (try statusField("production")).toolTip?.contains("Renews automatically.") == true, "a healthy shared profile is Ready, and its tooltip says it renews")
            try check(try statusText("engineering") == "Ready" && primary("engineering") == nil, "an unshared healthy profile reads Ready, with no Share button")
            view.catalog["sourceChecks"] = [engineering.id: ["state": "ready", "checkedAt": time - 7200, "expiresAt": time - 3600]]; view.render()
            try check(try statusText("engineering") == "Ready", "a passed check stays Ready while the sign-in lasts")
            snapshot("signed-in-expanded")
            disclosure()?.performClick(nil)
            try check(attention()?.isHidden == true && profileRows().count == 5, "a healthy collapsed header is quiet")
            snapshot("signed-in-collapsed")
            let reopened = TDBAWSAccessPanel(); reopened.hostConnectionForTesting = true; reopened.clockForTesting = clock; reopened.disclosureStore = disclosures
            disclosure()?.performClick(nil)
            reopened.catalog = view.catalog; reopened.render()
            try check(reopened.list.arrangedSubviews.filter { $0.identifier?.rawValue == "aws-profile-row" }.count == 8, "the disclosure choice persists per sign-in")
            reopened.panel.close()

            // The countdown follows the displayed minute, not only the wall clock.
            view.catalog = signedCatalog(sso("signedIn", end: time + 192 * 60 + 5)); view.render()
            try check(headerText("aws-session-state").hasPrefix("Signed in · 3 h 13 min left · "), "countdown before the minute turns")
            view.clockForTesting = clock.addingTimeInterval(10); view.render()
            try check(headerText("aws-session-state").hasPrefix("Signed in · 3 h 12 min left · "), "countdown updates when the displayed time changes")
            view.clockForTesting = clock

            // Sign-in menu: session length and management.
            view.catalog = signedCatalog(healthy); view.render()
            guard let sessionMenu = headerMenu(), let lengths = item(sessionMenu, "Session Length")?.submenu else { return false }
            try check(lengths.items.first?.title == "Automatic: 8 hours (AWS default)" && lengths.items.first?.state == .on, "automatic length is the default")
            try perform(lengths, "12 hours")
            try check(requested.last?.0 == "aws.session.configure" && requested.last?.1["ssoSessionId"] as? String == sessionID && requested.last?.1["duration"] as? Double == 43200, "custom session length routing")
            try perform(lengths, "Automatic: 8 hours (AWS default)")
            try check(requested.last?.0 == "aws.session.configure" && requested.last?.1["duration"] == nil, "automatic length resets")
            for (title, action) in [("Add Profiles…", "addProfiles"), ("Edit Sign-In…", "editSignIn"), ("Remove Sign-In…", "deleteSignIn")] {
                try perform(sessionMenu, title)
                try check(managed.last?.0 == action && managed.last?.1 == sessionID, "sign-in menu routing: " + title)
            }
            view.catalog = signedCatalog(sso("signedIn", end: time + 3 * 3600, source: "custom")); view.render()
            let customLengths = headerMenu().flatMap { item($0, "Session Length") }?.submenu
            try check(customLengths?.items.first { $0.title == "8 hours" }?.state == .on && customLengths?.items.first?.state == .off, "custom length is checked")
            try check(customLengths?.items.last?.title == "Custom…" && customLengths?.items.filter { $0.state == .on }.count == 1 && customLengths?.items.contains { $0.title.hasSuffix("(set by you)") } == false, "a preset custom length is not listed twice")
            try check(headerField("aws-session-state")?.toolTip?.contains("estimate") == true && headerField("aws-session-state")?.toolTip?.contains("Session Length in the actions menu") == true, "the estimated end explains itself and points to Session Length")
            try check(headerField("aws-session-state", consoleTitle)?.toolTip?.contains("estimate") != true, "a real end time is not called an estimate")

            // Custom…: the exact length an administrator set.
            var customPrompts: [(String, Double)] = []
            view.customLengthForTesting = { customPrompts.append(($0, $1)) }
            var tenHours = sso("signedIn", end: time + 3 * 3600, source: "custom"); tenHours["duration"] = 36000.0
            view.catalog = signedCatalog(tenHours); view.render()
            guard let odd = headerMenu().flatMap({ item($0, "Session Length") })?.submenu else { return false }
            try check(item(odd, "10 hours (set by you)")?.state == .on && odd.items.filter { $0.state == .on }.count == 1, "a length that matches no preset is checked as its own item")
            try check(odd.items.last?.title == "Custom…" && odd.items.dropLast().last?.isSeparatorItem == true && item(odd, "12 hours") != nil && odd.items.first?.title == "Automatic: 8 hours (AWS default)", "Custom follows Automatic and the presets")
            try perform(odd, "Custom…")
            try check(customPrompts.last?.0 == sessionID && customPrompts.last?.1 == 36000, "Custom opens for this sign-in, prefilled with the current length")
            let prefill = AWSSignInPresentation.lengthEntry(36000)
            try check(prefill.text == "10" && prefill.unit == 1 && AWSSignInPresentation.lengthEntry(172800).unit == 2 && AWSSignInPresentation.lengthEntry(5400).text == "90" && AWSSignInPresentation.lengthEntry(5400).unit == 0, "the prefill uses the simplest unit")
            let lengthSheet = AWSSessionLengthSheet(title: "workspace-sso", duration: 36000)
            try check(lengthSheet.field.stringValue == "10" && lengthSheet.units.titleOfSelectedItem == "hours" && lengthSheet.units.itemTitles == ["minutes", "hours", "days"]
                      && lengthSheet.alert.buttons.first?.title == "Save" && lengthSheet.alert.buttons.first?.isEnabled == true && lengthSheet.message.stringValue.isEmpty, "the custom length sheet opens valid")
            lengthSheet.field.stringValue = "91"; lengthSheet.units.selectItem(at: 2); lengthSheet.validate()
            try check(lengthSheet.alert.buttons.first?.isEnabled == false && lengthSheet.message.stringValue == "Enter at most 90 days.", "the sheet validates inline and blocks Save")
            lengthSheet.field.stringValue = "90"; lengthSheet.validate()
            try check(lengthSheet.alert.buttons.first?.isEnabled == true && lengthSheet.message.stringValue.isEmpty, "the sheet clears its error when the length is valid")
            let beforeCustom = requested.count
            try check(view.applyCustomLength(sessionID, text: "10", unit: 1) == nil && requested.count == beforeCustom + 1 && requested.last?.0 == "aws.session.configure"
                      && requested.last?.1["ssoSessionId"] as? String == sessionID && requested.last?.1["duration"] as? Double == 36000, "custom length routing in seconds")
            try check(view.applyCustomLength(sessionID, text: "15", unit: 0) == nil && requested.last?.1["duration"] as? Double == 900
                      && view.applyCustomLength(sessionID, text: "90", unit: 2) == nil && requested.last?.1["duration"] as? Double == 7776000
                      && view.applyCustomLength(sessionID, text: "1.5", unit: 1) == nil && requested.last?.1["duration"] as? Double == 5400, "the accepted range is 15 minutes to 90 days, inclusive")
            let afterValid = requested.count
            try check(view.applyCustomLength(sessionID, text: "14", unit: 0) == "Enter at least 15 minutes." && view.applyCustomLength(sessionID, text: "91", unit: 2) == "Enter at most 90 days."
                      && view.applyCustomLength(sessionID, text: "2161", unit: 1) == "Enter at most 90 days.", "lengths outside the range are refused with the bound")
            for invalid in ["", "abc", "-5", "0", "1e3", "∞"] {
                try check(view.applyCustomLength(sessionID, text: invalid, unit: 1) == "Enter a number, such as 10.", "an unusable length is refused: " + invalid)
            }
            try check(requested.count == afterValid, "a refused length sends nothing")
            view.catalog = signedCatalog(sso("signedIn", end: time + 3 * 3600, editable: false, configure: false)); view.render()
            try check(headerMenu().map(titles) == ["Add Profiles…"], "a sign-in TerminalDB cannot edit or time only offers Add Profiles")

            // Every other header state.
            view.catalog = signedCatalog(sso("signedIn", end: time + 20 * 60)); view.render()
            try check(headerField("aws-session-state")?.textColor == .systemOrange && headerText("aws-session-state").hasPrefix("Signed in · 20 min left · until about ") && headerButton()?.title == "Reauthenticate", "ending soon is highlighted")
            snapshot("ending-soon")
            view.catalog = signedCatalog(sso("signedIn", end: time - 60)); view.render()
            try check(headerText("aws-session-state").hasPrefix("Session may have ended · expected about ") && headerField("aws-session-state")?.toolTip?.contains("Sign in to keep 3 profiles renewing.") == true && headerButton()?.title == "Sign In", "a passed estimate offers Sign In")
            headerButton()?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.start" && requested.last?.1["restart"] == nil, "signing in after a passed estimate is a plain sign-in")
            view.catalog = signedCatalog(sso("signedIn")); view.render()
            try check(headerText("aws-session-state") == "Signed in" && headerField("aws-session-state")?.toolTip?.contains("End time appears after your next sign-in") == true && headerButton()?.title == "Reauthenticate", "a sign-in without a known end still reauthenticates")
            view.catalog = signedCatalog(sso("unknown")); view.render()
            try check(headerText("aws-session-state") == "Sign-in status unknown" && headerButton()?.title == "Sign In" && headerButton()?.bezelColor == .controlAccentColor, "an unknown sign-in offers Sign In")
            view.catalog = signedCatalog(sso("signingIn")); view.catalog["signInProfile"] = production.id
            view.catalog["signInProfiles"] = [engineering.id, production.id]; view.render()
            try check(headerText("aws-session-state") == "Signing in… · finish in your browser" && headerButton()?.title == "Cancel", "a running sign-in offers Cancel")
            try check(try statusText("production") == "Signing in…", "row sign-in progress")
            try check(headerButton(consoleTitle)?.isEnabled == false, "one browser sign-in at a time")
            headerButton()?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.cancel", "header cancel routing")
            try check(view.cancel.isHidden && buttonTitles(view.view).filter { $0.hasPrefix("Cancel") }.count == 2, "a running sign-in has one visible cancel control, in its header")
            // The status refreshes for a moment after a sign-in starts.
            // Cancel stays available throughout.
            view.snapshotStale = true; view.rowsSignature = ""; view.render()
            let cancelsBefore = requested.count
            try check(headerButton()?.title == "Cancel" && headerButton()?.isEnabled == true && headerButton(consoleTitle)?.isEnabled == false, "Cancel stays enabled while the status refreshes")
            headerButton()?.performClick(nil)
            try check(requested.count == cancelsBefore + 1 && requested.last?.0 == "aws.signIn.cancel", "Cancel is sent while the status refreshes")
            view.snapshotStale = false; view.rowsSignature = ""; view.render()
            // A sign-in for a profile that has no header keeps the footer's.
            view.catalog = signedCatalog(healthy); view.catalog["signInProfile"] = migrated.id; view.render()
            try check(!view.cancel.isHidden && view.cancel.isEnabled && headerButton()?.title != "Cancel", "a sign-in without a header keeps the footer cancel")
            view.cancel.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.cancel", "footer cancel routing")

            // A console login is a single row with its own sign-in.
            view.catalog = signedCatalog(healthy); view.render()
            try check(headerText("aws-session-state", consoleTitle) == "Signed in · 11 h left · until " + AWSSignInPresentation.moment(time + 11 * 3600, now: clock), "console login shows the time left and its real end")
            try check(headerText("aws-session-kind", consoleTitle) == "Console login · 999999999999 · user/fixture-admin", "console login shows its identity")
            try check(headerButton(consoleTitle)?.title == "Reauthenticate" && attention(consoleTitle)?.isHidden == true, "console login reauthenticates")
            headerButton(consoleTitle)?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.start" && requested.last?.1["profileId"] as? String == consoleLogin.id && requested.last?.1["restart"] == nil, "console reauthentication is a plain sign-in for its profile")
            guard let consoleMenu = headerMenu(consoleTitle) else { return false }
            try check(item(consoleMenu, "Session Length") == nil && item(consoleMenu, "Add Profiles…") == nil, "console login has no SSO-only actions")
            try perform(consoleMenu, "Share with Approved Macs")
            try check(requested.last?.0 == "aws.source.enable" && requested.last?.1["profileId"] as? String == consoleLogin.id, "console share routing")
            try perform(consoleMenu, "Edit…")
            try check(managed.last?.0 == "editProfile" && managed.last?.1 == consoleLogin.id, "console edit routing")
            try perform(consoleMenu, "Delete Profile…")
            try check(managed.last?.0 == "deleteProfile" && managed.last?.1 == consoleLogin.id, "console delete routing")
            view.catalog["sources"] = [production.id, consoleLogin.id]
            view.catalog["sourceChecks"] = [consoleLogin.id: ["state": "accessDenied"]]; view.render()
            try check(headerText("aws-session-kind", consoleTitle).hasSuffix("Shared from This Mac") && attention(consoleTitle)?.stringValue.hasPrefix("Access denied") == true && !hasRow(consoleTitle), "a console login reports sharing and attention on its one row")
            try perform(headerMenu(consoleTitle) ?? NSMenu(), "Stop Sharing…")
            try check(removals.last?.0 == consoleLogin.id && removals.last?.1 == true, "console stop sharing asks first")
            view.catalog = signedCatalog(healthy, console: console("signedOut")); view.render()
            try check(headerText("aws-session-state", consoleTitle) == "Signed out" && headerField("aws-session-state", consoleTitle)?.toolTip?.contains("Sign in to use this profile.") == true && headerButton(consoleTitle)?.title == "Sign In", "signed-out console login")

            // Row menus: sharing and management live here, not in a button.
            view.catalog = signedCatalog(healthy)
            view.catalog["sourceChecks"] = [production.id: ["state": "ready", "checkedAt": time - 60, "expiresAt": expiration]]; view.render()
            try check(!buttonTitles(view.list).contains { $0.hasPrefix("Share") }, "no row has a Share button")
            let removed = ["Check Access", "Checking Access…", "Copy Profile Name", "Sign In Here…", "Sign In Without Ending Session", "Share This Mac’s Access", "Extend…"]
            try check(!everyMenuTitle().contains { title in removed.contains(title) || title.hasPrefix("Last checked") }, "removed menu items stay removed")
            try check(try titles(menu("engineering")) == ["Share with Approved Macs", "", "Edit…", "Delete Profile…"], "an unshared local profile's menu")
            try check(try titles(menu("production")) == ["Stop Sharing…", "", "Edit…", "Delete Profile…"], "a shared profile's menu")
            try perform(try menu("engineering"), "Share with Approved Macs")
            try check(requested.last?.0 == "aws.source.enable" && requested.last?.1["profileId"] as? String == engineering.id && requested.last?.1.count == 1, "share routing")
            let beforeStop = requested.count
            try perform(try menu("production"), "Stop Sharing…")
            try check(removals.last?.0 == production.id && removals.last?.1 == true && requested.count == beforeStop, "stop sharing confirms before it removes")
            try perform(try menu("engineering"), "Edit…")
            try check(managed.last?.0 == "editProfile" && managed.last?.1 == engineering.id, "edit routing")
            try perform(try menu("engineering"), "Delete Profile…")
            try check(managed.last?.0 == "deleteProfile" && managed.last?.1 == engineering.id, "delete routing")
            try check(try titles(menu("migrated")) == ["Share with Approved Macs", "Use Another Profile Name…", "Remove from This Mac…", "", "Delete Profile…"], "a received profile's menu")
            try perform(try menu("migrated"), "Remove from This Mac…")
            try check(removals.last?.0 == migrated.id && removals.last?.1 == false, "removing a received profile confirms")
            try perform(try menu("migrated"), "Use Another Profile Name…")
            try check(confirmations.last?.0 == migrated.id && confirmations.last?.1 != "migrated", "another profile name is confirmed")
            let beforeReuse = requested.count
            try perform(try menu("migrated"), "Share with Approved Macs")
            try check(requested.count == beforeReuse + 1 && requested.last?.0 == "aws.source.enable" && requested.last?.1["profileId"] as? String == migrated.id, "a ready receiver can share its native sign-in through the menu")

            // The buttons that remain are real work.
            confirmations.removeAll()
            try check(primary(incoming.name)?.title == "Use on This Mac", "one-click import label")
            try check(primary("native-match")?.title == "Use on This Mac…", "native migration label indicates confirmation")
            try check(primary("occupied")?.title == "Use on This Mac…", "collision label indicates confirmation")
            primary(incoming.name)?.performClick(nil)
            try check(requested.last?.0 == "aws.use" && requested.last?.1["profileId"] as? String == incoming.id && requested.last?.1["targetName"] as? String == incoming.name && requested.last?.1["replaceSource"] as? Bool == false, "fresh use is one click")
            try check(confirmations.isEmpty, "fresh import avoids a redundant modal")
            let requestCount = requested.count
            primary("native-match")?.performClick(nil)
            try check(requested.count == requestCount && confirmations.last?.0 == matchingNative.id && confirmations.last?.1 == "native-match", "native migration requires confirmation")
            primary("occupied")?.performClick(nil)
            try check(requested.count == requestCount && confirmations.last?.0 == collision.id && confirmations.last?.1 != "occupied", "name collision requires alias confirmation")
            try check(primary("offline")?.title == "Sync Now", "unavailable receiver sync action")
            primary("offline")?.performClick(nil)
            try check(syncRequests == 1, "sync routing")
            try perform(try menu("offline"), "Sign In on This Mac…")
            try check(requested.last?.0 == "aws.signIn.start" && requested.last?.1["profileId"] as? String == offline.id && requested.last?.1["enroll"] as? Bool == false, "a receiver without usable access can still sign in on this Mac")
            try check(primary("conflict")?.title == "Review…", "conflict review action")
            primary("conflict")?.performClick(nil)
            try check(alerts.last == "conflict needs review", "review explains the conflict")

            // An installed receiver remains ready even when retained native
            // SSO metadata is expired, missing or unreadable.
            for status in ["expired", "missing", "unknown", "current"] {
                view.catalog["authentication"] = [migrated.id: ["state": status, "sessionName": "workspace-sso"]]
                view.render()
                try check(primary("migrated") == nil && (try statusText("migrated")).hasPrefix("Ready"), "receiver ready label")
                try check(item(try menu("migrated"), "Sign In on This Mac…") == nil, "usable received access never invites a sign-in")
            }
            view.catalog = signedCatalog(healthy)
            view.catalog["sourceChecks"] = [migrated.id: ["state": "checkFailed", "needsSharedRenewal": true]]
            var missingAccounts = base["accounts"] as! [[String: Any]]
            for index in missingAccounts.indices where missingAccounts[index]["profileId"] as? String == migrated.id { missingAccounts[index]["available"] = false }
            view.catalog["accounts"] = missingAccounts; view.render()
            try check(primary("migrated")?.title == "Sync Now", "missing receiver credentials retain sync recovery")
            view.catalog["accounts"] = base["accounts"]; view.render()
            try check(primary("migrated") == nil && (try statusText("migrated")).hasPrefix("Ready"), "fresh shared credentials restore Ready")
            view.catalog = signedCatalog(healthy)
            view.catalog["sourceChecks"] = [production.id: ["state": "checking", "expiresAt": expiration]]; view.render()
            try check(try statusText("production") == "Ready", "automatic renewal keeps healthy access ready")
            for (name, id) in [("production", production.id), ("engineering", engineering.id)] {
                for (failure, prefix) in [("networkUnavailable", "Can’t reach AWS"), ("accessDenied", "Access denied"), ("checkFailed", "Couldn’t check access")] {
                    view.catalog["sourceChecks"] = [id: ["state": failure]]; view.render()
                    try check(primary(name) == nil && headerButton()?.title == "Reauthenticate", "non-authentication failures do not invite sign-in")
                    try check((try statusText(name)).hasPrefix(prefix), "failure status is inline: " + failure)
                }
            }

            // Add… and a configuration TerminalDB must not write.
            view.catalog = signedCatalog(healthy); view.render()
            try check(view.addButton.title == "Add…" && !view.addButton.isHidden && view.addButton.isEnabled, "Add is offered on the Profiles page")
            view.addButton.performClick(nil)
            try check(managed.last?.0 == "addSignIn", "Add routing")
            view.catalog["configWritable"] = false; view.catalog["configIssue"] = "The AWS configuration file is a symbolic link."; view.render()
            let managedBefore = managed.count
            view.addButton.performClick(nil); view.manage(.addSignIn); view.manage(.deleteProfile(engineering.id))
            try check(!view.addButton.isEnabled && view.addButton.toolTip == "The AWS configuration file is a symbolic link." && managed.count == managedBefore, "Add is disabled with the reason when the configuration is not writable")
            try check(headerMenu().flatMap { item($0, "Add Profiles…") }?.isEnabled == false && item(try menu("engineering"), "Edit…")?.isEnabled == false
                      && item(try menu("engineering"), "Delete Profile…")?.isEnabled == false, "management items are disabled when the configuration is not writable")
            try check(item(try menu("engineering"), "Share with Approved Macs")?.isEnabled == true && headerButton()?.isEnabled == true, "sign-in and sharing do not need a writable configuration")
            // The service also reports such sign-ins as not editable. Their
            // items stay in the menu, disabled, and the reason is on the page.
            view.catalog = signedCatalog(sso("signedIn", end: time + 3 * 3600, editable: false))
            view.catalog["configWritable"] = false; view.catalog["configIssue"] = "The AWS configuration file is a symbolic link."; view.render()
            for title in ["Add Profiles…", "Edit Sign-In…", "Remove Sign-In…"] {
                try check(headerMenu().flatMap { item($0, title) }?.isEnabled == false && headerMenu().flatMap { item($0, title) }?.toolTip == "The AWS configuration file is a symbolic link.", "a sign-in keeps its management item, disabled with the reason: " + title)
            }
            try check(item(try menu("engineering"), "Edit…") != nil && item(try menu("engineering"), "Delete Profile…") != nil
                      && item(headerMenu(consoleTitle) ?? NSMenu(), "Edit…")?.isEnabled == false && item(headerMenu(consoleTitle) ?? NSMenu(), "Delete Profile…")?.isEnabled == false, "profiles keep Edit and Delete, disabled")
            view.panel.contentView?.layoutSubtreeIfNeeded()
            try check(!view.configNotice.isHidden && view.configNotice.stringValue == "The AWS configuration file is a symbolic link." && view.configNotice.frame.height > 0
                      && abs(view.configNotice.convert(view.configNotice.bounds, to: nil).minY - view.addButton.convert(view.addButton.bounds, to: nil).maxY) < 20, "the reason is written beside Add, not only in a tooltip")
            snapshot("read-only-configuration", size: NSSize(width: 700, height: 560))
            view.catalog["configWritable"] = true; view.catalog["configIssue"] = ""; view.render()
            try check(view.configNotice.isHidden, "a writable configuration shows no notice")

            // The editor sends through the panel's own path.
            view.catalog = signedCatalog(healthy); view.render()
            var editorReplies: [[String: Any]] = []
            view.send("aws.profile.add", ["signInId": sessionID]) { editorReplies.append($0) }
            try check(requested.last?.0 == "aws.profile.add" && requested.last?.1["signInId"] as? String == sessionID && editorReplies.count == 1 && editorReplies[0]["error"] == nil, "editor operations use the panel's request path")
            // Renaming a sign-in or changing its Region gives it a new id.
            // Whether its profiles were showing follows it.
            let renamedID = String(repeating: "b", count: 64)
            view.replyForTesting = { operation, _ in operation == "aws.signIn.save" ? ["signInId": renamedID] : [:] }
            try check(disclosures.isExpanded(sessionID) && !disclosures.isExpanded(renamedID), "fixture sign-in is expanded before its rename")
            view.send("aws.signIn.save", ["id": sessionID, "name": "workspace-renamed", "startURL": "https://example.awsapps.com/start", "region": "us-west-2"]) { editorReplies.append($0) }
            try check(disclosures.isExpanded(renamedID) && !disclosures.isExpanded(sessionID) && editorReplies.last?["signInId"] as? String == renamedID, "a renamed sign-in keeps its disclosure under its new id")
            var renamed = healthy; renamed["id"] = renamedID; renamed["name"] = "workspace-renamed"
            view.catalog = signedCatalog(renamed); view.render()
            try check(profileRows().count == 8 && hasRow("engineering"), "the renamed sign-in still shows its profiles")
            view.send("aws.signIn.save", ["id": renamedID, "name": "workspace-sso", "startURL": "https://example.awsapps.com/start", "region": "us-east-1"]) { _ in }
            try check(disclosures.isExpanded(renamedID) && !disclosures.isExpanded(sessionID), "a save that reports the same id moves nothing")
            disclosures.setExpanded(renamedID, false); disclosures.setExpanded(sessionID, false)
            view.send("aws.signIn.save", ["id": sessionID, "name": "x", "startURL": "https://example.awsapps.com/start", "region": "us-east-1"]) { _ in }
            try check(!disclosures.isExpanded(renamedID), "a collapsed sign-in stays collapsed across a rename")
            view.replyForTesting = nil; disclosures.setExpanded(sessionID, true)

            // Two profiles for one account and role are two rows, and the
            // count matches the configuration.
            let twinA = profile("twin-admin", "111111111111"), twinB = profile("twin-admin-copy", "111111111111")
            try check(twinA.id == twinB.id && twinA.id == engineering.id, "fixture twins share one identity")
            var twins = signedCatalog(healthy)
            twins["profiles"] = try [object(twinA), object(twinB), object(production), object(consoleLogin)]
            twins["configuredProfileIDs"] = [twinA.id, production.id, consoleLogin.id]
            twins["localProfileNames"] = ["twin-admin", "twin-admin-copy", "production", "admin-console"]
            twins["accounts"] = [[String: Any]](); twins["installed"] = [[String: Any]]()
            var twinSSO = healthy; twinSSO["profileIds"] = [twinA.id, production.id].sorted(); twins["signIns"] = [twinSSO, console()]
            view.catalog = twins; view.render()
            try check(disclosure()?.title == "3 profiles" && hasRow("twin-admin") && hasRow("twin-admin-copy") && hasRow("production") && profileRows().count == 3, "every configured name is listed and counted")
            try check((try control("twin-admin-copy", "aws-profile-name") as? NSTextField)?.toolTip?.contains("same account and role as twin-admin") == true, "a twin says which name it shares an identity with")
            for name in ["twin-admin", "twin-admin-copy"] {
                try check(try titles(menu(name)) == ["Share with Approved Macs", "", "Edit…", "Delete Profile…"], "each name has its own actions: " + name)
                try perform(try menu(name), "Edit…")
                try check(managed.last?.0 == "editProfile" && managed.last?.1 == twinA.id && view.lastManagedName == name, "a twin row's Edit carries its own name: " + name)
                try perform(try menu(name), "Delete Profile…")
                try check(managed.last?.0 == "deleteProfile" && managed.last?.1 == twinA.id && view.lastManagedName == name, "a twin row's Delete carries its own name: " + name)
            }
            disclosure()?.performClick(nil)
            try check(disclosure()?.title == "3 profiles" && profileRows().isEmpty, "the collapsed count still matches the configuration")
            disclosure()?.performClick(nil)
            let consoleTwin = AWSProfileDescriptor(name: "admin-console-copy", kind: "login", loginSession: "arn:aws:iam::999999999999:user/fixture-admin")
            twins["profiles"] = try [object(twinA), object(production), object(consoleLogin), object(consoleTwin)]; view.catalog = twins; view.render()
            try check(consoleTwin.id == consoleLogin.id && header(consoleTitle) != nil && hasRow("admin-console-copy") && !hasRow(consoleTitle), "a second name for a console login is listed under its header")

            // More sign-ins than fit: nothing draws outside the list, an edge
            // line marks where rows continue, and the scroller is standard.
            var many: [[String: Any]] = []
            for index in 0..<6 {
                var value = sso(index % 2 == 0 ? "signedIn" : "signedOut", end: index % 2 == 0 ? time + 3600 * Double(index + 2) : nil)
                value["id"] = String(repeating: String(index), count: 64); value["name"] = "fixture-sign-in-\(index)"
                value["profileIds"] = index == 0 ? [engineering.id, production.id] : [String](); value["start"] = ["ssoSession": "fixture-sign-in-\(index)"]
                many.append(value)
            }
            view.catalog = signedCatalog(healthy); view.catalog["signIns"] = many; view.render()
            view.panel.setContentSize(NSSize(width: 600, height: 520)); view.panel.contentView?.layoutSubtreeIfNeeded(); view.list.layoutSubtreeIfNeeded()
            view.render(); view.updateListEdges()
            guard let content = view.panel.contentView else { return false }
            let listClip = view.scroll.contentView.convert(view.scroll.contentView.bounds, to: content)
            try check(view.list.frame.height > view.scroll.contentView.bounds.height && view.scroll.hasVerticalScroller && view.scroll.autohidesScrollers && view.scroll.verticalScroller != nil, "a long list scrolls with the standard scroller")
            try check(view.topEdge.isHidden && !view.bottomEdge.isHidden, "an edge line shows that rows continue below")
            try check(!listClip.intersects(view.subtitle.convert(view.subtitle.bounds, to: content)) && !listClip.intersects(view.addButton.convert(view.addButton.bounds, to: content))
                      && !listClip.intersects(view.status.convert(view.status.bounds, to: content)), "rows are confined between the description and the footer")
            snapshot("many-sign-ins-minimum", size: NSSize(width: 600, height: 520))
            view.scroll.contentView.scroll(to: NSPoint(x: 0, y: 40)); view.scroll.reflectScrolledClipView(view.scroll.contentView); view.updateListEdges()
            try check(!view.topEdge.isHidden && !view.bottomEdge.isHidden, "both edges are marked in the middle of the list")
            snapshot("many-sign-ins-scrolled", size: NSSize(width: 600, height: 520))
            view.scroll.contentView.scroll(to: NSPoint(x: 0, y: view.list.frame.height - view.scroll.contentView.bounds.height)); view.updateListEdges()
            try check(!view.topEdge.isHidden && view.bottomEdge.isHidden, "the bottom edge clears at the end of the list")
            view.scroll.contentView.scroll(to: .zero); view.catalog = signedCatalog(healthy); disclosures.setExpanded(sessionID, false); view.rowsSignature = ""; view.render()
            view.panel.setContentSize(NSSize(width: 700, height: 1100)); view.panel.contentView?.layoutSubtreeIfNeeded(); view.render(); view.updateListEdges()
            try check(view.topEdge.isHidden && view.bottomEdge.isHidden, "a list that fits shows no edge lines")
            disclosures.setExpanded(sessionID, true); view.rowsSignature = ""; view.render()
            let editorHost = view.editor
            try check(editorHost.isKind(of: AWSProfileEditor.self) && view.editor === editorHost, "one editor is kept for the panel")

            // Long names at the smallest window: everything truncates, nothing
            // overlaps or wraps, and the full text stays in tooltips.
            let longSession = "platform-engineering-production-identity-center-primary-session-for-all-teams"
            let longProfile = AWSProfileDescriptor(name: "analytics-warehouse-production-read-only-quarterly-reporting-profile", kind: "sso", ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1",
                                                   accountID: "121212121212", roleName: "AnalyticsWarehouseQuarterlyReportingReadOnlyAccessRole", ssoSessionName: longSession)
            let longConsole = AWSProfileDescriptor(name: "break-glass-administrator-console-login-for-the-payments-organization", kind: "login",
                                                   loginSession: "arn:aws:sts::343434343434:assumed-role/OrganizationAccountAccessRoleForPayments/first.last@example.com")
            var longSSO = sso("signedIn", end: time + 89 * 86400 + 23 * 3600 + 59 * 60, source: "custom")
            longSSO["name"] = longSession; longSSO["profileIds"] = [longProfile.id]; longSSO["start"] = ["profileId": longProfile.id]
            var longLogin = console("signedOut"); longLogin["id"] = longConsole.id; longLogin["name"] = longConsole.name
            longLogin["profileIds"] = [longConsole.id]; longLogin["start"] = ["profileId": longConsole.id]; longLogin["endedAt"] = time - 40 * 86400
            view.catalog = ["profiles": try [object(longProfile), object(longConsole)], "configuredProfileIDs": [longProfile.id, longConsole.id],
                            "accounts": try [account(longProfile)], "installed": [[String: Any]](), "sources": [longProfile.id, longConsole.id],
                            "sourceChecks": [longProfile.id: ["state": "accessDenied", "checkedAt": time - 60]],
                            "signIns": [longSSO, longLogin], "configWritable": true, "configIssue": ""]
            view.disclosureStore.setExpanded(sessionID, false); view.rowsSignature = ""; view.render()
            try check(attention(longSession)?.stringValue == "1 profile needs attention", "long-name fixture rolls up attention")
            try checkLayout(600, height: 520)
            snapshot("long-names-minimum-collapsed", size: NSSize(width: 600, height: 520))
            view.disclosureStore.setExpanded(sessionID, true); view.rowsSignature = ""; view.render()
            try checkLayout(600, height: 520)
            try check(headers().count == 2 && profileRows().count == 1 && headerField("aws-session-name", longSession)?.toolTip == longSession, "long names keep their full text in a tooltip")
            snapshot("long-names-minimum", size: NSSize(width: 600, height: 520))
            try check(view.panel.minSize.width == 600 && view.panel.minSize.height == 520, "the smallest window is the one checked")

            // Older execution Macs do not publish sign-ins. Rows keep their own
            // sign-in, and nothing is derived from the old session list.
            view.catalog = base
            view.catalog["ssoSessions"] = [["id": sessionID, "name": "workspace-sso", "startURL": "https://example.awsapps.com/start", "profileIds": [engineering.id, production.id], "state": "signedOut"]]
            view.render()
            try check(headers().isEmpty && profileRows().count == 9 && view.list.arrangedSubviews.allSatisfy { $0.identifier?.rawValue != "aws-group-heading" }, "without sign-ins the list is flat")
            try check(primary("production")?.title == "Sign In" && !buttonTitles(view.list).contains { $0.hasPrefix("Share") }, "fallback rows keep direct sign-in and no Share button")
            // An older service does not check by itself, so an unchecked row
            // keeps the check that still works there.
            try check(primary("engineering")?.title == "Check Access" && primary("engineering")?.isEnabled == true && (try statusText("engineering")) == "Not checked" && primary(consoleTitle)?.title == "Check Access", "an unchecked fallback row offers its check")
            primary("engineering")?.performClick(nil)
            try check(requested.last?.0 == "aws.check" && requested.last?.1["profileId"] as? String == engineering.id && requested.last?.1["manual"] as? Bool == true, "fallback check routing")
            view.catalog["sourceChecks"] = [engineering.id: ["state": "checking"]]; view.render()
            try check(primary("engineering") == nil && (try statusText("engineering")) == "Checking…", "a running fallback check shows progress, not a second button")
            view.catalog["sourceChecks"] = base["sourceChecks"]; view.render()
            try check(view.subtitle.stringValue == "Manage profiles for commands on This Mac. Existing profiles are detected automatically.", "an older service is not described as checking automatically")
            primary("production")?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.start" && requested.last?.1["profileId"] as? String == production.id && requested.last?.1["enroll"] as? Bool == false, "fallback sign-in routing never starts sharing")
            try check(try statusText("production") == "Ready · Sign in to keep renewal working", "fallback keeps renewal warning")
            try check(view.addButton.isHidden && !everyMenuTitle().contains { ["Edit…", "Delete Profile…", "Add Profiles…"].contains($0) }, "management needs a service that publishes sign-ins")
            try check(try titles(menu("engineering")) == ["Share with Approved Macs"], "fallback rows still share from the menu")
            snapshot("legacy")

            view.catalog = base; view.peerState = ["awsPeers": []]; view.render()
            guard let choose = allSubviews(view.list).compactMap({ $0 as? NSButton }).first(where: { $0.title == "Choose Macs" }) else { return false }
            choose.performClick(nil)
            try check(view.tabs.selectedSegment == 1 && view.addButton.isHidden, "source setup opens Sharing")
            view.catalog = [:]; view.tabs.selectedSegment = 0; view.render()
            guard let setup = allSubviews(view.list).compactMap({ $0 as? NSButton }).first(where: { $0.title == "Set Up Sharing" }) else { return false }
            setup.performClick(nil)
            try check(view.tabs.selectedSegment == 1, "empty setup opens Sharing")

            // Nothing configured: a short explanation and Add.
            view.catalog = ["profiles": [[String: Any]](), "accounts": [[String: Any]](), "installed": [[String: Any]](), "signIns": [[String: Any]](), "configWritable": true, "configIssue": ""]
            view.backToProfiles()
            let emptyText = allSubviews(view.list).compactMap { ($0 as? NSTextField)?.stringValue }
            guard let emptyAdd = allSubviews(view.list).first(where: { $0.identifier?.rawValue == "aws-empty-add" }) as? NSButton else { return false }
            try check(emptyText.contains("No AWS profiles on This Mac yet") && emptyAdd.title == "Add…" && emptyAdd.isEnabled && view.addButton.isHidden, "the empty state invites adding, once")
            snapshot("empty")
            let managedBeforeEmpty = managed.count
            emptyAdd.performClick(nil)
            try check(managed.last?.0 == "addSignIn" && managed.count == managedBeforeEmpty + 1, "empty state Add routing")
            try check((allSubviews(view.list).first { $0.identifier?.rawValue == "aws-empty-title" } as? NSTextField)?.stringValue == "No AWS profiles on This Mac yet", "an empty list invites adding")
            view.catalog["configWritable"] = false; view.catalog["configIssue"] = "The AWS configuration file is a symbolic link."; view.render()
            // A configuration that cannot be used is said at the top, in
            // place of the invitation, and not a second time at the bottom.
            let unusableTitle = (allSubviews(view.list).first { $0.identifier?.rawValue == "aws-empty-title" } as? NSTextField)?.stringValue ?? ""
            let unusableText = (allSubviews(view.list).first { $0.identifier?.rawValue == "aws-empty-text" } as? NSTextField)?.stringValue ?? ""
            try check(unusableTitle == "TerminalDB cannot use the AWS configuration on This Mac" && unusableText.hasPrefix("The AWS configuration file is a symbolic link.") && view.configNotice.isHidden
                      && !allSubviews(view.list).contains { ($0 as? NSTextField)?.stringValue.contains("No AWS profiles on This Mac yet") == true }, "a configuration that cannot be used is the headline of an empty list")
            snapshot("empty-unusable-configuration", size: NSSize(width: 600, height: 520))
            try check((allSubviews(view.list).first { $0.identifier?.rawValue == "aws-empty-add" } as? NSButton)?.isEnabled == false, "empty state Add respects a configuration that is not writable")
            view.catalog["configWritable"] = true; view.catalog["signIns"] = [bare]; view.render()
            try check(headers().count == 1 && allSubviews(view.list).allSatisfy { $0.identifier?.rawValue != "aws-empty-add" } && !view.addButton.isHidden, "a sign-in without profiles is not an empty list")

            // Sign-in wording is deterministic.
            var learned = sso("signedIn", end: time + 5400, source: "learned"); learned["name"] = ""
            let wording = AWSSignInPresentation.signIns(catalog: ["signIns": [learned]]) ?? []
            try check(wording.first?.lengthDescription == "8 hours (measured)" && wording.first?.title == "example.awsapps.com" && AWSSignInPresentation.length(27000) == "7 hours 30 min" && AWSSignInPresentation.length(604800) == "7 days", "session length wording")
            try check(AWSSignInPresentation.remaining(5400) == "1 h 30 min" && AWSSignInPresentation.remaining(59) == "1 min", "remaining wording")
            try check(AWSSignInPresentation.moment(time - 86400, now: clock).hasPrefix("yesterday "), "relative day wording")
            try check(AWSSignInPresentation.signIns(catalog: base) == nil && AWSSignInPresentation.signIns(catalog: ["signIns": [[String: Any]]()])?.isEmpty == true, "absent sign-ins differ from none")
            // Catalog phase is persistent service history. A completed old
            // sign-in must not replace feedback for a newer Sync or Sharing
            // action; active progress and newly completed sign-ins still show.
            let completed = "SSO session signed in. Its profiles can renew access on this Mac."
            let progress = "Complete AWS sign-in in your browser."
            let checking = "Checking your approved Macs for updated access…"
            view.catalog = base
            view.lastPhase = nil; view.status.stringValue = ""; view.pending = false; view.actionError = nil
            view.applyCatalogStatus(["phase": completed])
            try check(view.status.stringValue.isEmpty, "initial historical sign-in completion is hidden")
            view.status.stringValue = checking
            view.applyCatalogStatus(["phase": completed])
            try check(view.status.stringValue == checking, "historical completion preserves sync feedback")
            view.applyCatalogStatus(["phase": progress, "signInProfile": engineering.id])
            try check(view.status.stringValue == progress, "active sign-in progress is visible")
            view.status.stringValue = checking
            view.applyCatalogStatus(["phase": progress, "signInProfile": engineering.id])
            try check(view.status.stringValue == progress, "active sign-in remains visible without phase changes")
            view.applyCatalogStatus(["phase": completed])
            try check(view.status.stringValue == completed, "new completion is visible")
            view.status.stringValue = "Sharing preferences saved."
            view.applyCatalogStatus(["phase": completed])
            try check(view.status.stringValue == "Sharing preferences saved.", "historical completion preserves sharing feedback")
            view.pending = true; view.status.stringValue = "Updating AWS access…"
            view.applyCatalogStatus(["phase": progress, "signInProfile": engineering.id])
            try check(view.status.stringValue == "Updating AWS access…" && view.lastPhase == completed, "pending action preserves feedback without consuming phase transition")
            view.pending = false
            view.applyCatalogStatus(["phase": progress, "signInProfile": engineering.id])
            try check(view.status.stringValue == progress, "phase transition displays after pending action")
            view.actionError = "Could not sync approved Macs."
            view.applyCatalogStatus(["phase": completed])
            try check(view.status.stringValue == view.actionError, "action error takes precedence over service history")
            view.actionError = nil; view.status.stringValue = "Waiting for this Mac’s background service…"
            view.applyCatalogStatus(["phase": completed])
            try check(view.status.stringValue.isEmpty, "connected catalog clears connection wait feedback")
            // With sign-in headers, the line under the list does not repeat
            // them. It speaks only when the service says more.
            view.catalog = signedCatalog(healthy); view.lastPhase = nil; view.status.stringValue = ""
            view.applyCatalogStatus(["phase": ""])
            view.applyCatalogStatus(["phase": progress, "signInProfile": engineering.id])
            try check(view.status.stringValue.isEmpty && view.status.isHidden, "sign-in progress is left to the header")
            view.applyCatalogStatus(["phase": completed])
            try check(view.status.stringValue.isEmpty && view.status.isHidden, "a finished sign-in is left to the header")
            view.applyCatalogStatus(["phase": "Signed in."])
            try check(view.status.stringValue.isEmpty, "Signed in is not repeated under the list")
            // The words do not decide. Healthy sign-ins keep the line quiet
            // even when the sentence sounds like trouble.
            view.applyCatalogStatus(["phase": "No failed or denied checks remain. Nothing could not be renewed."])
            try check(view.status.stringValue.isEmpty && view.status.isHidden, "a problem word under healthy sign-ins shows nothing")
            // Another sign-in needing attention is not a reason either: a
            // success or progress sentence stays out of the line unless the
            // service flags it.
            view.catalog = signedCatalog(sso("signedOut")); view.lastPhase = ""
            for calm in ["All set.", "SSO session signed in. Its profiles can renew access on this Mac.", "Complete AWS sign-in in your browser on this Mac."] {
                view.lastPhase = ""; view.applyCatalogStatus(["phase": calm])
                try check(view.status.stringValue.isEmpty && view.status.isHidden, "a calm sentence is not shown because a sign-in is signed out: " + calm)
            }
            view.catalog["phaseNeedsAttention"] = true; view.lastPhase = ""
            view.applyCatalogStatus(["phase": "All set."])
            try check(view.status.stringValue == "All set." && !view.status.isHidden, "a sentence the service flags is shown")
            view.catalog["phaseNeedsAttention"] = false; view.lastPhase = ""; view.status.stringValue = ""
            // An attempt is judged by what became of its sign-in.
            func phaseSnapshot(_ signIn: [String: Any], _ phase: String, signing: String = "") -> NSDictionary {
                var value = signedCatalog(signIn); value["phase"] = phase; value["signInProfile"] = signing
                return ["catalog": value, "state": "ready", "stale": false]
            }
            view.status.stringValue = ""
            view.applyStatusSnapshot(phaseSnapshot(sso("signedOut"), ""))
            view.applyStatusSnapshot(phaseSnapshot(sso("signingIn"), progress, signing: engineering.id))
            try check(view.status.stringValue.isEmpty, "a running attempt is left to its header")
            view.applyStatusSnapshot(phaseSnapshot(sso("signedOut"), "The browser window was closed."))
            try check(view.status.stringValue == "The browser window was closed.", "an attempt that ended signed out is reported, whatever its words")
            view.applyStatusSnapshot(phaseSnapshot(sso("signingIn"), progress, signing: engineering.id))
            view.applyStatusSnapshot(phaseSnapshot(sso("signedIn", end: time + 8 * 3600), "No failed sign-in. Access was not denied."))
            try check(view.status.stringValue.isEmpty && view.status.isHidden, "an attempt that signed in is quiet, whatever its words")
            // Reauthenticating: still signed in either way, so only a newer
            // sign-in time counts as success.
            view.applyStatusSnapshot(phaseSnapshot(sso("signingIn", end: time + 8 * 3600), progress, signing: engineering.id))
            view.applyStatusSnapshot(phaseSnapshot(sso("signedIn", end: time + 8 * 3600), "The earlier session is kept."))
            try check(view.status.stringValue == "The earlier session is kept.", "a reauthentication that changed nothing is reported")
            view.applyStatusSnapshot(phaseSnapshot(sso("signingIn", end: time + 8 * 3600), progress, signing: engineering.id))
            view.applyStatusSnapshot(phaseSnapshot(sso("signedIn", end: time + 9 * 3600), completed))
            try check(view.status.stringValue.isEmpty, "a reauthentication that renewed the session is quiet")
            view.catalog = signedCatalog(healthy); view.attemptBefore = nil; view.attemptRunning = false; view.settledSignIns.removeAll()
            view.lastPhase = nil; view.status.stringValue = ""
            view.applyActionResult("aws.signIn.start", result: ["accepted": true])
            try check(view.status.stringValue.isEmpty && view.status.isHidden, "a started sign-in is left to the header")
            view.applyActionResult("aws.signIn.start", result: ["error": "AWS sign-in could not start."])
            try check(view.status.stringValue == "AWS sign-in could not start.", "a refused start is reported")
            view.actionError = nil; view.status.stringValue = ""; view.lastPhase = nil

            // Sign In to All: one button when two or more sign-ins need it.
            var secondSSO = sso("signedOut"); secondSSO["id"] = String(repeating: "c", count: 64); secondSSO["name"] = "second-sso"
            secondSSO["profileIds"] = [String](); secondSSO["start"] = ["ssoSession": "second-sso"]
            // One run for this Mac: a private one here, so nothing outside this test moves it.
            let run = TDBAWSSignInChain(); view.chain = run
            try check(TDBAWSAccessPanel().chain === TDBAWSSignInChain.shared, "the page uses the run shared with the footer and the menu")
            let secondID = String(repeating: "c", count: 64)
            let chainNames = [sessionID: "workspace-sso", secondID: "second-sso", consoleLogin.id: "admin-console"]
            func chainSnapshot(_ states: [String: String] = [:], stale: Bool = false) -> NSDictionary {
                func state(_ id: String) -> String { states[id] ?? "signedOut" }
                let first = sso(state(sessionID), end: state(sessionID) == "signedIn" ? time + 3600 : nil)
                var second = secondSSO; second["state"] = state(secondID)
                if state(secondID) == "signedIn" { second["signedInAt"] = time - 60; second["expectedEnd"] = time + 3600; second["endedAt"] = nil }
                // Used before, so it is part of a run. A sign-in never used
                // here is left out of Sign In to All, as in the footer.
                var third = console(state(consoleLogin.id))
                if state(consoleLogin.id) == "signedOut" { third["endedAt"] = time - 300 }
                var value = signedCatalog(first, console: third); value["signIns"] = [first, second, third]
                return ["catalog": value, "state": stale ? "stale" : "ready", "stale": stale]
            }
            func chainFooter(_ snapshot: NSDictionary) -> NSDictionary { TDBAWSFooterPresentation.footer(for: snapshot, local: true, now: clock) }
            view.applyStatusSnapshot(["catalog": signedCatalog(healthy, console: console("signedOut")), "state": "ready", "stale": false])
            try check(view.signInAllBar.isHidden, "one sign-in that needs signing in has no Sign In to All")
            view.applyStatusSnapshot(chainSnapshot())
            view.panel.contentView?.layoutSubtreeIfNeeded()
            // The order is the footer popover's, so every surface agrees.
            let order = ((chainFooter(chainSnapshot()) as? [String: Any])?["rows"] as? [[String: Any]] ?? []).filter { $0["needsSignIn"] as? Bool == true }.compactMap { $0["id"] as? String }
            try check(order.count == 3 && Set(order) == Set(chainNames.keys), "all three fixtures need a sign-in: \(order.count)")
            func chainName(_ index: Int) -> String { chainNames[order[index]] ?? "" }
            func startsSignIn(_ request: (String, [String: Any])?, _ index: Int) -> Bool {
                guard let request, request.0 == "aws.signIn.start", request.1.count == 1 else { return false }
                switch order[index] {
                case sessionID: return request.1["profileId"] as? String == engineering.id
                case secondID: return request.1["ssoSession"] as? String == "second-sso"
                default: return request.1["profileId"] as? String == consoleLogin.id
                }
            }
            try check(!view.signInAllBar.isHidden && view.signInAllButton.title == "Sign In to All" && view.signInAllButton.isEnabled && !view.signInAllButton.isHidden
                      && view.signInAllText.stringValue == "3 sign-ins need you to sign in.", "several signed-out sign-ins offer Sign In to All")
            if let content = view.panel.contentView {
                let bar = view.signInAllBar.convert(view.signInAllBar.bounds, to: content), listRect = view.scroll.convert(view.scroll.bounds, to: content)
                try check(bar.minY >= listRect.maxY && bar.maxY <= view.subtitle.convert(view.subtitle.bounds, to: content).minY + 60 && view.signInAllButton.fittingSize.width <= view.signInAllButton.frame.width + 1, "Sign In to All sits above the list")
            }
            let arranged = view.list.arrangedSubviews
            let setupIndex = arranged.firstIndex { $0.identifier?.rawValue == "aws-sharing-setup" }
            let lastRow = arranged.lastIndex { ["aws-session-row", "aws-profile-row", "aws-group-heading"].contains($0.identifier?.rawValue ?? "") }
            try check(arranged.first?.identifier?.rawValue == "aws-session-row" && setupIndex != nil && lastRow != nil && setupIndex! > lastRow!
                      && arranged.filter { $0.identifier?.rawValue == "aws-sharing-setup" }.count == 1, "Choose Macs comes after the sign-ins and profiles, not between Sign In to All and the list")
            snapshot("sign-in-to-all", size: NSSize(width: 600, height: 520))
            let beforeAll = requested.count
            view.signInAllButton.performClick(nil)
            try check(requested.count == beforeAll + 1 && startsSignIn(requested.last, 0) && run.currentID == order[0] && run.total == 3 && run.owner === view, "the first sign-in starts with its own payload, unchanged, in the shared run")
            try check(view.signInAllButton.isHidden && view.signInAllText.stringValue == "Signing in to " + chainName(0) + " (1 of 3). Cancel on that sign-in stops the rest.", "the run says where it is")
            try check(headerText("aws-session-state", chainName(0)) == "Starting sign-in…" && headerButton(chainName(0)) == nil, "the sign-in just asked for says so")
            for index in [1, 2] {
                try check(headerText("aws-session-state", chainName(index)) == "Waiting to sign in…" && headerButton(chainName(index)) == nil
                          && headerField("aws-session-state", chainName(index))?.toolTip?.contains("Sign In to All signs in to each one in turn.") == true, "a sign-in waiting its turn says so, with no dead button: " + chainName(index))
            }
            snapshot("sign-in-to-all-running", size: NSSize(width: 600, height: 520))
            view.signInAllButton.performClick(nil); view.signInToAll()
            try check(requested.count == beforeAll + 1, "a running run cannot be started twice")
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signingIn"]))
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signingIn"]))
            try check(requested.count == beforeAll + 1 && headerButton(chainName(0))?.title == "Cancel" && headerText("aws-session-state", chainName(1)) == "Waiting to sign in…", "one sign-in at a time")
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn"], stale: true))
            try check(requested.count == beforeAll + 1, "the next sign-in waits for a fresh status")
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn"]))
            try check(requested.count == beforeAll + 2 && startsSignIn(requested.last, 1)
                      && view.signInAllText.stringValue.hasPrefix("Signing in to " + chainName(1) + " (2 of 3)"), "the next starts when the previous finishes")
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn"]))
            try check(requested.count == beforeAll + 2, "a start that has not shown yet is given a moment")
            // A refused start does not hold up the rest.
            run.skipCurrent()
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn"]))
            try check(requested.count == beforeAll + 3 && startsSignIn(requested.last, 2) && view.signInAllText.stringValue.hasPrefix("Signing in to " + chainName(2) + " (3 of 3)"), "the run moves on after a refused start")
            // Cancel on the active header stops the run.
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn", order[2]: "signingIn"]))
            try check(headerButton(chainName(2))?.title == "Cancel" && run.currentID == order[2], "the active sign-in offers Cancel")
            headerButton(chainName(2))?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.cancel" && !run.isRunning && run.waitingIDs.isEmpty, "Cancel on the active header stops the run")
            let afterCancel = requested.count
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn"]))
            try check(requested.count == afterCancel && !view.signInAllBar.isHidden && !view.signInAllButton.isHidden && view.signInAllText.stringValue == "2 sign-ins need you to sign in."
                      && headerText("aws-session-state", chainName(1)).hasPrefix("Signed out") && headerButton(chainName(1))?.title == "Sign In" && headerButton(chainName(1))?.isEnabled == true, "a stopped run starts nothing more and offers the buttons again")

            // A run started outside the page (the footer popover or the app
            // menu) shows the same progress here, and the page sends nothing
            // the starter already sent.
            let outside = chainSnapshot([order[0]: "signedIn"])
            let starter = NSObject()
            run.begin(chainFooter(outside)); run.owner = starter
            let sentOutside = run.advance(chainFooter(outside), now: clock) as? [String: Any]
            try check(sentOutside?["signIn"] as? String == order[1] && requested.count == afterCancel, "the starter sends the first request itself")
            try check(!view.signInAllBar.isHidden && view.signInAllButton.isHidden && view.signInAllText.stringValue == "Signing in to " + chainName(1) + " (1 of 2). Cancel on that sign-in stops the rest.", "a run started outside the page shows its progress on the page")
            try check(headerText("aws-session-state", chainName(2)) == "Waiting to sign in…" && headerButton(chainName(2)) == nil && headerText("aws-session-state", chainName(1)) == "Starting sign-in…", "its waiting sign-in says it is waiting, not Signed out with a dead button")
            view.signInToAll()
            try check(requested.count == afterCancel && run.owner === starter, "the page cannot start a second run over it")
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn", order[1]: "signingIn"]))
            try check(requested.count == afterCancel && headerButton(chainName(1))?.title == "Cancel" && headerText("aws-session-state", chainName(2)) == "Waiting to sign in…"
                      && view.signInAllText.stringValue.hasPrefix("Signing in to " + chainName(1) + " (1 of 2)"), "the page follows the run while its sign-in is open")
            snapshot("sign-in-to-all-started-elsewhere", size: NSSize(width: 600, height: 520))
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn", order[1]: "signedIn"]))
            try check(requested.count == afterCancel + 1 && startsSignIn(requested.last, 2) && view.signInAllText.stringValue.hasPrefix("Signing in to " + chainName(2) + " (2 of 2)"), "the page moves the run on when it sees the sign-in finish first")
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn", order[1]: "signedIn", order[2]: "signingIn"]))
            // Cancel from the page ends a run someone else started.
            headerButton(chainName(2))?.performClick(nil)
            try check(requested.last?.0 == "aws.signIn.cancel" && !run.isRunning, "Cancel on the page stops a run started elsewhere")
            run.begin(chainFooter(chainSnapshot([order[0]: "signedIn", order[1]: "signedIn"]))); run.owner = starter
            _ = run.advance(chainFooter(chainSnapshot([order[0]: "signedIn", order[1]: "signedIn"])), now: clock)
            let beforeEnd = requested.count
            view.applyStatusSnapshot(chainSnapshot([order[0]: "signedIn", order[1]: "signedIn", order[2]: "signedIn"]))
            try check(!run.isRunning && run.total == 0 && view.signInAllBar.isHidden && requested.count == beforeEnd, "the run ends after the last sign-in")
            // Closing the page ends only a run the page started.
            run.begin(chainFooter(chainSnapshot())); run.owner = starter
            let closing = TDBAWSAccessPanel(); closing.hostConnectionForTesting = true; closing.chain = run
            closing.stop()
            try check(run.isRunning, "closing a page leaves a run started elsewhere alone")
            run.cancel()

            // Editing and deleting are not offered during a browser sign-in:
            // the service would refuse them.
            view.applyStatusSnapshot(["catalog": signedCatalog(sso("signingIn")), "state": "ready", "stale": false])
            for title in ["Edit Sign-In…", "Remove Sign-In…"] {
                let entry = headerMenu().flatMap { item($0, title) }
                try check(entry != nil && entry?.isEnabled == false && entry?.toolTip == TDBAWSAccessPanel.busyEditNote, "not offered during a sign-in, with the reason: " + title)
            }
            let busyDelete = item(try menu("engineering"), "Delete Profile…"), busyEdit = item(try menu("engineering"), "Edit…")
            try check(busyDelete?.isEnabled == false && busyDelete?.toolTip == TDBAWSAccessPanel.busyEditNote && busyEdit?.isEnabled == false && busyEdit?.toolTip == TDBAWSAccessPanel.busyEditNote, "a profile cannot be edited or deleted during a sign-in")
            try check(TDBAWSAccessPanel.busyEditNote == "Available when the sign-in in progress finishes or is canceled.", "the reason is in plain words")
            view.applyStatusSnapshot(["catalog": signedCatalog(healthy), "state": "ready", "stale": false])
            for title in ["Edit Sign-In…", "Remove Sign-In…"] {
                let entry = headerMenu().flatMap { item($0, title) }
                try check(entry?.isEnabled == true && entry?.toolTip == nil, "offered again when no sign-in is in progress: " + title)
            }
            try check(item(try menu("engineering"), "Delete Profile…")?.isEnabled == true && item(try menu("engineering"), "Edit…")?.isEnabled == true, "a profile can be edited and deleted again")
            try check((headerField("aws-session-kind", consoleTitle)?.lineBreakMode ?? .byClipping) == .byTruncatingTail, "a long console identity loses its end, not the middle of its account number")
            view.applyStatusSnapshot(["catalog": signedCatalog(healthy), "state": "ready", "stale": false]); view.status.stringValue = ""
            let borrowed = TDBSessionClient()
            let embedded = TDBAWSAccessPanel(client: borrowed, workstationName: "This Mac", local: true)
            embedded.hostConnectionForTesting = true; embedded.staleNoticeDelay = 0
            let fixtureWindow = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            fixtureWindow.contentView = embedded.view
            defer { embedded.stop(); fixtureWindow.close() }
            var embeddedRequests: [String] = []
            embedded.requestForTesting = { operation, _ in embeddedRequests.append(operation) }
            embedded.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            try check(embedded.tabs.superview == nil && embedded.tabs.isHidden, "embedded AWS has no nested provider tabs")
            try check(!allSubviews(embedded.view).compactMap { ($0 as? NSTextField)?.stringValue }.contains("AWS Profiles"), "outer Accounts owns the heading")
            try check(!allSubviews(embedded.view).compactMap { ($0 as? NSButton)?.title }.contains("Done"), "outer Accounts owns dismissal")
            try check(embedded.subtitle.stringValue == "AWS profiles are available across tabs on This Mac.", "embedded scope is simple and machine-wide")
            try check(embedded.addButton.isHidden, "an execution Mac that publishes no sign-ins offers no Add")
            embedded.disclosureStore = .memory()
            embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "ready", "stale": false])
            try check(headers(embedded).count == 2 && profileRows(embedded).count == 5 && !embedded.addButton.isHidden && embedded.addButton.isEnabled, "embedded AWS lists sign-ins, collapsed, with Add")
            disclosure(embedded)?.performClick(nil)
            // The note about estimated times is pinned under the list. With one
            // sign-in open on three profiles and one collapsed, the list
            // overflows the 960 by 632 pane a little: the note stays whole, and
            // so does every other line of text outside the list.
            do {
                var open = sso("signedIn", end: time + 8 * 3600, source: "learned"); open["id"] = "fixture-open"; open["name"] = "company-sso"
                open["profileIds"] = [engineering.id, production.id, matchingNative.id]
                var shut = sso("signedOut"); shut["id"] = "fixture-shut"; shut["name"] = "partner-sso"; shut["profileIds"] = [migrated.id]; shut["start"] = ["ssoSession": "partner-sso"]
                var shaped = signedCatalog(sso("signedIn", end: time + 8 * 3600)); shaped["signIns"] = [open, shut]
                shaped["phase"] = "SSO session signed in. Its profiles can renew access on this Mac."; shaped["phaseNeedsAttention"] = false
                let before = (embedded.catalog, embedded.status.stringValue)
                embedded.disclosureStore.setExpanded("fixture-open", true)
                embedded.applyStatusSnapshot(["catalog": shaped, "state": "ready", "stale": false])
                try check(headers(embedded).count == 2 && embedded.status.stringValue.isEmpty && embedded.status.isHidden, "a success sentence is not shown because another sign-in is signed out")
                try check(embedded.listNote.stringValue == "Times marked “about” are measured from your last sign-in." && !allSubviews(embedded.list).contains { ($0 as? NSTextField)?.stringValue.contains("“about”") == true }, "the estimate note is pinned, not a row of the list")
                for (name, size) in [("pane-960x632", NSSize(width: 519, height: 508)), ("pane-minimum", NSSize(width: 519, height: 288))] {
                    fixtureWindow.setContentSize(size); embedded.view.layoutSubtreeIfNeeded(); embedded.list.layoutSubtreeIfNeeded(); embedded.updateListEdges()
                    let bounds = embedded.view.bounds, clip = embedded.scroll.convert(embedded.scroll.bounds, to: embedded.view)
                    let note = embedded.listNote.convert(embedded.listNote.bounds, to: embedded.view)
                    try check(abs(bounds.height - size.height) < 1, "the page takes the pane height at " + name + ", needs \(embedded.view.fittingSize)")
                    try check(!embedded.listNote.isHidden && bounds.contains(note) && note.height >= embedded.listNote.intrinsicContentSize.height - 0.5 && !note.intersects(clip), "the estimate note is whole and outside the scrolling list at " + name)
                    try check(embedded.listNote.intrinsicContentSize.width <= note.width + 0.5, "the estimate note is on one line at " + name)
                    for item in [embedded.subtitle, embedded.listNote, embedded.addButton, embedded.sharingButton, embedded.helpButton] as [NSView] where !item.isHidden {
                        let frame = item.convert(item.bounds, to: embedded.view)
                        try check(bounds.contains(frame) && !frame.intersects(clip), "text outside the list is whole at " + name)
                    }
                    try check(embedded.list.frame.height > embedded.scroll.contentView.bounds.height ? !embedded.bottomEdge.isHidden : embedded.bottomEdge.isHidden, "a hairline marks the list edge only when rows continue at " + name)
                    if let snapshotDirectory, let image = embedded.view.bitmapImageRepForCachingDisplay(in: bounds) {
                        fixtureWindow.appearance = NSAppearance(named: .darkAqua)
                        embedded.view.cacheDisplay(in: bounds, to: image)
                        if let output = embedded.view.bitmapImageRepForCachingDisplay(in: bounds), let context = NSGraphicsContext(bitmapImageRep: output) {
                            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
                            NSColor(calibratedWhite: 0.11, alpha: 1).setFill(); bounds.fill()
                            image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                            NSGraphicsContext.restoreGraphicsState()
                            try? output.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snapshotDirectory).appendingPathComponent("aws-" + name + ".png"))
                        }
                    }
                }
                // The same sentence is shown once the service flags it.
                shaped["phaseNeedsAttention"] = true
                embedded.applyStatusSnapshot(["catalog": shaped, "state": "ready", "stale": false])
                try check(embedded.status.stringValue == (shaped["phase"] as? String) && !embedded.status.isHidden, "a sentence the service flags is shown")
                embedded.disclosureStore.setExpanded("fixture-open", false)
                embedded.applyStatusSnapshot(["catalog": before.0, "state": "ready", "stale": false]); embedded.status.stringValue = before.1
                fixtureWindow.setContentSize(NSSize(width: 600, height: 480)); embedded.view.layoutSubtreeIfNeeded(); embedded.list.layoutSubtreeIfNeeded()
            }
            // A system with a wider font (earlier versions of macOS) must not
            // truncate any button: widths come from the titles, not from
            // numbers tuned to one font.
            // Checked about 8 percent wider, and again far wider than any
            // system font, where a column sized for one font would fail.
            for wider in [1.08, 1.3] {
                TDBAWSAccessPanel.textScaleForTesting = CGFloat(wider)
                defer { TDBAWSAccessPanel.textScaleForTesting = 1 }
                func untruncated(_ root: NSView, _ place: String) throws {
                    for case let control as NSButton in allSubviews(root) where !control.isHiddenOrHasHiddenAncestor && !control.title.isEmpty {
                        let needed: CGFloat = control.fittingSize.width
                        let given: CGFloat = control.frame.width
                        try check(needed <= given + 0.5, "with a wider font the button title fits at " + place + ": " + control.title + " needs \(needed), has \(given)")
                    }
                }
                var open = sso("signedIn", end: time + 8 * 3600, source: "learned"); open["id"] = "fixture-wide-open"; open["name"] = "company-sso"
                open["profileIds"] = [engineering.id, production.id, matchingNative.id]
                var shut = sso("signedOut"); shut["id"] = "fixture-wide-shut"; shut["name"] = "partner-sso"; shut["profileIds"] = [migrated.id]; shut["start"] = ["ssoSession": "partner-sso"]
                var wideCatalog = signedCatalog(sso("signedIn", end: time + 8 * 3600)); wideCatalog["signIns"] = [open, shut, console("signedOut")]
                let wideSnapshot: NSDictionary = ["catalog": wideCatalog, "state": "ready", "stale": false]
                let wideStore = AWSSignInDisclosureStore.memory(); wideStore.setExpanded("fixture-wide-open", true)
                // The page in the Accounts pane of a 960 by 632 window.
                let widePane = TDBAWSAccessPanel(client: TDBSessionClient(), workstationName: "This Mac", local: true)
                widePane.hostConnectionForTesting = true; widePane.staleNoticeDelay = 0; widePane.clockForTesting = clock; widePane.disclosureStore = wideStore; widePane.chain = TDBAWSSignInChain()
                let wideWindow = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 519, height: 508), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
                wideWindow.contentView = widePane.view
                defer { widePane.stop(); wideWindow.close() }
                widePane.applyStatusSnapshot(wideSnapshot)
                widePane.view.layoutSubtreeIfNeeded(); widePane.list.layoutSubtreeIfNeeded()
                try check(header("company-sso", widePane).flatMap { descendant($0, "aws-session-primary") as? NSButton }?.title == "Reauthenticate", "the wider-font fixture shows Reauthenticate")
                try untruncated(widePane.view, "the 960 x 632 pane")
                try check(abs(widePane.view.bounds.width - 519) < 1, "a wider font does not widen the pane")
                // The standalone window at 600 and 640.
                let wideStandalone = TDBAWSAccessPanel(); wideStandalone.hostConnectionForTesting = true; wideStandalone.staleNoticeDelay = 0
                wideStandalone.clockForTesting = clock; wideStandalone.disclosureStore = wideStore; wideStandalone.chain = TDBAWSSignInChain()
                defer { wideStandalone.stop() }
                wideStandalone.applyStatusSnapshot(wideSnapshot)
                for width in [600.0, 640.0] {
                    wideStandalone.panel.setContentSize(NSSize(width: width, height: 560))
                    guard let content = wideStandalone.panel.contentView else { throw PeerFailure("AWS interface: missing content view") }
                    content.layoutSubtreeIfNeeded(); wideStandalone.list.layoutSubtreeIfNeeded()
                    try check(abs(content.bounds.width - width) < 1, "a wider font does not widen the window at \(width)")
                    try untruncated(content, "width \(width)")
                }
            }
            // In the Accounts pane of the smallest window the page gets about
            // 519 by 288 points. The pinned row must still be whole there,
            // even with the status line and the configuration notice showing.
            let roomyStatus = embedded.status.stringValue, roomyCatalog = embedded.catalog
            embedded.catalog["configWritable"] = false; embedded.catalog["configIssue"] = "The AWS configuration file is a symbolic link."; embedded.render()
            embedded.status.stringValue = "Sign-in was canceled."
            fixtureWindow.setContentSize(NSSize(width: 519, height: 288)); embedded.view.layoutSubtreeIfNeeded(); embedded.list.layoutSubtreeIfNeeded()
            let smallest = embedded.view.bounds
            try check(abs(smallest.height - 288) < 1 && abs(smallest.width - 519) < 1, "the embedded page takes the pane size of the smallest window, got \(smallest.size), needs \(embedded.view.fittingSize)")
            for button in [embedded.addButton, embedded.sharingButton, embedded.helpButton] where !button.isHidden {
                let frame = button.superview!.convert(button.frame, to: embedded.view)
                try check(smallest.contains(frame) && frame.height >= 16 && frame.width >= button.fittingSize.width - 1, "the pinned row is whole in the pane of the smallest window: " + button.title)
            }
            try check(!embedded.addButton.isHidden && !embedded.sharingButton.isHidden && !embedded.helpButton.isHidden && !embedded.configNotice.isHidden, "the smallest pane is checked with the whole pinned row and the notice")
            try check(embedded.scroll.contentView.bounds.height >= 68, "the list keeps room for rows above the pinned row in the smallest window")
            embedded.catalog = roomyCatalog; embedded.status.stringValue = roomyStatus; embedded.render()
            for width in [480.0, 600.0, 1000.0] {
                fixtureWindow.setContentSize(NSSize(width: width, height: 480))
                embedded.view.layoutSubtreeIfNeeded(); embedded.list.layoutSubtreeIfNeeded()
                let clip = embedded.scroll.contentView.convert(embedded.scroll.contentView.bounds, to: embedded.view)
                let insetFrame = embedded.subtitle.superview!.frame
                try check(abs(insetFrame.minX - 16) < 1 && abs(insetFrame.maxX - (width - 16)) < 1 && abs(insetFrame.minY - 12) < 1 && abs(insetFrame.maxY - (embedded.view.bounds.height - 12)) < 1, "embedded AWS aligns to Accounts insets at width \(width)")
                func rect(_ child: NSView) -> NSRect { child.superview!.convert(child.alignmentRect(forFrame: child.frame), to: embedded.view) }
                var columnX: CGFloat?
                try check(profileRows(embedded).count == 8 && headers(embedded).count == 2, "embedded fixture rows at width \(width)")
                for row in headers(embedded) {
                    let session = true
                    guard let name = descendant(row, "aws-session-name") as? NSTextField,
                          let kind = descendant(row, "aws-session-kind") as? NSTextField,
                          let state = descendant(row, "aws-session-state") as? NSTextField,
                          let more = descendant(row, "aws-session-actions") else { return false }
                    let n = rect(name), d = rect(state), m = rect(more)
                    try check(n.width >= 140 && n.maxX <= m.minX - 8 && m.maxX <= clip.maxX + 1 && n.minX >= clip.minX - 1 && !n.intersects(d), "embedded columns fit at width \(width)")
                    try check(name.maximumNumberOfLines == 1 && kind.maximumNumberOfLines == 1 && state.maximumNumberOfLines == 1 && !rect(kind).intersects(n) && !rect(kind).intersects(d), "embedded text stays on one line at width \(width)")
                    if let primary = descendant(row, session ? "aws-session-primary" : "aws-profile-primary") as? NSButton {
                        let a = rect(primary)
                        try check(n.maxX <= a.minX - 8 && d.maxX <= a.minX - 8 && a.maxX <= m.minX - 4, "embedded action column at width \(width)")
                        try check(primary.intrinsicContentSize.width <= a.width + 1, "embedded button titles fit at width \(width)")
                        try check(columnX.map { abs($0 - a.maxX) < 1 } ?? true, "embedded actions align at width \(width)")
                        columnX = a.maxX
                    }
                    if let toggle = descendant(row, "aws-session-disclosure") {
                        try check(!rect(toggle).intersects(d) && rect(toggle).maxX <= m.minX && rect(toggle).minX >= clip.minX - 1, "embedded disclosure geometry at width \(width)")
                    }
                }
                for row in profileRows(embedded) { try checkProfileRow(row, in: embedded.view, clip: clip, width: width, column: &columnX) }
                if embedded.listNote.stringValue.contains("“about”") {
                    try check(embedded.listNote.intrinsicContentSize.width <= clip.width - 12 && embedded.listNote.frame.height <= 17, "the embedded estimate note fits on one line at width \(width)")
                }
                let addRect = embedded.addButton.convert(embedded.addButton.bounds, to: embedded.view), sharingRect = embedded.sharingButton.convert(embedded.sharingButton.bounds, to: embedded.view)
                try check(embedded.view.bounds.contains(addRect) && !addRect.intersects(sharingRect) && !addRect.intersects(clip), "embedded Add sits in the footer at width \(width)")
            }
            try check(abs((header(ssoTitle, embedded)?.frame.height ?? 0) - 102) < 1 && abs((header(consoleTitle, embedded)?.frame.height ?? 0) - 74) < 1, "sign-in headers use fixed compact heights")
            try check(embedded.subtitle.stringValue == "AWS profiles are available across tabs on This Mac. Access is checked automatically.", "embedded scope says access is checked automatically")
            embedded.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            var healthyEmbedded = base
            healthyEmbedded["sourceChecks"] = [production.id: ["state": "ready", "expiresAt": expiration]]
            embedded.applyStatusSnapshot(["catalog": healthyEmbedded, "state": "ready", "stale": false])
            try check((try statusText("production", in: embedded)) == "Ready" && primary("production", in: embedded) == nil, "healthy embedded source keeps Ready without a button")
            embedded.view.layoutSubtreeIfNeeded(); embedded.list.layoutSubtreeIfNeeded()
            try check(abs((try row("production", in: embedded)).frame.height - 34) < 1, "a healthy embedded row is one line")
            try check((try identityText("migrated", in: embedded)).hasSuffix("From Fixture Mac"), "healthy embedded receiver keeps concise provenance")
            let embeddedCaptions = allSubviews(embedded.list).compactMap { ($0 as? NSTextField)?.stringValue } + [embedded.listNote.stringValue]
            try check(embeddedCaptions.filter { $0 == "Managed access renews automatically when connected." }.count == 1 && !embeddedCaptions.contains { $0.contains("Details") }, "embedded list has one short renewal caption")
            var deniedEmbedded = healthyEmbedded
            deniedEmbedded["sourceChecks"] = [production.id: ["state": "accessDenied", "expiresAt": expiration]]
            embedded.applyStatusSnapshot(["catalog": deniedEmbedded, "state": "ready", "stale": false])
            try check((try statusText("production", in: embedded)).hasPrefix("Access denied") && (try statusField("production", in: embedded)).toolTip?.contains("permissions") == true, "permission failures keep their full guidance")
            embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "ready", "stale": false])
            try check(headerButton(ssoTitle, embedded)?.title == "Sign In" && embeddedRequests.isEmpty, "rendering never submits provider work")
            headerButton(ssoTitle, embedded)?.performClick(nil)
            try check(embeddedRequests == ["aws.signIn.start"], "only an explicit click submits provider work")
            try check(embedded.pageHeader.isHidden && embedded.backButton.isHidden && !embedded.sharingButton.isHidden, "profiles page has no Back button")
            embedded.openSharing()
            try check(!embedded.pageHeader.isHidden && !embedded.backButton.isHidden && embedded.sharingButton.isHidden && embedded.pageTitle.stringValue == "AWS Sharing" && embedded.addButton.isHidden, "Sharing is a secondary page")
            embedded.view.layoutSubtreeIfNeeded()
            let backFrame = embedded.backButton.convert(embedded.backButton.bounds, to: embedded.view), scrollFrame = embedded.scroll.convert(embedded.scroll.bounds, to: embedded.view)
            try check(backFrame.minY >= scrollFrame.maxY - 1 || backFrame.maxY <= scrollFrame.minY + 1, "Back sits outside the list")
            try check(embedded.view.isFlipped ? backFrame.maxY <= scrollFrame.minY + 1 : backFrame.minY >= scrollFrame.maxY - 1, "Back sits above the list, not at the bottom")
            embedded.backToProfiles()
            try check(embedded.tabs.selectedSegment == 0 && embedded.backButton.isHidden && !embedded.addButton.isHidden, "Back returns to AWS profiles")
            embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "stale", "stale": true])
            let staleCount = embeddedRequests.count
            var staleManaged = 0, staleReplies: [[String: Any]] = []
            embedded.manageForTesting = { _, _ in staleManaged += 1 }
            embedded.request("aws.signIn.start", ["profileId": production.id])
            headerButton(ssoTitle, embedded)?.performClick(nil); embedded.addButton.performClick(nil); embedded.manage(.addSignIn)
            try check(embeddedRequests.count == staleCount && embedded.status.stringValue.contains("last-known"), "stale snapshots remain visible and cannot mutate")
            try check(headerButton(ssoTitle, embedded)?.isEnabled == false && !embedded.addButton.isEnabled && staleManaged == 0, "a stale snapshot disables sign-in and Add")
            embedded.manageForTesting = nil
            // The editor saves a sign-in and starts it at once, and the status
            // is stale for a moment after the save. Neither request is refused:
            // both wait and are sent, in order, when the status is fresh.
            var queuedPayloads: [(String, [String: Any])] = []
            embedded.requestForTesting = { operation, payload in embeddedRequests.append(operation); queuedPayloads.append((operation, payload)) }
            embedded.send("aws.signIn.save", ["name": "fixture-new", "startURL": "https://new.awsapps.com/start", "region": "us-east-1"]) { reply in
                staleReplies.append(reply)
                embedded.send("aws.signIn.start", ["ssoSession": "fixture-new"]) { staleReplies.append($0) }
            }
            embedded.send("aws.profile.add", ["signInId": sessionID]) { staleReplies.append($0) }
            try check(queuedPayloads.isEmpty && staleReplies.isEmpty && embedded.queued.count == 2 && !embedded.settled, "requests made while the status refreshes wait instead of failing")
            embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "stale", "stale": true])
            try check(queuedPayloads.isEmpty && staleReplies.isEmpty, "a status that is still stale sends nothing")
            embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "ready", "stale": false])
            try check(queuedPayloads.map(\.0) == ["aws.signIn.save", "aws.profile.add", "aws.signIn.start"] && queuedPayloads[2].1["ssoSession"] as? String == "fixture-new"
                      && staleReplies.count == 3 && staleReplies.allSatisfy { $0["error"] == nil } && embedded.queued.isEmpty, "waiting requests are sent in order once the status is fresh")
            // A save followed at once by a start, with the status going stale
            // between them, as the service does after a write.
            queuedPayloads.removeAll(); staleReplies.removeAll()
            embedded.send("aws.signIn.save", ["name": "fixture-next", "startURL": "https://next.awsapps.com/start", "region": "us-east-1"]) { reply in
                staleReplies.append(reply)
                embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "stale", "stale": true])
                embedded.send("aws.signIn.start", ["ssoSession": "fixture-next"]) { staleReplies.append($0) }
            }
            try check(queuedPayloads.map(\.0) == ["aws.signIn.save"] && staleReplies.count == 1 && embedded.queued.count == 1, "a start right after a save waits for the status the save made stale")
            embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "ready", "stale": false])
            try check(queuedPayloads.map(\.0) == ["aws.signIn.save", "aws.signIn.start"] && staleReplies.count == 2 && staleReplies[1]["error"] == nil, "save then start are both delivered, in order")
            // The wait is bounded, and says plainly what happened.
            queuedPayloads.removeAll(); staleReplies.removeAll()
            embedded.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "stale", "stale": true])
            embedded.send("aws.profile.delete", ["profileId": engineering.id, "name": "engineering"]) { staleReplies.append($0) }
            embedded.drainQueue(at: Date().addingTimeInterval(9))
            try check(staleReplies.isEmpty && embedded.queued.count == 1, "a waiting request is kept for about ten seconds")
            embedded.drainQueue(at: Date().addingTimeInterval(11))
            try check(queuedPayloads.isEmpty && embedded.queued.isEmpty && staleReplies.count == 1 && (staleReplies[0]["error"] as? String)?.contains("did not update in time") == true, "a status that never refreshes fails the request with a plain message")
            // A sign-in cancel never waits.
            embedded.send("aws.signIn.cancel", ["signInAttempt": "fixture"]) { staleReplies.append($0) }
            try check(queuedPayloads.map(\.0) == ["aws.signIn.cancel"] && staleReplies.count == 2 && staleReplies[1]["error"] == nil, "cancel goes through while the status is stale")
            // Losing the connection is a real refusal, and immediate.
            embedded.send("aws.profile.delete", ["profileId": engineering.id, "name": "engineering"]) { staleReplies.append($0) }
            embedded.hostConnectionForTesting = false
            embedded.send("aws.signIn.save", ["name": "fixture"]) { staleReplies.append($0) }
            try check(staleReplies.count == 3 && (staleReplies[2]["error"] as? String)?.contains("Reconnect") == true && embedded.queued.count == 1, "a disconnected Mac refuses at once")
            embedded.drainQueue()
            try check(embedded.queued.isEmpty && staleReplies.count == 4 && staleReplies[3]["error"] != nil && queuedPayloads.map(\.0) == ["aws.signIn.cancel"], "requests waiting when the connection drops fail at once")
            embedded.hostConnectionForTesting = true
            embedded.requestForTesting = { operation, _ in embeddedRequests.append(operation) }
            let staleCountAfterQueue = embeddedRequests.count
            embedded.applyStatusSnapshot(["catalog": base, "state": "stale", "stale": true])
            try check(embedded.status.stringValue.hasPrefix("Updating AWS status on This Mac") && !embedded.status.stringValue.contains("Reconnect"), "connected metadata invalidation shows updating rather than false reconnect advice")
            embedded.applyStatusSnapshot(["catalog": [:], "state": "stale", "stale": true])
            let pendingProfileText = allSubviews(embedded.list).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
            try check(pendingProfileText.contains("Updating AWS profiles") && !pendingProfileText.contains("Reconnect"), "empty connected cache also avoids false reconnect instructions")
            var failedSnapshot = base; failedSnapshot["phase"] = "AWS sign-in failed. Try again."
            embedded.applyStatusSnapshot(["catalog": failedSnapshot, "state": "ready", "stale": false])
            embedded.applyStatusSnapshot(["catalog": failedSnapshot, "state": "stale", "stale": true])
            embedded.applyStatusSnapshot(["catalog": failedSnapshot, "state": "ready", "stale": false])
            try check(embedded.status.stringValue == failedSnapshot["phase"] as? String, "fresh metadata restores the same failure phase after temporary updating feedback")
            embedded.actionError = "Could not save this change."
            embedded.applyStatusSnapshot(["catalog": failedSnapshot, "state": "stale", "stale": true])
            embedded.applyStatusSnapshot(["catalog": failedSnapshot, "state": "ready", "stale": false])
            try check(embedded.status.stringValue == embedded.actionError, "fresh metadata restores an action error before historical service phase")
            embedded.actionError = nil
            embedded.applyStatusSnapshot(["catalog": base, "state": "stale", "stale": true])
            embedded.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            try check(embedded.status.stringValue.isEmpty, "fresh idle metadata clears temporary updating feedback")
            // A refresh that is over quickly says nothing at all.
            embedded.staleNoticeDelay = 60
            embedded.applyStatusSnapshot(["catalog": base, "state": "stale", "stale": true])
            try check(embedded.status.stringValue.isEmpty && embedded.status.isHidden && embedded.snapshotStale, "a brief refresh shows no Updating message")
            embedded.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            try check(embedded.status.stringValue.isEmpty, "a brief refresh leaves no message behind")
            embedded.applyStatusSnapshot(["catalog": base, "state": "stale", "stale": true])
            embedded.staleSince = Date().addingTimeInterval(-120)
            embedded.applyStatusSnapshot(["catalog": base, "state": "stale", "stale": true])
            try check(embedded.status.stringValue.hasPrefix("Updating AWS status on This Mac") && !embedded.status.isHidden, "a refresh that lasts is reported")
            embedded.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            try check(embedded.status.stringValue.isEmpty && embedded.status.isHidden, "the message clears when the status is fresh")
            embedded.staleNoticeDelay = 0
            var statusOperations: [String] = [], pendingStatus: ((NSDictionary) -> Void)?
            embedded.statusRequestForTesting = { operation, completed in statusOperations.append(operation); pendingStatus = completed }
            embedded.start(); embedded.refresh()
            try check(statusOperations == ["aws.status"] && embeddedRequests.count == staleCountAfterQueue, "opening and repeated rendering only read one cached status request")
            embedded.stop()
            let beforeLate = embedded.catalog["signInProfile"] as? String
            pendingStatus?(["catalog": ["signInProfile": "late"], "state": "ready"])
            try check(embedded.catalog["signInProfile"] as? String == beforeLate && embedded.timer == nil && !borrowed.ended, "stop fences late status replies without ending the borrowed session")

            let remoteClient = TDBSessionClient(); remoteClient.workstationID = "fixture-remote"; remoteClient.workstationName = "Office Mac"
            let remote = TDBAWSAccessPanel(client: remoteClient, workstationName: "Office Mac", local: false)
            remote.hostConnectionForTesting = true
            defer { remote.stop() }
            var remoteMutations = 0, localSignIns = 0
            remote.requestForTesting = { _, _ in remoteMutations += 1 }
            var localSignInTargets: [String] = []
            remote.localSignInHandler = { descriptor in
                localSignInTargets.append(descriptor["id"] as? String ?? "")
                if descriptor["id"] as? String == production.id { localSignIns += 1 }
            }
            remote.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            try check(remote.subtitle.stringValue.contains("Office Mac") && remote.sharingButton.isHidden, "remote scope has no local sharing page")
            try check(everyMenuTitle(remote) == ["Sign In on This Mac…"] && remote.addButton.isHidden, "a view-only remote Mac offers no remote actions and no Add")
            try check(primary("production", in: remote)?.title == "Sign In Here…", "remote fallback row offers sign-in on This Mac")
            try check(primary("engineering", in: remote) == nil && (try statusText("engineering", in: remote)) == "Not checked · update TerminalDB on Office Mac"
                      && (try statusField("engineering", in: remote)).toolTip?.contains("does not check access automatically") == true, "a view-only older Mac explains that it needs updating")
            var remoteManaged = 0, remoteReplies: [[String: Any]] = []
            remote.manageForTesting = { _, _ in remoteManaged += 1 }
            remote.request("aws.signIn.start", ["profileId": production.id]); remote.request("aws.check", ["profileId": production.id])
            remote.install(AWSProfilePresentation.rows(catalog: base).first { $0.id == incoming.id }!); remote.syncNow()
            remote.manage(.addSignIn); remote.manage(.deleteProfile(production.id)); remote.addButton.performClick(nil)
            remote.send("aws.signIn.save", ["name": "fixture"]) { remoteReplies.append($0) }
            try check(remoteMutations == 0 && remoteManaged == 0 && remoteReplies.first?["error"] != nil, "all remote mutation entry points reject without local fallback")
            primary("production", in: remote)?.performClick(nil)
            try check(localSignIns == 1 && remoteMutations == 0, "explicit viewing-Mac sign-in callback does not mutate the remote Mac")
            remote.disclosureStore = .memory()
            remote.applyStatusSnapshot(["catalog": signedCatalog(sso("signedOut")), "state": "ready", "stale": false])
            try check(headerButton(ssoTitle, remote)?.title == "Sign In Here…" && !hasRow("production", in: remote), "remote sign-in header owns sign-in on This Mac")
            headerButton(ssoTitle, remote)?.performClick(nil)
            try check(localSignIns == 2 && remoteMutations == 0, "remote header sign-in targets the profile that needs it")
            try check(headerMenu(ssoTitle, remote)?.items.isEmpty != false && headerMenu(consoleTitle, remote)?.items.isEmpty != false && remote.addButton.isHidden, "a remote Mac's sign-ins are managed on that Mac")
            try check(header(ssoTitle, remote).flatMap { descendant($0, "aws-session-actions") }?.isHidden == true, "an empty actions menu is hidden")
            disclosure(remote)?.performClick(nil)
            try check(hasRow("production", in: remote) && primary("production", in: remote) == nil && everyMenuTitle(remote) == ["Sign In on This Mac…"], "a remote Mac's profiles can be viewed, with no sign-in, sharing or management on their rows")
            var remoteEnded = signedCatalog(sso("signedOut")); remoteEnded["sourceChecks"] = [production.id: ["state": "ready", "expiresAt": expiration]]
            remote.applyStatusSnapshot(["catalog": remoteEnded, "state": "ready", "stale": false])
            headerButton(ssoTitle, remote)?.performClick(nil)
            try check(localSignInTargets.count == 3 && localSignInTargets.last == engineering.id && remoteMutations == 0, "a signed-out remote sign-in can be renewed here even when no profile check asked for it")
            remote.applyStatusSnapshot(["catalog": signedCatalog(healthy), "state": "ready", "stale": false])
            remote.requestLocalSignIn(engineering.id)
            try check(localSignInTargets.count == 3, "a signed-in remote sign-in never starts a sign-in here")
            remote.applyStatusSnapshot(["catalog": signedCatalog(healthy), "state": "ready", "stale": false])
            try check(header(ssoTitle, remote) != nil && headerButton(ssoTitle, remote) == nil && headerText("aws-session-state", ssoTitle, remote).hasPrefix("Signed in · 3 h 12 min left") && headerField("aws-session-state", ssoTitle, remote)?.toolTip?.contains("Session Length") != true, "a signed-in remote sign-in shows its time left without a button")
            var healthyRemote = base; healthyRemote["sourceChecks"] = [production.id: ["state": "ready"]]
            remote.applyStatusSnapshot(["catalog": healthyRemote, "state": "ready", "stale": false])
            try check(primary("production", in: remote) == nil, "healthy remote access does not invite login because cached SSO metadata is expired")
            remoteClient.workstationID = "another-Mac"
            let originalIDs = AWSProfilePresentation.rows(catalog: remote.catalog).map(\.id)
            remote.applyStatusSnapshot(["catalog": [:], "state": "ready"])
            try check(AWSProfilePresentation.rows(catalog: remote.catalog).map(\.id) == originalIDs && remote.status.stringValue.contains("workstation changed"), "changed client identity rejects a snapshot instead of switching scope")
            let recoveryClient = TDBSessionClient(); recoveryClient.workstationID = "source-recovery-Mac"
            let recoveryPanel = TDBAWSAccessPanel(client: recoveryClient, workstationName: "Source Mac", local: false)
            recoveryPanel.hostConnectionForTesting = true; recoveryPanel.remoteControlForTesting = true
            let recoveryWindow = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
            recoveryWindow.contentView = recoveryPanel.view
            var recoveryCatalog = base
            var recoveredAccounts = base["accounts"] as! [[String: Any]]
            for index in recoveredAccounts.indices where recoveredAccounts[index]["profileId"] as? String == production.id {
                recoveredAccounts[index]["incomingAvailable"] = true; recoveredAccounts[index]["incomingSourceNames"] = ["Viewing Mac"]; recoveredAccounts[index]["incomingExpires"] = expiration - 900
            }
            recoveryCatalog["accounts"] = recoveredAccounts
            recoveryCatalog["sourceChecks"] = [production.id: ["state": "signInRequired"]]
            var recoveryRequests: [(String, [String: Any])] = [], recoveryConfirmations = 0
            recoveryPanel.requestForTesting = { recoveryRequests.append(($0, $1)) }
            recoveryPanel.confirmInstallForTesting = { _, _ in recoveryConfirmations += 1 }
            recoveryPanel.applyStatusSnapshot(["catalog": recoveryCatalog, "state": "ready", "stale": false,
                "capabilities": ["canManage": true, "allowedOperations": ["aws.use", "aws.refresh"]]])
            recoveryPanel.view.layoutSubtreeIfNeeded(); recoveryPanel.list.layoutSubtreeIfNeeded()
            guard let recoveryRow = recoveryPanel.list.arrangedSubviews.first(where: { (descendant($0, "aws-profile-name") as? NSTextField)?.stringValue == "production" }),
                  let useRecovery = descendant(recoveryRow, "aws-profile-primary") as? NSButton else { return false }
            try check(useRecovery.title == "Use Shared Access…", "native source recovery offers shared-provider handoff rather than another sign-in or false Ready")
            useRecovery.performClick(nil)
            try check(recoveryConfirmations == 1 && recoveryRequests.isEmpty, "source handoff always requires explicit migration confirmation")
            recoveryPanel.confirmInstallation(production.id, targetName: "production", stopSource: true)
            try check(recoveryRequests.count == 1 && recoveryRequests[0].0 == "aws.use" && recoveryRequests[0].1["stopSource"] as? Bool == true && recoveryRequests[0].1["replaceSource"] as? Bool == true, "only confirmed source recovery sends the scoped stopSource request")
            try check((try statusText("production", in: recoveryPanel)).contains("Use shared access"), "source recovery explains the handoff inline")
            let beforeRecoveryChanged = recoveryRequests.count
            recoveryPanel.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false, "capabilities": ["canManage": true, "allowedOperations": ["aws.use"]]])
            recoveryPanel.confirmInstallation(production.id, targetName: "production", stopSource: true)
            try check(recoveryRequests.count == beforeRecoveryChanged, "a stale confirmation cannot stop a source after incoming access disappears")
            recoveryPanel.stop(); recoveryWindow.close()

            let disconnectedLocal = TDBAWSAccessPanel(client: TDBSessionClient(), workstationName: "This Mac", local: true)
            disconnectedLocal.hostConnectionForTesting = true; disconnectedLocal.active = true
            var disconnectedMutations = 0
            disconnectedLocal.requestForTesting = { _, _ in disconnectedMutations += 1 }
            disconnectedLocal.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            disconnectedLocal.hostConnectionForTesting = false
            disconnectedLocal.refresh(); disconnectedLocal.request("aws.source.enable", ["profileId": engineering.id])
            let disconnectedAction = primary("production", in: disconnectedLocal)
            try check(disconnectedLocal.snapshotStale && disconnectedLocal.snapshotState == "disconnected" && disconnectedMutations == 0 && disconnectedAction?.title == "Sign In" && disconnectedAction?.isEnabled == false, "disconnect independently marks cached local status stale and disables actions")
            disconnectedLocal.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            disconnectedLocal.request("aws.source.enable", ["profileId": engineering.id])
            try check(disconnectedMutations == 0 && !disconnectedLocal.canMutate, "a late ready snapshot cannot restore mutation permission while local transport is disconnected")
            disconnectedLocal.stop()

            let controllerClient = TDBSessionClient(); controllerClient.workstationID = "controlled-Mac"
            let controlled = TDBAWSAccessPanel(client: controllerClient, workstationName: "Controlled Mac", local: false)
            controlled.remoteControlForTesting = true; controlled.hostConnectionForTesting = true
            var controlledOperations: [String] = []
            controlled.requestForTesting = { operation, _ in controlledOperations.append(operation) }
            let capabilities: [String: Any] = ["canManage": true, "requiresControl": false,
                "allowedOperations": ["aws.check", "aws.refresh", "aws.use", "aws.source.enable", "aws.remove", "aws.signIn.start", "aws.sync.now",
                                      "aws.signIn.save", "aws.signIn.delete", "aws.profile.add", "aws.profile.update", "aws.profile.delete", "aws.console.add", "aws.sso.directory", "aws.session.configure"]]
            controlled.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false, "capabilities": capabilities])
            try check(primary("engineering", in: controlled)?.title == "Check Access" && (try statusText("engineering", in: controlled)) == "Not checked", "a controlled older Mac keeps the check its allowlist permits")
            controlled.request("aws.check", ["profileId": engineering.id, "manual": true]); controlled.request("aws.refresh", ["profileId": production.id, "manual": true])
            controlled.request("aws.source.enable", ["profileId": engineering.id])
            controlled.install(AWSProfilePresentation.rows(catalog: base).first { $0.id == incoming.id }!)
            controlled.request("aws.remove", ["profileId": migrated.id])
            controlled.request("aws.signIn.start", ["profileId": production.id]); controlled.syncNow()
            try check(controlledOperations == ["aws.check", "aws.refresh", "aws.source.enable", "aws.use", "aws.remove"], "remote controller honors narrow operation allowlist and never sends browser sign-in or local sync")
            var controlledManaged = 0, controlledReplies: [[String: Any]] = []
            controlled.manageForTesting = { _, _ in controlledManaged += 1 }
            controlled.disclosureStore = .memory()
            controlled.applyStatusSnapshot(["catalog": signedCatalog(healthy), "state": "ready", "stale": false, "capabilities": capabilities])
            disclosure(controlled)?.performClick(nil)
            for operation in ["aws.signIn.save", "aws.signIn.delete", "aws.profile.add", "aws.profile.update", "aws.profile.delete", "aws.console.add", "aws.sso.directory"] {
                controlled.send(operation, [:]) { controlledReplies.append($0) }
            }
            controlled.request("aws.session.configure", ["ssoSessionId": sessionID]); controlled.manage(.addSignIn); controlled.manage(.editProfile(engineering.id))
            try check(controlledOperations.count == 5 && controlledManaged == 0 && controlledReplies.count == 7 && controlledReplies.allSatisfy { $0["error"] != nil }, "management stays on the Mac itself even when a remote Mac advertises it")
            try check(controlled.addButton.isHidden && headerButton(ssoTitle, controlled) == nil && headerMenu(ssoTitle, controlled)?.items.isEmpty != false, "a controlled remote Mac shows no Add, Reauthenticate, session length or sign-in management")
            try check(try titles(menu("engineering", in: controlled)) == ["Share with Approved Macs"] && (try titles(menu("production", in: controlled))) == ["Stop Sharing…"], "a controlled remote Mac keeps only its allowed sharing actions")
            controlled.remoteControlForTesting = false
            controlled.request("aws.check", ["profileId": engineering.id, "manual": true])
            try check(controlledOperations.count == 5, "loss of live controller ownership rejects a stale advertised capability")
            controlled.applyStatusSnapshot(["state": "unavailable", "stale": true, "message": "Update TerminalDB on Controlled Mac to show AWS accounts here."])
            try check(controlled.status.stringValue.contains("Update TerminalDB") && allSubviews(controlled.list).compactMap { ($0 as? NSTextField)?.stringValue }.contains { $0.contains("Update TerminalDB") }, "rolling-upgrade status offers update guidance rather than empty profiles or sign-in")
            controlled.stop()

            let authClient = TDBSessionClient(); authClient.workstationID = "auth-execution-Mac"
            let auth = TDBAWSAccessPanel(client: authClient, workstationName: "Execution Mac", local: false)
            auth.active = true; auth.hostConnectionForTesting = true
            var localAuthOperations: [(String, NSDictionary)] = [], localAuthCallbacks: [(String, (NSDictionary) -> Void)] = []
            auth.localAuthRequestForTesting = { operation, payload, completed in
                localAuthOperations.append((operation, payload))
                if operation == "aws.signIn.start" { completed(["accepted": true, "signInAttempt": "00000000-0000-4000-8000-000000000001"]) }
                else if operation == "aws.signIn.cancel" { completed(["accepted": true]) }
                else { localAuthCallbacks.append((operation, completed)) }
            }
            auth.applyStatusSnapshot(["catalog": base, "state": "ready", "stale": false])
            let executionCatalog = AWSProfilePresentation.rows(catalog: auth.catalog).map(\.id)
            auth.beginLocalSignIn(try object(production) as NSDictionary)
            try check(localAuthOperations.map(\.0) == ["aws.signIn.start", "aws.status"] && localAuthOperations[0].1["profileId"] as? String == production.id && (localAuthOperations[0].1["descriptor"] as? NSDictionary)?["id"] as? String == production.id, "viewer-local coordinator sends selected descriptor only to its distinct local transport")
            try check(authClient.workstationID == "auth-execution-Mac" && AWSProfilePresentation.rows(catalog: auth.catalog).map(\.id) == executionCatalog, "local browser flow never replaces the execution client or catalog")
            auth.applyLocalAuthStatus(["catalog": ["signInProfile": "", "phase": "SSO session signed in."], "state": "ready", "updatedAt": auth.localAuthSubmittedAt - 1])
            try check(auth.localAuthMonitoring && auth.localAuthCancelable, "a pre-start cached completion is not a fresh sign-in result")
            auth.applyLocalAuthStatus(["catalog": ["signInProfile": production.id, "signInAttempt": "00000000-0000-4000-8000-000000000001"], "state": "ready"])
            auth.cancelLocalSignIn()
            try check(localAuthOperations.last?.0 == "aws.signIn.cancel" && localAuthOperations.last?.1["profileId"] as? String == production.id && localAuthOperations.last?.1["signInAttempt"] as? String == "00000000-0000-4000-8000-000000000001" && !auth.localAuthCancelable, "Cancel targets the tracked local sign-in only")
            try check(localAuthOperations.allSatisfy { ["aws.signIn.start", "aws.signIn.cancel", "aws.status"].contains($0.0) }, "local auth never enables sharing, imports profiles or configures peers automatically")
            auth.beginLocalSignIn(try object(production) as NSDictionary)
            auth.applyLocalAuthStatus(["catalog": ["signInProfile": production.id, "signInAttempt": "00000000-0000-4000-8000-000000000001"], "state": "ready"])
            auth.applyLocalAuthStatus(["catalog": ["signInProfile": "", "phase": "AWS sign-in did not finish."], "state": "ready", "updatedAt": Date().timeIntervalSince1970])
            try check(auth.localAuthBanner.stringValue.contains("needs attention") && !auth.localAuthMonitoring, "failed browser completion is not presented as signed in")
            auth.beginLocalSignIn(try object(production) as NSDictionary)
            auth.applyLocalAuthStatus(["catalog": ["signInProfile": production.id, "signInAttempt": "00000000-0000-4000-8000-000000000002"], "state": "ready"])
            let beforeWrongAttemptCancel = localAuthOperations.count
            auth.cancelLocalSignIn()
            try check(!auth.localAuthCancelable && localAuthOperations.count == beforeWrongAttemptCancel && auth.localAuthBanner.stringValue.contains("Another sign-in"), "same-profile replacement attempt cannot be cancelled by an old view")
            auth.beginLocalSignIn(try object(production) as NSDictionary)
            let lateAuthReply = localAuthCallbacks.last!.1
            auth.stop(); Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil; let stoppedBanner = auth.localAuthBanner.stringValue
            lateAuthReply(["catalog": ["signInProfile": production.id, "signInAttempt": "00000000-0000-4000-8000-000000000001"], "state": "ready"])
            try check(auth.localAuthBanner.stringValue == stoppedBanner && auth.localAuthClient == nil && authClient.workstationID == "auth-execution-Mac", "closing Accounts fences late local auth replies and preserves the remote target")

            let uncertainClient = TDBSessionClient(); uncertainClient.workstationID = "uncertain-execution-Mac"
            let uncertainAuth = TDBAWSAccessPanel(client: uncertainClient, workstationName: "Execution Mac", local: false)
            uncertainAuth.active = true; uncertainAuth.hostConnectionForTesting = true
            var uncertainOperations: [String] = []
            uncertainAuth.localAuthRequestForTesting = { operation, _, completed in
                uncertainOperations.append(operation)
                if operation == "aws.signIn.start" { completed(["uncertain": true, "error": "The request timed out."]) }
            }
            uncertainAuth.statusRequestForTesting = { _, completed in completed(["catalog": base, "state": "ready", "stale": false]) }
            uncertainAuth.beginLocalSignIn(try object(production) as NSDictionary)
            try check(uncertainAuth.localAuthMonitoring && uncertainAuth.localAuthUncertain && !uncertainAuth.localAuthCancelable && Self.localSignInToResume == production.id && uncertainAuth.localAuthBanner.stringValue.contains("will not repeat"), "uncertain start retains observation metadata without claiming failure or allowing cancel")
            uncertainAuth.beginLocalSignIn(try object(production) as NSDictionary)
            uncertainAuth.stop(); uncertainAuth.start()
            try check(uncertainOperations.filter { $0 == "aws.signIn.start" }.count == 1, "uncertain start is not replayed by repeated actions or reopening")
            uncertainAuth.applyLocalAuthStatus(["catalog": ["signInProfile": production.id, "signInAttempt": "00000000-0000-4000-8000-000000000099"], "state": "ready", "updatedAt": Date().timeIntervalSince1970])
            uncertainAuth.cancelLocalSignIn()
            try check(uncertainAuth.localAuthAttempt == nil && !uncertainAuth.localAuthObserved && !uncertainAuth.localAuthCancelable && !uncertainOperations.contains("aws.signIn.cancel"), "uncertain request never adopts or cancels another same-profile attempt")
            uncertainAuth.applyLocalAuthStatus(["catalog": ["signInProfile": "", "phase": "SSO session signed in."], "state": "ready", "updatedAt": Date().timeIntervalSince1970])
            try check(uncertainAuth.localAuthMonitoring && uncertainAuth.localAuthUncertain && uncertainAuth.localAuthBanner.stringValue.contains("still unconfirmed") && !uncertainAuth.localAuthBanner.stringValue.contains("finished"), "fresh idle cache cannot resolve an unacknowledged request that may remain queued")
            uncertainAuth.stop(); Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil; Self.localSignInUncertainToResume = false

            let closingClient = TDBSessionClient(); closingClient.workstationID = "closing-execution-Mac"
            let closingAuth = TDBAWSAccessPanel(client: closingClient, workstationName: "Execution Mac", local: false)
            closingAuth.active = true; closingAuth.hostConnectionForTesting = true
            var closingOperations: [String] = []
            closingAuth.localAuthRequestForTesting = { operation, _, _ in closingOperations.append(operation) }
            closingAuth.statusRequestForTesting = { _, completed in completed(["catalog": base, "state": "ready", "stale": false]) }
            closingAuth.beginLocalSignIn(try object(production) as NSDictionary)
            try check(closingAuth.localAuthWasSubmitted && closingAuth.localAuthStarting && closingAuth.localAuthSubmittedAt == 0, "synthetic start remains submitted before acknowledgement")
            closingAuth.stop(); closingAuth.start()
            closingAuth.applyLocalAuthStatus(["catalog": ["signInProfile": "", "phase": "SSO session signed in."], "state": "ready", "updatedAt": Date().timeIntervalSince1970])
            try check(closingAuth.localAuthMonitoring && closingAuth.localAuthUncertain && closingAuth.localAuthBanner.stringValue.contains("still unconfirmed"), "closing before acknowledgement cannot treat updatedAt greater than zero as completion")
            closingAuth.applyLocalAuthStatus(["catalog": ["signInProfile": production.id, "signInAttempt": "00000000-0000-4000-8000-000000000099"], "state": "ready", "updatedAt": Date().timeIntervalSince1970])
            closingAuth.cancelLocalSignIn()
            try check(closingAuth.localAuthAttempt == nil && !closingAuth.localAuthCancelable && closingOperations.filter { $0 == "aws.signIn.start" }.count == 1 && !closingOperations.contains("aws.signIn.cancel"), "reopened unacknowledged submission never adopts an unrelated same-profile attempt or replays start")
            closingAuth.stop(); Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil; Self.localSignInUncertainToResume = false; Self.localSignInAcknowledgedAt = nil

            let invalidRemote = TDBAWSAccessPanel(client: TDBSessionClient(), workstationName: "Remote Mac", local: false)
            invalidRemote.applyStatusSnapshot(["catalog": base, "state": "ready"])
            try check(invalidRemote.catalog.isEmpty && !invalidRemote.clientMatchesWorkstation, "a remote view never falls back to an empty local workstation identity")

            guard failed == 0 else { return false }
            print("AWS interface layout checks passed: \(checks)")
            return true
        } catch {
            let detail = (error as? PeerFailure)?.message ?? "fixtures could not be prepared"
            FileHandle.standardError.write(Data(("AWS interface regression failed: " + detail + "\n").utf8))
            return false
        }
    }

    private override convenience init() {
        self.init(client: TDBSessionClient(), workstationName: "This Mac", local: true, embedded: false)
    }

    /// The embedded view borrows a dedicated client for one execution Mac.
    /// Closing Accounts never disconnects the terminal or changes its profile.
    @objc(initWithClient:workstationName:local:)
    public convenience init(client: TDBSessionClient, workstationName: String, local: Bool) {
        self.init(client: client, workstationName: workstationName, local: local, embedded: true)
    }

    private init(client: TDBSessionClient, workstationName: String, local: Bool, embedded: Bool) {
        host = client; self.embedded = embedded; isLocalWorkstation = local
        self.workstationName = PeerProtocol.displayName(workstationName)
        workstationIdentifier = client.workstationID
        super.init()
        view.identifier = .init("aws-accounts-content")
        let title = NSTextField(labelWithString: "AWS Profiles")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        subtitle.textColor = .secondaryLabelColor
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.identifier = .init("aws-accounts-scope")
        tabs.selectedSegment = 0; tabs.target = self; tabs.action = #selector(changeTab)
        tabs.setAccessibilityLabel("AWS access view")
        tabs.isHidden = embedded
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 0
        list.identifier = .init("AWSProfiles")
        list.autoresizingMask = [.width]
        scroll.documentView = list; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        // A hairline marks an edge that rows scroll under, so a row cut by
        // the edge reads as more list rather than as a drawing fault.
        scroll.contentView.postsBoundsChangedNotifications = true; scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(chainChanged(_:)), name: TDBAWSSignInChain.didChangeNotification, object: nil)
        isViewLoadedForChain = true
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        topEdge.identifier = .init("aws-list-top-edge"); bottomEdge.identifier = .init("aws-list-bottom-edge")
        configNotice.font = .systemFont(ofSize: 12); configNotice.textColor = .systemOrange
        configNotice.identifier = .init("aws-config-issue"); configNotice.isHidden = true
        configNotice.setAccessibilityLabel("Why AWS profiles cannot be changed")
        for fixed in [localAuthCancel, localAuthSharing, sharingButton, backButton, helpButton, signInAllButton, cancel, addButton] {
            Self.scale(fixed); fixed.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        listNote.font = .systemFont(ofSize: 12); listNote.textColor = .secondaryLabelColor
        listNote.identifier = .init("aws-list-note"); listNote.isHidden = true
        // In the pane of the smallest window, with the note, a status
        // sentence and a configuration notice all showing, this is the room
        // left for the list. It is a floor, not the usual height.
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: embedded ? 100 : 220).isActive = true
        helpButton.target = self; helpButton.action = #selector(showHelp); helpButton.isBordered = false
        sharingButton.target = self; sharingButton.action = #selector(openSharing)
        sharingButton.isBordered = false; sharingButton.identifier = .init("aws-accounts-sharing")
        sharingButton.isHidden = !embedded || !local
        backButton.target = self; backButton.action = #selector(backToProfiles)
        backButton.isBordered = false; backButton.identifier = .init("aws-accounts-back")
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        backButton.imagePosition = .imageLeading; backButton.contentTintColor = .controlAccentColor
        backButton.setAccessibilityLabel("Back to AWS profiles")
        pageTitle.font = .systemFont(ofSize: 13, weight: .semibold); pageTitle.identifier = .init("aws-accounts-page-title")
        pageHeader.orientation = .horizontal; pageHeader.alignment = .centerY; pageHeader.spacing = 8
        for item in [backButton, pageTitle, NSView()] { pageHeader.addArrangedSubview(item) }
        pageHeader.isHidden = true
        let done = NSButton(title: "Done", target: self, action: #selector(closePanel)); done.keyEquivalent = "\u{1b}"
        cancel.target = self; cancel.action = #selector(cancelSignIn); cancel.isHidden = true
        addButton.target = self; addButton.action = #selector(addSignIn); addButton.identifier = .init("aws-accounts-add")
        addButton.setAccessibilityLabel("Add an AWS sign-in or profile"); addButton.isHidden = true
        let footerViews: [NSView] = embedded ? [addButton, sharingButton, NSView(), cancel, helpButton] : [addButton, helpButton, NSView(), cancel, done]
        let footer = NSStackView(views: footerViews); footer.orientation = .horizontal; footer.spacing = 12
        status.font = .systemFont(ofSize: 12); status.textColor = .secondaryLabelColor; status.isHidden = true
        signInAllText.font = .systemFont(ofSize: 12); signInAllText.textColor = .secondaryLabelColor
        signInAllText.lineBreakMode = .byTruncatingTail; signInAllText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        signInAllText.identifier = .init("aws-sign-in-all-text")
        signInAllButton.target = self; signInAllButton.action = #selector(signInToAll); signInAllButton.identifier = .init("aws-sign-in-all")
        signInAllButton.bezelColor = .controlAccentColor
        signInAllButton.toolTip = "Signs in to each one in turn with your browser. Cancel on a sign-in stops the rest."
        signInAllBar.orientation = .horizontal; signInAllBar.alignment = .centerY; signInAllBar.spacing = 12
        for item in [signInAllText, NSView(), signInAllButton] { signInAllBar.addArrangedSubview(item) }
        signInAllBar.isHidden = true
        status.setAccessibilityLabel("AWS access status")
        localAuthBanner.font = .systemFont(ofSize: 12); localAuthBanner.textColor = .secondaryLabelColor
        localAuthBanner.identifier = .init("aws-local-sign-in-status")
        localAuthCancel.target = self; localAuthCancel.action = #selector(cancelLocalSignIn)
        localAuthCancel.identifier = .init("aws-local-sign-in-cancel")
        localAuthSharing.target = self; localAuthSharing.action = #selector(showLocalSharing)
        localAuthSharing.isBordered = false; localAuthSharing.identifier = .init("aws-local-sign-in-sharing")
        let localAuthActions = NSStackView(views: [localAuthCancel, NSView(), localAuthSharing])
        localAuthActions.orientation = .horizontal; localAuthActions.spacing = 12
        localAuthSection.orientation = .vertical; localAuthSection.alignment = .leading; localAuthSection.spacing = 8
        localAuthSection.addArrangedSubview(localAuthBanner); localAuthSection.addArrangedSubview(localAuthActions)
        for child in localAuthSection.arrangedSubviews { child.widthAnchor.constraint(equalTo: localAuthSection.widthAnchor).isActive = true }
        localAuthSection.isHidden = true
        let contentViews: [NSView] = embedded ? [pageHeader, subtitle, localAuthSection, signInAllBar, scroll, listNote, status, configNotice, footer] : [title, subtitle, tabs, signInAllBar, scroll, listNote, status, configNotice, footer]
        let stack = NSStackView(views: contentViews)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let horizontalInset: CGFloat = embedded ? 16 : 24
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: horizontalInset),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -horizontalInset),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: embedded ? 12 : 24),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: embedded ? -12 : -22)
        ])
        for child in stack.arrangedSubviews { child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        for (edge, anchor) in [(topEdge, scroll.topAnchor), (bottomEdge, scroll.bottomAnchor)] {
            edge.boxType = .separator; edge.isHidden = true; edge.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(edge)
            NSLayoutConstraint.activate([edge.leadingAnchor.constraint(equalTo: scroll.leadingAnchor), edge.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                                         edge.heightAnchor.constraint(equalToConstant: 1), edge.centerYAnchor.constraint(equalTo: anchor)])
        }
        if !embedded {
            panel.title = "AWS Access on " + PeerProtocol.displayName(Host.current().localizedName ?? "This Mac")
            panel.isReleasedWhenClosed = false; panel.delegate = self
            panel.contentView = view; panel.minSize = NSSize(width: 600, height: 520)
        }
        agent.agentManagement = true
        updateSubtitle()
    }

    private var clientMatchesWorkstation: Bool {
        host.workstationID == workstationIdentifier && isLocalWorkstation == workstationIdentifier.isEmpty
    }
    private var ownerWindow: NSWindow? { view.window }
    private var hostIsConnected: Bool { hostConnectionForTesting ?? host.connected }
    private var remoteControlActive: Bool { remoteControlForTesting ?? (hostIsConnected && host.controlling) }
    private var canMutate: Bool { hostIsConnected && clientMatchesWorkstation && !snapshotStale && (isLocalWorkstation || (remoteCanManage && remoteControlActive)) }
    private func allows(_ operation: String) -> Bool { canMutate && permits(operation) }
    // Whether this view may ever send the operation: the real refusals, which
    // do not pass with time. A status that is being refreshed is not one.
    private func permits(_ operation: String) -> Bool {
        guard hostIsConnected, clientMatchesWorkstation else { return false }
        if isLocalWorkstation { return true }
        guard remoteCanManage, remoteControlActive else { return false }
        let supported: Set<String> = ["aws.check", "aws.refresh", "aws.use", "aws.source.enable", "aws.remove"]
        return supported.contains(operation) && allowedRemoteOperations.contains(operation)
    }
    // Cancelling changes nothing in the configuration, so it is never held
    // back by a status refresh or by another request.
    private var canCancelSignIn: Bool { isLocalWorkstation && hostIsConnected && clientMatchesWorkstation }
    private func scoped(_ text: String) -> String {
        isLocalWorkstation ? text : text.replacingOccurrences(of: "This Mac", with: workstationName)
    }

    @objc public func start() {
        guard !active else { return }
        active = true; lifecycle += 1
        if embedded && localAuthProfileID == nil, let profileID = Self.localSignInToResume {
            localAuthProfileID = profileID; localAuthAttempt = Self.localSignInAttemptToResume; localAuthMonitoring = true
            localAuthUncertain = Self.localSignInUncertainToResume || localAuthAttempt == nil
            localAuthSubmittedAt = Self.localSignInAcknowledgedAt ?? 0
            localAuthSection.isHidden = false; localAuthCancel.isHidden = true
            localAuthBanner.stringValue = "Checking the sign-in started on This Mac…"
        }
        if localAuthMonitoring { connectLocalAuth { [weak self] in self?.refreshLocalAuth() } }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        // Shows, once, that the list scrolls when it does not all fit.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.updateListEdges(); if self.listOverflows { self.scroll.flashScrollers() }
        }
    }

    @objc public func stop() {
        active = false; lifecycle += 1; statusRequestPending = false; pending = false
        timer?.invalidate(); timer = nil
        failQueued("AWS Access closed before this finished.")
        if chain.owner === self { chain.cancel() }
        staleTimer?.invalidate(); staleTimer = nil; staleSince = nil
        localAuthClient?.close(); localAuthClient = nil; localAuthStatusPending = false
        if localAuthStarting && !localAuthWasSubmitted {
            localAuthMonitoring = false
            if Self.localSignInToResume == localAuthProfileID { Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil }
        }
        if localAuthMonitoring && localAuthWasSubmitted && localAuthAttempt == nil {
            localAuthUncertain = true
            if Self.localSignInToResume == localAuthProfileID { Self.localSignInUncertainToResume = true }
        }
        localAuthStarting = false
        if !embedded { host.close() }
        agent.close()
    }

    @objc(applyStatusSnapshot:)
    public func applyStatusSnapshot(_ snapshot: NSDictionary) {
        guard clientMatchesWorkstation else {
            status.stringValue = "This workstation changed. Reopen Accounts to view its AWS access."
            return
        }
        if let identity = snapshot["workstationID"] as? String, identity != workstationIdentifier { return }
        if let error = snapshot["error"] as? String {
            snapshotStale = true; snapshotState = "unavailable"; snapshotMessage = error
            status.stringValue = error; render(); return
        }
        let wasStale = snapshotStale
        let envelope = snapshot["catalog"] as? [String: Any]
        let capabilities = snapshot["capabilities"] as? [String: Any] ?? [:]
        allowedRemoteOperations = Set(capabilities["allowedOperations"] as? [String] ?? [])
        remoteCanManage = capabilities["canManage"] as? Bool == true
        remoteRequiresControl = capabilities["requiresControl"] as? Bool == true
        snapshotState = snapshot["state"] as? String ?? "ready"
        snapshotMessage = snapshot["message"] as? String
        snapshotStale = snapshot["stale"] as? Bool == true || snapshotState != "ready"
        catalog = envelope ?? (snapshot as? [String: Any] ?? [:])
        lastSnapshot = snapshot as? [String: Any] ?? [:]
        trackSignInAttempt()
        applyCatalogStatus(catalog, restoreFreshState: wasStale && !snapshotStale && staleNoticeShown)
        if snapshotStale {
            // A refresh that is over within a moment says nothing. One that
            // lasts, or a real problem, is reported.
            let brief = snapshotMessage == nil && hostIsConnected && snapshotState != "unavailable"
            if staleSince == nil { staleSince = Date() }
            if !brief || Date().timeIntervalSince(staleSince ?? Date()) >= staleNoticeDelay { showStaleNotice() }
            else if staleTimer == nil && active {
                let timer = Timer(timeInterval: staleNoticeDelay, repeats: false) { [weak self] _ in
                    self?.staleTimer = nil; if self?.snapshotStale == true { self?.showStaleNotice() }
                }
                RunLoop.main.add(timer, forMode: .common); staleTimer = timer
            }
        } else {
            staleSince = nil; staleNoticeShown = false; staleTimer?.invalidate(); staleTimer = nil
            if actionError == nil && !pending && displayed(catalog["phase"] as? String ?? "").isEmpty { status.stringValue = "" }
        }
        updateSubtitle(); render(); updateFooterCancel()
        statusDidChange?(snapshot)
        drainQueue(); driveChain()
    }

    private func showStaleNotice() {
        let fallback: String
        if hostIsConnected {
            fallback = (snapshotState == "unavailable" ? "AWS status is unavailable on " + workstationName + "." : "Updating AWS status on " + workstationName + "…") +
                (catalog.isEmpty ? "" : " Showing last-known details.")
        } else {
            fallback = "Reconnect " + workstationName + " to update AWS status." + (catalog.isEmpty ? "" : " Showing last-known details.")
        }
        status.stringValue = snapshotMessage ?? fallback; staleNoticeShown = true
    }

    // A sign-in's header already says that it is signing in or signed in. The
    // line under the list repeats the service only when there is more to
    // say: the service flags its sentence as a problem, or an attempt ended
    // without signing in.
    private func displayed(_ phase: String) -> String {
        guard checksItself, !phase.isEmpty else { return phase }
        let signIns = AWSSignInPresentation.signIns(catalog: catalog) ?? []
        let attempt = attemptBefore.map { before in (before: before, after: signIns.first { $0.id == before.id }) }
        return AWSSignInPresentation.statusLine(phase: phase, flagged: catalog["phaseNeedsAttention"] as? Bool == true, attempt: attempt, now: now).shown
    }

    // Remembers each sign-in as it last stood while no browser sign-in was
    // running for it, and which one the latest attempt was for.
    private func trackSignInAttempt() {
        let signIns = AWSSignInPresentation.signIns(catalog: catalog) ?? []
        let selected = catalog["signInProfile"] as? String ?? ""
        for signIn in signIns {
            let running = signIn.state == "signingIn" || (!selected.isEmpty && signIn.profileIDs.contains(selected))
            if running { if attemptBefore?.id != signIn.id || !attemptRunning { attemptBefore = settledSignIns[signIn.id] ?? signIn }; }
            else { settledSignIns[signIn.id] = signIn }
        }
        let wasRunning = attemptRunning
        attemptRunning = signIns.contains { $0.id == attemptBefore?.id && ($0.state == "signingIn" || (!selected.isEmpty && $0.profileIDs.contains(selected))) }
        // The outcome is judged against the sign-in as it stood before.
        if let before = attemptBefore, !attemptRunning, !wasRunning { settledSignIns[before.id] = signIns.first { $0.id == before.id } ?? before }
    }

    // The header of a running sign-in carries its Cancel. The footer offers
    // one only when no header does (an older execution Mac, the Sharing page,
    // or a sign-in for a profile that has no header).
    private func updateFooterCancel() {
        cancel.isHidden = !isLocalWorkstation || (catalog["signInProfile"] as? String ?? "").isEmpty || headerOffersCancel
        cancel.isEnabled = canCancelSignIn
    }

    @objc private func listScrolled() { updateListEdges() }

    private func updateListEdges() {
        let visible = scroll.contentView.bounds, height = list.frame.height
        let overflows = height > visible.height + 0.5
        topEdge.isHidden = !overflows || visible.minY <= 0.5
        bottomEdge.isHidden = !overflows || visible.maxY >= height - 0.5
        if overflows && !listOverflows && active { scroll.flashScrollers() }
        listOverflows = overflows
    }

    private func show() {
        panel.center(); TDBActivation.presentAndActivate(panel)
        host.connect { [weak self] _ in self?.refresh() }
        agent.connect { [weak self] _ in self?.refresh() }
        start()
    }

    private func label(_ text: String, small: Bool = false) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: text)
        view.textColor = .secondaryLabelColor
        view.font = .systemFont(ofSize: 12)
        return view
    }

    // True when the execution Mac's service checks access without being
    // asked, which it does once it publishes sign-ins.
    private var checksItself: Bool { catalog["signIns"] is [[String: Any]] }

    private func updateSubtitle() {
        if embedded {
            let sharing = tabs.selectedSegment == 1
            subtitle.stringValue = sharing ? "Choose paired Macs for AWS sharing. Approval is required on both Macs."
                : "AWS profiles are available across tabs on " + workstationName + "." + (checksItself ? " Access is checked automatically." : "")
            pageTitle.stringValue = sharing ? "AWS Sharing" : ""
            pageHeader.isHidden = !sharing; backButton.isHidden = !sharing
            sharingButton.isHidden = !isLocalWorkstation || sharing
            helpButton.isHidden = false
        } else {
            subtitle.stringValue = tabs.selectedSegment == 0
                ? "Manage profiles for commands on This Mac. " + (checksItself ? "Access is checked automatically." : "Existing profiles are detected automatically.")
                : "Choose which paired Macs may exchange selected AWS access. Approval is required on both Macs."
        }
    }

    @objc private func openSharing() {
        guard isLocalWorkstation else { return }
        tabs.selectedSegment = 1
        if embedded && !agent.connected { agent.connect { [weak self] _ in self?.refresh() } }
        changeTab()
    }

    @objc private func addSignIn() { manage(.addSignIn) }

    @objc private func backToProfiles() {
        tabs.selectedSegment = 0; changeTab()
    }

    @objc private func changeTab() {
        rowsSignature = ""; updateSubtitle(); render(); refresh()
    }

    private func refresh() {
        guard active else { return }
        guard clientMatchesWorkstation else {
            status.stringValue = "This workstation changed. Reopen Accounts to view its AWS access."
            return
        }
        if (hostIsConnected || statusRequestForTesting != nil) && !statusRequestPending {
            statusRequestPending = true
            let generation = lifecycle
            let completed: (NSDictionary) -> Void = { [weak self] result in
                guard let self, self.active, self.lifecycle == generation, self.clientMatchesWorkstation else { return }
                self.statusRequestPending = false
                self.applyStatusSnapshot(result)
            }
            if let statusRequestForTesting { statusRequestForTesting("aws.status", completed) }
            else { host.request("aws.status", payload: [:], completion: completed) }
        } else if !hostIsConnected {
            let message = isLocalWorkstation ? "Reconnect this Mac’s background service to update AWS access." : "Reconnect \(workstationName) to view its AWS access."
            applyStatusSnapshot(["catalog": catalog, "state": "disconnected", "stale": true, "message": message,
                "summary": TDBAWSStatusModel.fallbackSummary(for: "disconnected")])
        }
        refreshLocalAuth()
        if agent.connected && (!embedded || tabs.selectedSegment == 1) {
            let generation = lifecycle
            agent.request("peers.state", payload: [:]) { [weak self] result in
                guard let self, self.active, self.lifecycle == generation else { return }
                self.peerState = result as? [String: Any] ?? [:]; self.render()
            }
        }
    }

    private func applyCatalogStatus(_ result: [String: Any], restoreFreshState: Bool = false) {
        let phase = displayed(result["phase"] as? String ?? "")
        let changed = lastPhase.map { $0 != phase } ?? false
        let signingIn = !(result["signInProfile"] as? String ?? "").isEmpty
        if !pending { lastPhase = phase }
        if let error = actionError { status.stringValue = error }
        else if !pending && restoreFreshState { status.stringValue = phase }
        else if !pending && !phase.isEmpty && (signingIn || changed) { status.stringValue = phase }
        else if status.stringValue == "Waiting for this Mac’s background service…" { status.stringValue = "" }
    }

    private func clearRows() {
        listNote.stringValue = ""
        for view in list.arrangedSubviews { list.removeArrangedSubview(view); view.removeFromSuperview() }
        actions.removeAll(); buttonActions.removeAll(); choices.removeAll()
    }

    private func addRow(_ row: NSStackView) {
        row.orientation = .vertical; row.alignment = .leading; row.spacing = 6
        row.setHuggingPriority(.required, for: .vertical)
        list.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor, constant: -12).isActive = true
        for view in row.arrangedSubviews { view.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
    }

    // Tests set this above 1 to stand in for a system whose font is wider,
    // as on earlier versions of macOS. Every button's text is drawn larger by
    // that factor, and nothing may truncate.
    static var textScaleForTesting: CGFloat = 1
    private static func scale(_ control: NSButton) {
        let factor: CGFloat = textScaleForTesting
        guard factor != 1, let font = control.font else { return }
        control.font = NSFont.systemFont(ofSize: font.pointSize * factor)
    }

    // The width a button needs for a title, measured from the button itself:
    // its text in the system's font plus the bezel's own padding.
    private var measuredTitleWidths: [String: CGFloat] = [:]
    private func titleWidth(_ title: String) -> CGFloat {
        let key: String = title + "|" + String(Double(Self.textScaleForTesting))
        if let known = measuredTitleWidths[key] { return known }
        let probe = NSButton(title: title, target: nil, action: nil)
        Self.scale(probe)
        let width: CGFloat = probe.fittingSize.width.rounded(.up)
        measuredTitleWidths[key] = width
        return width
    }

    private func button(_ title: String, action: @escaping () -> Void) -> NSButton {
        let value = NSButton(title: title, target: self, action: #selector(invokeAction(_:)))
        Self.scale(value)
        buttonActions[ObjectIdentifier(value)] = action
        value.isEnabled = !pending && canMutate
        return value
    }
    @objc private func invokeAction(_ sender: NSButton) {
        buttonActions[ObjectIdentifier(sender)]?()
    }

    private func render() {
        guard !trackingMenu else { return }
        let syncing = tabs.selectedSegment == 1
        updateManagementControls()
        var body: [String: Any]
        if syncing {
            let enabled = syncDraft.map { Array($0).sorted() } ?? (peerState["awsPeers"] as? [String] ?? [])
            body = ["peers": peerState["peers"] ?? [], "enabled": enabled,
                    "connected": agent.connected, "states": peerState["awsStatus"] ?? [:]]
        } else {
            body = ["profiles": catalog["profiles"] ?? [], "configuredProfileIDs": catalog["configuredProfileIDs"] ?? [], "localProfileNames": catalog["localProfileNames"] ?? [], "accounts": catalog["accounts"] ?? [],
                    "installed": catalog["installed"] ?? [], "sourceStatus": catalog["sourceStatus"] ?? [:], "sourceChecks": catalog["sourceChecks"] ?? [:],
                    "usable": AWSProfilePresentation.rows(catalog: catalog).filter { $0.usableExpiration() != nil }.map(\.id),
                    "sources": catalog["sources"] ?? [], "signIn": catalog["signInProfile"] ?? "",
                    "signInProfiles": catalog["signInProfiles"] ?? [], "authentication": catalog["authentication"] ?? [:],
                    "signIns": catalog["signIns"] ?? "", "configWritable": configWritable, "configIssue": catalog["configIssue"] ?? "",
                    // The countdown and the disclosure are drawn from these, so
                    // a change in either redraws the list.
                    "signInText": (AWSSignInPresentation.signIns(catalog: catalog) ?? []).map { signIn -> String in
                        let summary = signIn.summary(profileCount: signIn.profileIDs.count, now: now)
                        return signIn.id + "|" + summary.brief + "|" + summary.detail + "|" + (isExpanded(signIn) ? "open" : "closed")
                    },
                    "error": actionError ?? "", "awsPeers": peerState["awsPeers"] ?? []]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return }
        let minute = Int(now.timeIntervalSince1970 / 60)
        let signature = "\(syncing):\(pending):\(minute):\(isLocalWorkstation):\(snapshotStale):\(remoteCanManage):\(remoteControlActive):\(allowedRemoteOperations.sorted()):" + String(decoding: data, as: UTF8.self)
        guard signature != rowsSignature else { return }
        let position = scroll.contentView.bounds.origin
        rowsSignature = signature; clearRows()
        headerOffersCancel = false
        if syncing { renderMacs() } else { renderProfiles() }
        list.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: list.fittingSize.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(position.y, max(0, list.frame.height - scroll.contentSize.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
        updateFooterCancel(); updateListEdges()
    }

    private func renderMacs() {
        guard isLocalWorkstation, agent.connected else {
            addRow(NSStackView(views: [label("Waiting for this Mac’s networking. Check any macOS Keychain or background-app permission prompt, then try again.")]))
            return
        }
        let peers = peerState["peers"] as? [[String: Any]] ?? []
        let enabled = syncDraft ?? Set(peerState["awsPeers"] as? [String] ?? [])
        let states = peerState["awsStatus"] as? [String: String] ?? [:]
        if peers.isEmpty {
            addRow(NSStackView(views: [label("Pair a Mac in TerminalDB → Workstations, then choose it here.")]))
        }
        for peer in peers {
            guard let id = peer["id"] as? String, let name = peer["name"] as? String else { continue }
            let choice = NSButton(checkboxWithTitle: name, target: self, action: #selector(syncMacChanged(_:)))
            choice.state = enabled.contains(id) ? .on : .off; choice.isEnabled = canMutate
            choices.append((id, choice))
            let detail = label(enabled.contains(id) ? states[id] ?? "Waiting for the other Mac" : "Sharing off")
            let row = NSStackView(views: [choice, NSView(), detail]); row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 12
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            detail.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.46).isActive = true
            choice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addRow(NSStackView(views: [row]))
        }
        addRow(NSStackView(views: [label("Sharing includes profiles received from your other approved Macs. Changes save automatically.", small: true)]))
    }

    private func recoversNativeSource(_ item: AWSProfilePresentation) -> Bool {
        item.needsIncomingSourceRecovery(isSource: (catalog["sources"] as? [String] ?? []).contains(item.id))
    }

    private var signInBusy: Bool {
        !(catalog["signInProfile"] as? String ?? "").isEmpty || (AWSSignInPresentation.signIns(catalog: catalog) ?? []).contains { $0.state == "signingIn" }
    }

    // Adding, editing and deleting need a service that publishes sign-ins,
    // and always happen on this Mac.
    private var canManageProfiles: Bool { isLocalWorkstation && catalog["signIns"] is [[String: Any]] }
    private var configWritable: Bool { catalog["configWritable"] as? Bool ?? true }
    static let busyEditNote = "Available when the sign-in in progress finishes or is canceled."
    /// Why editing and deleting are unavailable right now, or nil. The
    /// service refuses them during a browser sign-in, so they are not offered.
    private var editBlock: String? { !configWritable ? configIssue : signInBusy ? Self.busyEditNote : nil }
    private var configIssue: String {
        let issue = catalog["configIssue"] as? String ?? ""
        return issue.isEmpty ? "TerminalDB cannot change the AWS configuration file on This Mac." : issue
    }

    private enum Management {
        case addSignIn, addProfiles(String), editSignIn(String), deleteSignIn(String)
        // A row stands for one configured name, so it names the profile.
        case editProfile(String, name: String? = nil), deleteProfile(String, name: String? = nil)
        var name: String {
            switch self {
            case .addSignIn: return "addSignIn"
            case .addProfiles: return "addProfiles"
            case .editSignIn: return "editSignIn"
            case .deleteSignIn: return "deleteSignIn"
            case .editProfile: return "editProfile"
            case .deleteProfile: return "deleteProfile"
            }
        }
        var id: String {
            switch self {
            case .addSignIn: return ""
            case .addProfiles(let id), .editSignIn(let id), .deleteSignIn(let id), .editProfile(let id, _), .deleteProfile(let id, _): return id
            }
        }
    }

    private var settled: Bool { canMutate && !pending && queued.isEmpty }
    private lazy var editor = AWSProfileEditor(host: .init(
        window: { [weak self] in self?.ownerWindow },
        catalog: { [weak self] in self?.catalog ?? [:] },
        // True only when the catalog is fresh and nothing is in flight or
        // waiting, which is what the editor's sign-in wait reads it for.
        canMutate: { [weak self] in self?.settled ?? false },
        send: { [weak self] operation, payload, completion in
            guard let self else { completion(["error": "AWS Access is closed."]); return }
            self.send(operation, payload, completion: completion)
        },
        changed: { [weak self] in self?.managementChanged() }))

    private func manage(_ action: Management) {
        guard canManageProfiles, canMutate, !pending, configWritable else { return }
        switch action {
        case .editProfile(_, let name), .deleteProfile(_, let name): lastManagedName = name
        default: lastManagedName = nil
        }
        if let manageForTesting { manageForTesting(action.name, action.id); return }
        switch action {
        case .addSignIn: editor.addSignIn()
        case .addProfiles(let id): editor.addProfiles(signInID: id)
        case .editSignIn(let id): editor.editSignIn(signInID: id)
        case .deleteSignIn(let id): editor.deleteSignIn(signInID: id)
        case .editProfile(let id, let name):
            if let name { editor.editProfile(profileID: id, name: name) } else { editor.editProfile(profileID: id) }
        case .deleteProfile(let id, let name):
            if let name { editor.deleteProfile(profileID: id, name: name) } else { editor.deleteProfile(profileID: id) }
        }
    }

    private func managementChanged() {
        rowsSignature = ""
        if isLocalWorkstation && agent.connected { agent.request("aws.sync.now", payload: [:]) { _ in } }
        refresh(); render()
    }

    private func updateManagementControls() {
        // The empty state carries its own Add, so the footer does not repeat it.
        let empty = AWSProfilePresentation.rows(catalog: catalog).isEmpty && (AWSSignInPresentation.signIns(catalog: catalog) ?? []).isEmpty
        addButton.isHidden = !canManageProfiles || tabs.selectedSegment == 1 || empty
        addButton.isEnabled = !pending && canMutate && configWritable
        addButton.toolTip = configWritable ? "Add an AWS sign-in or a console-login profile." : configIssue
        // The reason is on the page, not only in a tooltip.
        // An empty list already says it at the top.
        let blocked = canManageProfiles && !configWritable && tabs.selectedSegment == 0 && !empty
        configNotice.stringValue = blocked ? configIssue : ""; configNotice.toolTip = blocked ? "Add, edit and delete are unavailable until this is resolved. Sign-in and sharing still work." : nil
        configNotice.isHidden = !blocked
        updateSignInAll()
        updateSubtitle()
    }

    // MARK: Sign In to All

    // The same presentation the footer popover lists, so the page, the
    // popover and the menu agree on which sign-ins a run covers and in what
    // order.
    private var chainFooter: NSDictionary {
        var snapshot = lastSnapshot
        snapshot["catalog"] = catalog
        if snapshot["state"] == nil { snapshot["state"] = snapshotStale ? "stale" : "ready" }
        if snapshot["summary"] == nil { snapshot["summary"] = TDBAWSStatusModel.summary(catalog, now: now) }
        return TDBAWSFooterPresentation.footer(for: snapshot as NSDictionary, local: true, now: now)
    }
    private var signInAllCount: Int { isLocalWorkstation ? (chainFooter["signInAllCount"] as? Int ?? 0) : 0 }
    private var chainRuns: Bool { isLocalWorkstation && chain.isRunning }
    /// What a sign-in's header says while a run has not reached it yet, or
    /// has just asked for it. Nil when the header speaks for itself.
    private func chainNote(_ signIn: AWSSignInPresentation) -> String? {
        guard chainRuns, signIn.state != "signingIn" else { return nil }
        if chain.waitingIDs.contains(signIn.id) { return "Waiting to sign in…" }
        if chain.currentID == signIn.id && signIn.needsSignIn(now: now) { return "Starting sign-in…" }
        return nil
    }

    private func updateSignInAll() {
        let count = signInAllCount
        let running = chainRuns
        signInAllBar.isHidden = tabs.selectedSegment == 1 || !(running || count >= 2)
        if running {
            let title = (AWSSignInPresentation.signIns(catalog: catalog) ?? []).first { $0.id == chain.currentID }?.title
            signInAllText.stringValue = title.map { "Signing in to " + $0 + " (\(chain.position) of \(chain.total)). Cancel on that sign-in stops the rest." }
                ?? "Signing in to each one in turn. Cancel on a sign-in stops the rest."
        } else {
            signInAllText.stringValue = "\(count) sign-ins need you to sign in."
        }
        signInAllText.toolTip = signInAllText.stringValue
        signInAllButton.isHidden = running
        signInAllButton.isEnabled = !pending && canMutate && !signInBusy
    }

    // Starts the shared run, the same one the footer popover and the app
    // menu start.
    @objc private func signInToAll() {
        guard !chainRuns, signInAllCount >= 2, !pending, canMutate, !signInBusy else { return }
        chain.begin(chainFooter); chain.owner = self
        driveChain()
    }

    @objc private func chainChanged(_ note: Notification) {
        guard (note.object as AnyObject?) === chain else { return }
        rowsSignature = ""; render()
    }

    // Called with every status. The run itself decides when the sign-in it
    // is on is over and which one is next. Whoever sees that first, this
    // page or a window's footer, sends the request, once.
    private func driveChain() {
        guard chainRuns else { return }
        guard permits("aws.signIn.start") else { if chain.owner === self { chain.cancel() }; return }
        guard !snapshotStale, !pending else { return }
        guard let next = chain.advance(chainFooter, now: now) as? [String: Any], let operation = next["operation"] as? String,
              let payload = next["payload"] as? [String: Any] else { return }
        request(operation, payload)
    }

    // Buttons only, and only for real work. Sharing lives in the row's menu,
    // and status words such as Ready live in the status line, so the right
    // column always means "something to do".
    private func profileButton(_ action: AWSProfileRowAction, item: AWSProfilePresentation) -> NSButton? {
        let remoteOperation: String?
        switch action {
        case .useSharedAccess: remoteOperation = "aws.use"
        case .signIn, .signInAgain, .syncNow, .review: remoteOperation = nil
        default: return nil
        }
        if !isLocalWorkstation {
            if action == .signIn || action == .signInAgain {
                guard item.sourceCheck.state == "signInRequired", localSignInHandler != nil else { return nil }
                return localSignInButton(target: item.id, label: "Sign in on This Mac for " + item.name)
            }
            if action == .review { return button("Review…") { [weak self] in self?.showReview(item) } }
            guard let remoteOperation, allows(remoteOperation) else { return nil }
        }
        let title: String
        if action == .useSharedAccess {
            title = recoversNativeSource(item) ? "Use Shared Access…" : scoped(action.title) + (canInstallImmediately(item) ? "" : "…")
        } else { title = action.title }
        let value = button(title) { [weak self] in self?.performProfileAction(action, item: item) }
        value.setAccessibilityLabel(title + " for " + item.name)
        if action == .signIn || action == .signInAgain { value.isEnabled = value.isEnabled && !signInBusy }
        return value
    }

    private func localSignInButton(target: String, label: String) -> NSButton {
        let value = NSButton(title: "Sign In Here…", target: self, action: #selector(invokeAction(_:)))
        Self.scale(value)
        buttonActions[ObjectIdentifier(value)] = { [weak self] in self?.requestLocalSignIn(target) }
        value.isEnabled = !pending && !snapshotStale
        value.toolTip = "Sign in on This Mac, then share access with " + workstationName + " through your approved connection."
        value.setAccessibilityLabel(label)
        return value
    }

    private func performProfileAction(_ action: AWSProfileRowAction, item: AWSProfilePresentation) {
        switch action {
        case .signIn, .signInAgain:
            // Signing in never starts sharing. Sharing is its own menu item.
            if isLocalWorkstation { request("aws.signIn.start", ["profileId": item.id, "enroll": false]) }
            else { requestLocalSignIn(item.id) }
        case .useSharedAccess: install(item)
        case .syncNow: syncNow()
        case .review: showReview(item)
        default: break
        }
    }

    private func showReview(_ item: AWSProfilePresentation) {
        let title = item.name + " needs review"
        let text = "Different sign-ins provide conflicting identities for this profile. Choose the intended account on the Mac that shares it, then sync again."
        if let alertForTesting { alertForTesting(title, text); return }
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = text
        alert.addButton(withTitle: "OK"); if let ownerWindow { alert.beginSheetModal(for: ownerWindow) }
    }

    private func sharingSetupRow(_ copy: String, buttonTitle: String) -> NSStackView {
        let text = label(copy)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let setup = button(buttonTitle) { [weak self] in
            guard let self else { return }; self.openSharing()
        }
        setup.setAccessibilityLabel(buttonTitle + " for AWS sharing")
        setup.widthAnchor.constraint(equalToConstant: max(140, titleWidth(buttonTitle))).isActive = true
        let line = NSStackView(views: [text, setup])
        line.orientation = .horizontal; line.alignment = .centerY; line.spacing = 12
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return NSStackView(views: [line])
    }

    // Nothing is configured yet: say so briefly and offer the next step.
    private func emptyState() -> NSStackView {
        // A configuration that cannot be used is the reason the list is
        // empty, so it is said here, at the top, in place of the invitation.
        let unusable = !configWritable && !configIssue.isEmpty
        let heading = NSTextField(labelWithString: unusable ? "TerminalDB cannot use the AWS configuration on This Mac" : "No AWS profiles on This Mac yet")
        heading.font = .systemFont(ofSize: 14, weight: .semibold); heading.identifier = .init("aws-empty-title")
        heading.lineBreakMode = .byTruncatingTail; heading.toolTip = heading.stringValue
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = label(unusable ? configIssue + " Profiles appear here, and Add becomes available, once that is resolved."
            : "Add an AWS sign-in to choose the accounts and roles you use, or receive access from an approved Mac in Sharing. Profiles already in your AWS CLI configuration appear here automatically.")
        text.identifier = .init("aws-empty-text")
        let add = button("Add…") { [weak self] in self?.manage(.addSignIn) }
        add.identifier = .init("aws-empty-add"); add.bezelColor = .controlAccentColor
        add.isEnabled = add.isEnabled && configWritable
        add.toolTip = configWritable ? "Add an AWS sign-in or a console-login profile." : configIssue
        add.setAccessibilityLabel("Add an AWS sign-in or profile")
        var controls: [NSView] = [add]
        if !embedded {
            let sharing = button("Set Up Sharing") { [weak self] in self?.openSharing() }
            sharing.setAccessibilityLabel("Set Up Sharing for AWS sharing"); controls.append(sharing)
        }
        controls.append(NSView())
        let line = NSStackView(views: controls); line.orientation = .horizontal; line.alignment = .centerY; line.spacing = 10
        let stack = NSStackView(views: [heading, text, line])
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 6, right: 0)
        return stack
    }

    /// The best known time this profile's issued credentials stop working.
    private func accessEnd(_ item: AWSProfilePresentation, source: Bool) -> Double? {
        let values = [source && !item.isInstalled ? item.verifiedNativeExpiration(now: now) : nil, item.usableExpiration(now: now),
                      item.sourceCheck.expiration.flatMap { $0 > now.timeIntervalSince1970 ? $0 : nil }]
        return values.compactMap { $0 }.max()
    }

    private struct ProfileStatus {
        var text: String
        var attention: Bool
        // The sign-in header already reports this, so it is not counted again.
        var fromSignIn: Bool
        var tooltip: String
    }

    private struct ProfileRowModel {
        var item: AWSProfilePresentation
        var source: Bool
        var presentation: AWSProfileRowState
        var status: ProfileStatus
        var actions: [AWSProfileRowAction]
        // The configured name this row shows, and the other names the same
        // account and role has on this Mac.
        var name: String
        var otherNames: [String] = []
        var needsAttention: Bool { status.attention && !status.fromSignIn }
    }

    private func rowModel(_ item: AWSProfilePresentation, signIn: AWSSignInPresentation?, sources: Set<String>,
                          states: [String: String], signingIn: Set<String>) -> ProfileRowModel {
        let source = sources.contains(item.id)
        let presentation = item.rowState(isSource: source, sourceStatus: states[item.id], isSigningIn: signingIn.contains(item.id), now: now)
        // A grouped profile gets sign-in from its header. Sharing is a menu item.
        let allowed: [AWSProfileRowAction] = signIn == nil ? [.useSharedAccess, .syncNow, .review, .signIn, .signInAgain] : [.useSharedAccess, .syncNow, .review]
        let actions = [presentation.primaryAction, presentation.secondaryAction].compactMap { $0 }.filter(allowed.contains)
        return .init(item: item, source: source, presentation: presentation,
                     status: profileStatus(item, presentation: presentation, source: source, signIn: signIn), actions: actions, name: item.name)
    }

    // One status line per profile. A grouped profile never repeats its
    // sign-in's prompt; it says what that means for this profile.
    private func profileStatus(_ item: AWSProfilePresentation, presentation: AWSProfileRowState, source: Bool,
                               signIn: AWSSignInPresentation?) -> ProfileStatus {
        let check = item.sourceCheck
        var notes: [String] = []
        if ["accessDenied", "checkFailed", "networkUnavailable", "signInRequired"].contains(check.state) { notes.append(check.guidance) }
        if let last = check.checkedAt, last.isFinite, last > 0 { notes.append("Last checked " + AWSSignInPresentation.moment(last, now: now)) }
        func result(_ text: String, _ attention: Bool, fromSignIn: Bool = false) -> ProfileStatus {
            .init(text: text, attention: attention, fromSignIn: fromSignIn, tooltip: ([text] + notes).joined(separator: "\n"))
        }
        // Under a sign-in the service checks by itself, a profile is never
        // left unexplained: the note says why no check button is needed.
        let automatic = signIn.map { $0.checksAutomatically && item.hasLocalProfile && !item.isInstalled } ?? false
        if signIn != nil { notes.append(Self.automaticCheckNote) }
        let ownWork: [AWSProfileRowAction] = [.useSharedAccess, .syncNow, .review, .signingIn]
        if let signIn, signIn.state == "signedOut", !(presentation.primaryAction.map(ownWork.contains) ?? false) {
            if let end = accessEnd(item, source: source) { return result("Access until " + AWSSignInPresentation.moment(end, now: now), true, fromSignIn: true) }
            if check.state == "notChecked" && (item.hasLocalProfile || source) { return result("Checked after sign-in", false, fromSignIn: true) }
            if item.hasLocalProfile || source { return result("Signed out · sign in above to renew", true, fromSignIn: true) }
        }
        let signedIn = signIn.map { !$0.needsSignIn(now: now) } ?? false
        var text = presentation.availabilityText
        switch presentation.primaryAction {
        case .signingIn: text = "Signing in…"
        case .refreshing: text = "Checking…"
        case .ready:
            // A healthy row is one word. How it stays ready is in the tooltip.
            if presentation.needsAttention || text.isEmpty { text = text.isEmpty ? "Ready" : "Ready · " + text }
            else { notes.insert(text + ".", at: 0); text = "Ready" }
        case .accessDenied: text = "Access denied · AWS refused this account or role"
        case .checkFailed: text = "Couldn’t check access · TerminalDB will try again"
        case .networkUnavailable: text = "Can’t reach AWS · waiting for internet"
        default: break
        }
        if text == "Checking access…" { text = "Checking…" }
        if text == "Not checked" {
            // The AWS CLI fetches an unshared profile's credentials on demand,
            // so a passed check stays good while its sign-in lasts.
            let onDemand = item.hasLocalProfile && !item.isInstalled && !source
            if automatic {
                // No result yet means the check is queued or running.
                text = onDemand && check.state == "ready" ? "Ready" : "Checking…"
            } else if signIn != nil {
                text = "Checked after sign-in"
            } else if offersCheck(item, presentation: presentation, source: source, signIn: signIn) {
                text = "Not checked"
            } else if signInRows == nil && !isLocalWorkstation {
                // An older TerminalDB there neither checks by itself nor lets
                // this Mac ask it to.
                text = "Not checked · update TerminalDB on " + workstationName
                notes.insert("The TerminalDB on " + workstationName + " is older and does not check access automatically. Update it there, or check this profile on that Mac.", at: 0)
            } else {
                text = "Not checked yet"
            }
        }
        if signIn != nil, text.contains("Sign in") || text == "Sign-in needed" {
            text = "Renewal paused · " + (signedIn ? "reauthenticate above" : "sign in above")
        }
        return result(text, presentation.needsAttention)
    }

    private static let automaticCheckNote = "TerminalDB checks access automatically while you are signed in."

    // A profile outside any sign-in the service checks by itself (an older
    // execution Mac, mostly) keeps the manual check that still works there.
    private func offersCheck(_ item: AWSProfilePresentation, presentation: AWSProfileRowState, source: Bool, signIn: AWSSignInPresentation?) -> Bool {
        guard signIn == nil, presentation.availabilityText == "Not checked", item.hasLocalProfile || source,
              item.sourceCheck.state != "checking" else { return false }
        return allows(source ? "aws.refresh" : "aws.check")
    }

    private func checkAccess(_ item: AWSProfilePresentation, source: Bool) {
        request(source ? "aws.refresh" : "aws.check", ["profileId": item.id, "manual": true])
    }

    private func moreButton(_ menu: NSMenu, label: String) -> NSButton {
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        let more = NSButton(image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Actions") ?? NSImage(), target: self, action: #selector(showActions(_:)))
        more.isBordered = false; more.menu = menu; more.isEnabled = !pending && menu.items.contains { $0.isEnabled }
        more.isHidden = menu.items.isEmpty; more.setAccessibilityLabel(label); more.toolTip = label
        return more
    }

    private func separate(_ menu: NSMenu) {
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
    }

    // Everything a profile can do that is not its one row button.
    private func addProfileMenuItems(_ item: AWSProfilePresentation, name: String, source: Bool, to menu: NSMenu) {
        let id = item.id, receiver = item.isInstalled && !source
        if allows("aws.source.enable") && !source && item.hasLocalProfile {
            addMenuItem(AWSProfileRowAction.shareAccess.title, to: menu) { [weak self] in self?.request("aws.source.enable", ["profileId": id]) }
        }
        if allows("aws.remove") && source {
            addMenuItem("Stop Sharing…", to: menu) { [weak self] in self?.remove(id: id, name: item.name, source: true) }
        }
        // Received access needs no sign-in here. Offer one only as a way out
        // when that access is not usable.
        if receiver && item.usableExpiration(now: now) == nil {
            if isLocalWorkstation {
                addMenuItem("Sign In on This Mac…", to: menu, enabled: !signInBusy) { [weak self] in self?.request("aws.signIn.start", ["profileId": id, "enroll": false]) }
            } else if localSignInHandler != nil, !recoversNativeSource(item) {
                addMenuItem("Sign In on This Mac…", to: menu) { [weak self] in self?.requestLocalSignIn(id) }
                menu.items.last?.isEnabled = !pending && !snapshotStale
            }
        }
        if allows("aws.use") && item.isInstalled {
            addMenuItem("Use Another Profile Name…", to: menu) { [weak self] in
                guard let self else { return }
                let rows = AWSProfilePresentation.rows(catalog: self.catalog)
                let current = rows.first { $0.id == id } ?? item
                let suggested = current.suggestedAdditionalName(rows: rows, occupiedNames: Set(self.catalog["localProfileNames"] as? [String] ?? []))
                self.install(current, suggestedName: suggested)
            }
        }
        if allows("aws.remove") && receiver {
            addMenuItem(scoped("Remove from This Mac…"), to: menu) { [weak self] in self?.remove(id: id, name: item.name, source: false) }
        }
        if canManageProfiles && item.hasLocalProfile {
            separate(menu)
            if !item.isInstalled {
                addMenuItem("Edit…", to: menu, enabled: editBlock == nil) { [weak self] in self?.manage(.editProfile(id, name: name)) }
                menu.items.last?.toolTip = editBlock
            }
            addMenuItem("Delete Profile…", to: menu, enabled: editBlock == nil) { [weak self] in self?.manage(.deleteProfile(id, name: name)) }
            menu.items.last?.toolTip = editBlock
        }
    }

    private func startSignIn(_ signIn: AWSSignInPresentation, restart: Bool) {
        guard !signIn.start.isEmpty else { return }
        var payload: [String: Any] = signIn.start
        if restart && signIn.canRestart { payload["restart"] = true }
        request("aws.signIn.start", payload)
    }

    private func disclosureKey(_ id: String) -> String { workstationIdentifier.isEmpty ? id : workstationIdentifier + "|" + id }
    private func isExpanded(_ signIn: AWSSignInPresentation) -> Bool { disclosureStore.isExpanded(disclosureKey(signIn.id)) }
    private func toggleDisclosure(_ id: String) {
        let key = disclosureKey(id)
        disclosureStore.setExpanded(key, !disclosureStore.isExpanded(key))
        rowsSignature = ""; render()
    }

    // One header per sign-in: its state, the time left, and the one button
    // that renews it. An SSO sign-in discloses its profiles; a console login
    // is its own single row.
    private func signInHeader(_ signIn: AWSSignInPresentation, members: [ProfileRowModel], expanded: Bool) -> NSView {
        let console = signIn.isSSO ? nil : members.first
        let provenance = console.map { scoped($0.presentation.authenticationText) }.flatMap { $0 == scoped("On This Mac") ? nil : $0 } ?? ""
        let identity = [console?.item.identitySummary ?? signIn.detail, provenance].filter { !$0.isEmpty }.joined(separator: " · ")
        // The disclosure below already says how many profiles there are.
        let summary = signIn.summary(profileCount: members.count, now: now, identity: identity, countInDetail: false)
        let name = console?.name ?? signIn.title
        let row = NSView(); row.identifier = .init("aws-session-row"); row.translatesAutoresizingMaskIntoConstraints = false
        // Every sign-in reads the same way, and the same way as a profile:
        // its name, what it is, then its state with the time left.
        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.identifier = .init("aws-session-name")
        let detail = NSTextField(labelWithString: signIn.kindLine(identity: identity))
        detail.font = .systemFont(ofSize: 12); detail.textColor = .secondaryLabelColor
        detail.identifier = .init("aws-session-kind")
        detail.toolTip = signIn.isSSO ? "IAM Identity Center sign-in" + ([signIn.portal, signIn.region].filter { !$0.isEmpty }.isEmpty ? "" : ": " + [signIn.portal, signIn.region].filter { !$0.isEmpty }.joined(separator: " · "))
            : signIn.kindLine(identity: identity)
        let state = NSTextField(labelWithString: summary.brief.isEmpty ? summary.status : summary.brief)
        state.font = .systemFont(ofSize: 12, weight: .medium)
        state.textColor = summary.needsAttention ? .systemOrange : .labelColor
        state.identifier = .init("aws-session-state")
        // A Sign In to All run that has not reached this sign-in says so,
        // in the footer popover's words, in place of a button that would
        // do nothing.
        let waitingNote = chainNote(signIn)
        if let waitingNote { state.stringValue = waitingNote; state.textColor = .secondaryLabelColor }
        // The full sentence, why an end time may be approximate, and that
        // access is checked without being asked.
        var explanation = [waitingNote == nil ? "" : "Sign In to All signs in to each one in turn. Cancel on the sign-in in progress stops the rest.", summary.detail]
        if signIn.state == "signedIn", signIn.expectedEnd != nil, signIn.endIsEstimate {
            explanation.append("This end time is an estimate. AWS does not report when a session ends, so TerminalDB times it from your last sign-in, using a session length of " + AWSSignInPresentation.length(signIn.duration) + "."
                + (isLocalWorkstation && signIn.canConfigure ? " If that is not what your AWS administrator set, change Session Length in the actions menu." : ""))
        }
        explanation.append(signIn.state == "signedOut" ? "TerminalDB checks each profile after you sign in." : Self.automaticCheckNote)
        state.toolTip = explanation.filter { !$0.isEmpty }.joined(separator: "\n\n")
        // The fourth line: the profile count that discloses the profiles, and
        // what needs attention while they are hidden.
        let needing = members.filter(\.needsAttention)
        var disclosure: NSButton?
        var notice = ""
        if signIn.isSSO, !members.isEmpty {
            let count = AWSSignInPresentation.profileCount(members.count)
            let value = NSButton(title: count, target: self, action: #selector(invokeAction(_:)))
            buttonActions[ObjectIdentifier(value)] = { [weak self] in self?.toggleDisclosure(signIn.id) }
            value.isBordered = false; value.font = .systemFont(ofSize: 12, weight: .medium)
            value.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
            value.imagePosition = .imageLeading; value.imageHugsTitle = true; value.contentTintColor = .secondaryLabelColor
            value.identifier = .init("aws-session-disclosure")
            value.setAccessibilityLabel((expanded ? "Hide " : "Show ") + count + " for " + name)
            value.toolTip = expanded ? "Hide profiles" : "Show profiles"
            disclosure = value
            if !expanded, !needing.isEmpty {
                notice = needing.count == 1 ? "1 profile needs attention" : "\(needing.count) profiles need attention"
            }
        } else if let console, console.needsAttention {
            notice = console.status.text
        }
        let attention = NSTextField(labelWithString: notice)
        attention.font = .systemFont(ofSize: 12); attention.textColor = .systemOrange
        attention.identifier = .init("aws-session-attention"); attention.isHidden = notice.isEmpty
        if let console, console.needsAttention { attention.toolTip = console.status.tooltip }
        for field in [title, state, detail, attention] {
            field.lineBreakMode = .byTruncatingTail; field.maximumNumberOfLines = 1; field.toolTip = field.toolTip ?? field.stringValue
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        // A long principal loses its end first, so the account number is
        // never cut through. The tooltip has the whole line.
        detail.lineBreakMode = .byTruncatingTail
        let menu = NSMenu(); menu.autoenablesItems = false; menu.delegate = self
        if isLocalWorkstation && signIn.canConfigure {
            let lengthItem = NSMenuItem(title: "Session Length", action: nil, keyEquivalent: "")
            let lengths = NSMenu(); lengths.autoenablesItems = false; lengths.delegate = self
            let automatic = signIn.durationSource == "custom" ? "Automatic: " + AWSSignInPresentation.length(AWSSignInPresentation.defaultDuration(kind: signIn.kind)) + " (AWS default)" : "Automatic: " + signIn.lengthDescription
            addMenuItem(automatic, to: lengths) { [weak self] in self?.configureSession(signIn.id, duration: nil) }
            lengths.items.last?.state = signIn.durationSource == "custom" ? .off : .on
            lengths.addItem(.separator())
            for choice in AWSSignInPresentation.lengthChoices {
                addMenuItem(AWSSignInPresentation.length(choice), to: lengths) { [weak self] in self?.configureSession(signIn.id, duration: choice) }
                lengths.items.last?.state = signIn.durationSource == "custom" && abs(signIn.duration - choice) < 1 ? .on : .off
            }
            // A length that matches no preset is listed as itself, so the
            // menu always shows what is in effect.
            if signIn.durationSource == "custom" && !signIn.hasPresetDuration {
                addMenuItem(signIn.lengthDescription, to: lengths) { [weak self] in self?.configureSession(signIn.id, duration: signIn.duration) }
                lengths.items.last?.state = .on
            }
            lengths.addItem(.separator())
            addMenuItem("Custom…", to: lengths) { [weak self] in self?.chooseCustomLength(signIn) }
            lengthItem.submenu = lengths; menu.addItem(lengthItem)
            let help = NSMenuItem(title: "Match the session length your AWS administrator set.", action: nil, keyEquivalent: "")
            help.isEnabled = false; menu.addItem(help)
        }
        if signIn.isSSO {
            if canManageProfiles {
                separate(menu)
                addMenuItem("Add Profiles…", to: menu, enabled: configWritable) { [weak self] in self?.manage(.addProfiles(signIn.id)) }
                if !configWritable { menu.items.last?.toolTip = configIssue }
                // A configuration that cannot be written also reports its
                // sign-ins as not editable. The items stay, disabled, so the
                // menu does not change shape.
                if signIn.editable || !configWritable {
                    addMenuItem("Edit Sign-In…", to: menu, enabled: editBlock == nil) { [weak self] in self?.manage(.editSignIn(signIn.id)) }
                    menu.items.last?.toolTip = editBlock
                    separate(menu)
                    addMenuItem("Remove Sign-In…", to: menu, enabled: editBlock == nil) { [weak self] in self?.manage(.deleteSignIn(signIn.id)) }
                    menu.items.last?.toolTip = editBlock
                }
            }
        } else if let console {
            separate(menu)
            addProfileMenuItems(console.item, name: console.name, source: console.source, to: menu)
        }
        let more = moreButton(menu, label: "Actions for " + name)
        more.identifier = .init("aws-session-actions")
        var actionView: NSView = NSView()
        switch summary.action {
        case .cancel:
            if isLocalWorkstation {
                let value = button("Cancel") { [weak self] in self?.cancelSignIn() }
                // Stays available while the status refreshes: a sign-in that
                // cannot be cancelled blocks everything else.
                value.isEnabled = canCancelSignIn; headerOffersCancel = true
                value.toolTip = "Stops waiting for this sign-in. Nothing else changes."
                value.setAccessibilityLabel("Cancel sign-in to " + name)
                value.identifier = .init("aws-session-primary"); actionView = value
            }
        case .signIn, .reauthenticate:
            let action = summary.action
            if waitingNote != nil {
                // Its turn comes by itself.
            } else if isLocalWorkstation {
                let value = button(action.title) { [weak self] in self?.startSignIn(signIn, restart: action == .reauthenticate) }
                value.isEnabled = value.isEnabled && !signInBusy && !signIn.start.isEmpty
                value.bezelColor = action == .signIn ? .controlAccentColor : nil
                value.toolTip = action == .signIn ? "Sign in with your browser."
                    : signIn.canRestart ? "Ends this session and signs in again with your browser, for a full-length session. Access already issued keeps working until it expires."
                    : "Signs in again with your browser."
                value.setAccessibilityLabel(action.title + " " + name)
                value.identifier = .init("aws-session-primary"); actionView = value
            } else if action == .signIn, localSignInHandler != nil,
                      let target = members.first(where: { $0.item.sourceCheck.state == "signInRequired" }) ?? members.first {
                let value = localSignInButton(target: target.item.id, label: "Sign in on This Mac for " + name)
                value.identifier = .init("aws-session-primary"); actionView = value
            }
        }
        let divider = NSBox(); divider.boxType = .separator
        let fourth: [NSView] = [disclosure, attention].compactMap { $0 }
        for child in [title, state, detail, actionView, more, divider] + fourth { child.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(child) }
        let hasFourth = disclosure != nil || !notice.isEmpty
        // Text runs to the button when there is one, and to the menu when not.
        let textEnd = actionView is NSButton ? title.trailingAnchor.constraint(equalTo: actionView.leadingAnchor, constant: -12)
            : title.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -8)
        var constraints = [
            // The first three lines match a profile row exactly, so names,
            // states and buttons line up down the whole list.
            row.heightAnchor.constraint(equalToConstant: hasFourth ? 102 : 74),
            more.trailingAnchor.constraint(equalTo: row.trailingAnchor), more.widthAnchor.constraint(equalToConstant: 28),
            more.heightAnchor.constraint(equalToConstant: 28), more.topAnchor.constraint(equalTo: row.topAnchor, constant: 23),
            actionView.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -6), actionView.widthAnchor.constraint(equalToConstant: profileActionWidth),
            actionView.heightAnchor.constraint(equalToConstant: 28), actionView.topAnchor.constraint(equalTo: row.topAnchor, constant: 23),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor), textEnd,
            title.topAnchor.constraint(equalTo: row.topAnchor, constant: 10), title.heightAnchor.constraint(equalToConstant: 18),
            detail.leadingAnchor.constraint(equalTo: row.leadingAnchor), detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3), detail.heightAnchor.constraint(equalToConstant: 16),
            state.leadingAnchor.constraint(equalTo: row.leadingAnchor), state.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            state.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 3), state.heightAnchor.constraint(equalToConstant: 16),
            divider.leadingAnchor.constraint(equalTo: row.leadingAnchor), divider.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: row.bottomAnchor), divider.heightAnchor.constraint(equalToConstant: 1),
            attention.heightAnchor.constraint(equalToConstant: 16), attention.topAnchor.constraint(equalTo: state.bottomAnchor, constant: 8),
            attention.trailingAnchor.constraint(lessThanOrEqualTo: title.trailingAnchor)
        ]
        if let disclosure {
            disclosure.setContentHuggingPriority(.required, for: .horizontal)
            constraints += [disclosure.leadingAnchor.constraint(equalTo: row.leadingAnchor), disclosure.heightAnchor.constraint(equalToConstant: 20),
                            disclosure.centerYAnchor.constraint(equalTo: attention.centerYAnchor),
                            attention.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor, constant: 10)]
        } else {
            constraints.append(attention.leadingAnchor.constraint(equalTo: row.leadingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    private func groupHeading(_ text: String) -> NSView {
        let row = NSView(); row.identifier = .init("aws-group-heading"); row.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: text.uppercased())
        title.font = .systemFont(ofSize: 11, weight: .semibold); title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(title)
        NSLayoutConstraint.activate([row.heightAnchor.constraint(equalToConstant: 34),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor), title.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            title.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6)])
        return row
    }

    // One column for every row's button, so they line up. Its width is the
    // widest title the column can show, measured in the system's own font,
    // and never less than the designed width. A fixed number would truncate
    // "Reauthenticate" on a system whose font is wider.
    private var profileActionWidth: CGFloat {
        let recovers: Bool = profileRows.contains(where: recoversNativeSource)
        var width: CGFloat = embedded ? (recovers ? 144 : 132) : 140
        var titles: [String] = ["Sign In", "Reauthenticate", "Cancel", "Sign In Again", "Sync Now", "Review…", "Sign In Here…"]
        titles.append(scoped("Use on This Mac"))
        titles.append(scoped("Use on This Mac") + "…")
        if recovers { titles.append("Use Shared Access…") }
        for title in titles { width = max(width, titleWidth(title)) }
        return min(width, 260)
    }

    private func addListRow(_ row: NSView) {
        list.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor, constant: -12).isActive = true
    }

    private func renderProfiles() {
        profileRows = AWSProfilePresentation.rows(catalog: catalog)
        signInRows = AWSSignInPresentation.signIns(catalog: catalog)
        let signIns = signInRows ?? []
        let sources = Set(catalog["sources"] as? [String] ?? [])
        let states = catalog["sourceStatus"] as? [String: String] ?? [:]
        var signingIn = Set(catalog["signInProfiles"] as? [String] ?? [])
        if let selected = catalog["signInProfile"] as? String, !selected.isEmpty { signingIn.insert(selected) }
        if profileRows.isEmpty && signIns.isEmpty {
            if snapshotStale {
                let waiting = snapshotState == "loading" ? "Loading AWS profiles…" : hostIsConnected
                    ? (snapshotState == "unavailable" ? "AWS profiles are unavailable on " + workstationName + "." : "Updating AWS profiles on " + workstationName + "…")
                    : "Reconnect " + workstationName + " to update its AWS profiles."
                addRow(NSStackView(views: [label(snapshotMessage ?? waiting)]))
                return
            }
            if !isLocalWorkstation {
                addRow(NSStackView(views: [label("No AWS profiles are available on " + workstationName + ". Configure AWS on that Mac to see its profiles here.")]))
                return
            }
            if canManageProfiles { addRow(emptyState()); return }
            if embedded {
                addRow(NSStackView(views: [label("No AWS profiles on This Mac."), label("Profiles in your AWS CLI configuration appear here automatically. Use Sharing to receive access from an approved Mac.")]))
                return
            }
            addRow(sharingSetupRow("Receive AWS access from another Mac in Sharing. Profiles you already use with the AWS CLI appear here automatically.", buttonTitle: "Set Up Sharing"))
            return
        }
        // One row per configured name: two profiles for the same account and
        // role are both listed, and the counts match the configuration.
        func models(_ item: AWSProfilePresentation, _ signIn: AWSSignInPresentation?) -> [ProfileRowModel] {
            let base = rowModel(item, signIn: signIn, sources: sources, states: states, signingIn: signingIn)
            let names = item.configuredNames
            return names.map { name in
                var value = base; value.name = name; value.otherNames = names.filter { $0 != name }
                return value
            }
        }
        // A receiver runs on access from another Mac, so it never belongs to
        // this Mac's browser sign-in even when it names the same SSO session.
        func signInFor(_ item: AWSProfilePresentation) -> AWSSignInPresentation? {
            guard !(item.isInstalled && !sources.contains(item.id)) else { return nil }
            return signIns.first { $0.profileIDs.contains(item.id) }
        }
        var claimed = Set<String>(), headers = 0
        for signIn in signIns {
            let members = profileRows.filter { signInFor($0)?.id == signIn.id }.flatMap { models($0, signIn) }
            // A console login whose profile runs on received access is listed
            // with the other profiles instead.
            if !signIn.isSSO && members.isEmpty { continue }
            claimed.formUnion(members.map(\.item.id)); headers += 1
            let expanded = signIn.isSSO && isExpanded(signIn)
            addListRow(signInHeader(signIn, members: members, expanded: expanded))
            // A console login's header stands for its first name. Any other
            // name for the same login is listed under it.
            for (index, member) in members.enumerated() where signIn.isSSO ? expanded : (index > 0 || !member.actions.isEmpty) {
                addListRow(profileRow(member, grouped: true))
            }
        }
        let others = profileRows.filter { !claimed.contains($0.id) }
        if !others.isEmpty && headers > 0 { addListRow(groupHeading(isLocalWorkstation ? "Other profiles" : "Other profiles on " + workstationName)) }
        for item in others { for value in models(item, nil) { addListRow(profileRow(value, grouped: false)) } }
        // Sharing comes after the sign-ins and profiles, so nothing stands
        // between Sign In to All and the sign-ins it acts on.
        if isLocalWorkstation && !sources.isEmpty && (peerState["awsPeers"] as? [String] ?? []).isEmpty && (!embedded || agent.connected) {
            let setup = sharingSetupRow("Choose which Macs receive the profiles you share.", buttonTitle: "Choose Macs")
            setup.identifier = .init("aws-sharing-setup"); addRow(setup)
        }
        let caption: String
        if !isLocalWorkstation {
            caption = remoteRequiresControl ? "Take Control to manage profiles on " + workstationName + ". Sign-in opens on This Mac."
                : "Profiles run on " + workstationName + ". Browser sign-in opens on This Mac."
        } else if signIns.contains(where: { $0.isSSO && $0.endIsEstimate }) {
            // Short enough for one line at the narrowest width. The state
            // line's tooltip gives the full reason.
            caption = "Times marked “about” are measured from your last sign-in."
        } else if signInRows != nil {
            caption = ""
        } else {
            caption = "Managed access renews automatically when connected."
        }
        listNote.stringValue = caption
    }

    // One line for a healthy profile: its name, its account and role, and its
    // status at the right. A profile with something to do or to fix gets a
    // second line for the message and its button.
    private func profileRow(_ model: ProfileRowModel, grouped: Bool) -> NSView {
        let item = model.item, presentation = model.presentation
        let title = NSTextField(labelWithString: model.name)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.identifier = .init("aws-profile-name"); title.setAccessibilityIdentifier("aws-profile-name")
        // Sharing from this Mac is a small marker at the right. Any other
        // origin (the Mac that provides it) stays with the account and role.
        let context = scoped(presentation.authenticationText)
        let sharedHere = context == scoped("Shared from This Mac")
        let provenance = context == scoped("On This Mac") || sharedHere ? "" : context
        let identity = NSTextField(labelWithString: [item.identitySummary, provenance].filter { !$0.isEmpty }.joined(separator: " · "))
        identity.identifier = .init("aws-profile-identity")
        let marker = NSTextField(labelWithString: sharedHere ? context : "")
        marker.identifier = .init("aws-profile-marker"); marker.isHidden = !sharedHere
        let state = NSTextField(labelWithString: model.status.text)
        state.identifier = .init("aws-profile-state"); state.setAccessibilityIdentifier("aws-profile-state")
        for field in [title, identity, marker, state] {
            field.lineBreakMode = .byTruncatingTail; field.maximumNumberOfLines = 1
            field.toolTip = field.stringValue
        }
        // The role loses its end first. The account number is never cut through.
        identity.lineBreakMode = .byTruncatingTail
        identity.font = .systemFont(ofSize: 12); identity.textColor = .secondaryLabelColor
        marker.font = .systemFont(ofSize: 11); marker.textColor = .tertiaryLabelColor
        let ready = model.status.text.hasPrefix("Ready") && !model.status.attention
        state.font = .systemFont(ofSize: 12, weight: ready ? .medium : .regular)
        state.textColor = model.status.attention ? .systemOrange : (ready ? .labelColor : .secondaryLabelColor)
        identity.toolTip = identity.stringValue + "\n" + presentation.authenticationTooltip
        marker.toolTip = presentation.authenticationTooltip
        title.toolTip = [model.name, identity.stringValue, marker.stringValue].filter { !$0.isEmpty }.joined(separator: "\n")
        if !model.otherNames.isEmpty {
            title.toolTip = (title.toolTip ?? "") + "\nUses the same account and role as " + model.otherNames.joined(separator: ", ") + ". Status and sharing apply to all of them. Edit and Delete act on this name only."
        }
        state.toolTip = model.status.tooltip
        var primary = model.actions.lazy.compactMap { self.profileButton($0, item: item) }.first
        if primary == nil, !grouped, offersCheck(item, presentation: presentation, source: model.source, signIn: nil) {
            let check = button("Check Access") { [weak self] in self?.checkAccess(item, source: model.source) }
            check.setAccessibilityLabel("Check access for " + model.name)
            check.toolTip = "Asks AWS whether this profile works now. This does not open a browser."
            primary = check
        }
        primary?.identifier = .init("aws-profile-primary"); primary?.controlSize = .small
        let menu = NSMenu(); menu.autoenablesItems = false; menu.delegate = self
        addProfileMenuItems(item, name: model.name, source: model.source, to: menu)
        let more = moreButton(menu, label: "Actions for " + model.name)
        more.identifier = .init("aws-profile-actions")
        let row = NSView(); row.identifier = .init("aws-profile-row"); row.translatesAutoresizingMaskIntoConstraints = false
        // One spoken label carries everything the row shows.
        let spoken = [model.name, item.descriptor.accountID.isEmpty ? "" : "account " + item.descriptor.accountID,
                      item.descriptor.kind == "sso" && !item.descriptor.roleName.isEmpty ? "role " + item.descriptor.roleName : "",
                      provenance, marker.stringValue, model.status.text].filter { !$0.isEmpty }.joined(separator: ", ")
        row.setAccessibilityElement(true); row.setAccessibilityRole(.group); row.setAccessibilityLabel(spoken)
        title.setAccessibilityLabel(spoken)
        let divider = NSBox(); divider.boxType = .separator
        let twoLines = primary != nil || model.status.attention
        let indent: CGFloat = grouped ? 16 : 0
        var children: [NSView] = [title, identity, marker, state, more, divider]
        if let primary { children.append(primary) }
        for child in children { child.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(child) }
        // The account and role give way first, in their middle. The name
        // gives way last. The status is never cut on a one-line row. Every
        // priority is below the window's own, so no row can widen the window.
        title.setContentCompressionResistancePriority(.init(480), for: .horizontal); title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        identity.setContentCompressionResistancePriority(.init(100), for: .horizontal); identity.setContentHuggingPriority(.init(1), for: .horizontal)
        marker.setContentCompressionResistancePriority(.init(490), for: .horizontal); marker.setContentHuggingPriority(.required, for: .horizontal)
        state.setContentCompressionResistancePriority(twoLines ? .defaultLow : .init(495), for: .horizontal)
        state.setContentHuggingPriority(twoLines ? .init(1) : .required, for: .horizontal)
        // Room for a whole twelve-digit account number before the name
        // takes the rest: the account is never cut through.
        let digits: CGFloat = NSString(string: "000000000000").size(withAttributes: [.font: identity.font ?? NSFont.systemFont(ofSize: 12)]).width.rounded(.up) + 6
        let accountRoom: CGFloat = min(max(72, digits), identity.intrinsicContentSize.width)
        let floor = identity.widthAnchor.constraint(greaterThanOrEqualToConstant: accountRoom); floor.priority = .init(485)
        var constraints = [
            row.heightAnchor.constraint(equalToConstant: twoLines ? 62 : 34), floor,
            more.trailingAnchor.constraint(equalTo: row.trailingAnchor), more.widthAnchor.constraint(equalToConstant: 28),
            more.heightAnchor.constraint(equalToConstant: 28), more.centerYAnchor.constraint(equalTo: row.topAnchor, constant: 17),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: indent),
            title.centerYAnchor.constraint(equalTo: row.topAnchor, constant: 17),
            identity.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8), identity.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            marker.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            divider.leadingAnchor.constraint(equalTo: title.leadingAnchor), divider.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: row.bottomAnchor), divider.heightAnchor.constraint(equalToConstant: 1)
        ]
        var lineEnd: NSLayoutXAxisAnchor = identity.trailingAnchor
        if sharedHere { constraints.append(marker.leadingAnchor.constraint(equalTo: identity.trailingAnchor, constant: 10)); lineEnd = marker.trailingAnchor }
        else { constraints += [marker.leadingAnchor.constraint(equalTo: identity.trailingAnchor), marker.widthAnchor.constraint(equalToConstant: 0)] }
        if twoLines {
            constraints += [
                more.leadingAnchor.constraint(equalTo: lineEnd, constant: 8),
                state.leadingAnchor.constraint(equalTo: title.leadingAnchor), state.centerYAnchor.constraint(equalTo: row.topAnchor, constant: 44),
                state.trailingAnchor.constraint(equalTo: primary?.leadingAnchor ?? more.leadingAnchor, constant: primary == nil ? -8 : -12)
            ]
            if let primary {
                constraints += [primary.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -6), primary.widthAnchor.constraint(equalToConstant: profileActionWidth),
                                primary.centerYAnchor.constraint(equalTo: state.centerYAnchor)]
            }
        } else {
            constraints += [state.leadingAnchor.constraint(equalTo: lineEnd, constant: 10), state.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
                            more.leadingAnchor.constraint(equalTo: state.trailingAnchor, constant: 8)]
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    // The exact length an AWS administrator set, when no preset matches it.
    private func chooseCustomLength(_ signIn: AWSSignInPresentation) {
        guard allows("aws.session.configure"), !pending else { return }
        if let customLengthForTesting { customLengthForTesting(signIn.id, signIn.duration); return }
        guard let ownerWindow else { return }
        let sheet = AWSSessionLengthSheet(title: signIn.title, duration: signIn.duration)
        lengthSheet = sheet
        sheet.alert.beginSheetModal(for: ownerWindow) { [weak self] response in
            guard let self else { return }
            self.lengthSheet = nil
            guard response == .alertFirstButtonReturn else { return }
            if let error = self.applyCustomLength(signIn.id, text: sheet.field.stringValue, unit: sheet.units.indexOfSelectedItem) {
                self.actionError = error; self.status.stringValue = error
            }
        }
    }

    /// Sends a typed session length. Returns what to fix when it is not valid.
    @discardableResult
    private func applyCustomLength(_ id: String, text: String, unit: Int) -> String? {
        let entry = AWSSignInPresentation.customDuration(text, unit: unit)
        guard let seconds = entry.seconds else { return entry.error ?? "Enter a session length." }
        configureSession(id, duration: seconds)
        return nil
    }

    private func configureSession(_ id: String, duration: Double?) {
        var payload: [String: Any] = ["ssoSessionId": id]
        if let duration { payload["duration"] = duration }
        request("aws.session.configure", payload)
    }

    private func addMenuItem(_ title: String, to menu: NSMenu, enabled: Bool = true, action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(invokeMenuAction(_:)), keyEquivalent: "")
        let id = UUID().uuidString; item.representedObject = id; item.target = self; actions[id] = action
        item.isEnabled = enabled && !pending && canMutate
        menu.addItem(item)
    }
    @objc private func showActions(_ sender: NSButton) { sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender) }
    public func menuWillOpen(_ menu: NSMenu) { trackingMenu = true }
    public func menuDidClose(_ menu: NSMenu) { trackingMenu = false; DispatchQueue.main.async { [weak self] in self?.render() } }
    @objc private func invokeMenuAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }; actions[id]?()
    }

    /// An explicit user action always authenticates on the viewing Mac.
    /// The execution client's target, controller generation and catalog stay intact.
    @objc(beginLocalSignIn:)
    public func beginLocalSignIn(_ profile: NSDictionary) {
        guard active, embedded, !localAuthStarting, !localAuthCancelable, !localAuthMonitoring,
              let data = try? JSONSerialization.data(withJSONObject: profile), data.count <= 16_384,
              let descriptor = try? JSONDecoder().decode(AWSProfileDescriptor.self, from: data),
              (try? descriptor.validate()) != nil else { return }
        localAuthProfileID = descriptor.id; localAuthAttempt = nil; localAuthStarting = true; localAuthObserved = false; localAuthMonitoring = true
        localAuthSubmittedAt = 0; localAuthWasSubmitted = false; localAuthUncertain = false; localAuthStatusPending = false
        localAuthGeneration += 1; Self.localSignInToResume = descriptor.id; Self.localSignInAttemptToResume = nil; Self.localSignInUncertainToResume = false; Self.localSignInAcknowledgedAt = nil
        let attempt = localAuthGeneration
        localAuthSection.isHidden = false; localAuthCancel.isHidden = true
        localAuthBanner.stringValue = "Starting sign-in on This Mac. Access updates only through your approved sharing settings."
        let generation = lifecycle
        var payload: [String: Any] = ["profileId": descriptor.id]
        if descriptor.kind == "sso" { payload["descriptor"] = profile }
        connectLocalAuth { [weak self] in
            guard let self, self.active, self.lifecycle == generation, self.localAuthGeneration == attempt else { return }
            self.localAuthWasSubmitted = true
            self.sendLocalAuth("aws.signIn.start", payload: payload as NSDictionary) { [weak self] result in
                guard let self, self.active, self.lifecycle == generation, self.localAuthGeneration == attempt else { return }
                self.localAuthStarting = false
                if result["uncertain"] as? Bool == true {
                    self.localAuthUncertain = true; Self.localSignInUncertainToResume = true
                    self.localAuthSubmittedAt = Date().timeIntervalSince1970
                    self.localAuthCancelable = false; self.localAuthCancel.isHidden = true
                    self.localAuthBanner.stringValue = "The sign-in request on This Mac was not acknowledged. It may have started; TerminalDB will not repeat it. Checking local status…"
                    self.refreshLocalAuth()
                } else if let error = result["error"] as? String {
                    self.localAuthCancelable = false; self.localAuthMonitoring = false; self.localAuthCancel.isHidden = true
                    self.localAuthBanner.stringValue = error
                    if Self.localSignInToResume == self.localAuthProfileID { Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil }
                } else {
                    self.localAuthSubmittedAt = Date().timeIntervalSince1970
                    self.localAuthAttempt = (result["signInAttempt"] as? String).flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
                    Self.localSignInAttemptToResume = self.localAuthAttempt
                    Self.localSignInAcknowledgedAt = self.localAuthAttempt == nil ? nil : self.localAuthSubmittedAt
                    self.localAuthCancelable = self.localAuthAttempt != nil; self.localAuthCancel.isHidden = !self.localAuthCancelable
                    self.localAuthBanner.stringValue = "Complete sign-in in your browser on This Mac. Access updates approved Macs when connected; sharing must be enabled on both Macs."
                    self.refreshLocalAuth()
                }
            }
        }
    }

    private func connectLocalAuth(_ completion: @escaping () -> Void) {
        guard active else { return }
        if localAuthRequestForTesting != nil { completion(); return }
        if localAuthClient == nil { localAuthClient = TDBSessionClient() }
        guard let localAuthClient, localAuthClient.workstationID.isEmpty else { return }
        if localAuthClient.connected { completion(); return }
        let generation = lifecycle
        localAuthClient.connect { [weak self] _ in
            guard let self, self.active, self.lifecycle == generation else { return }
            completion()
        }
    }

    private func sendLocalAuth(_ operation: String, payload: NSDictionary, completion: @escaping (NSDictionary) -> Void) {
        guard ["aws.signIn.start", "aws.signIn.cancel", "aws.status"].contains(operation) else { return }
        if let localAuthRequestForTesting { localAuthRequestForTesting(operation, payload, completion); return }
        guard let localAuthClient, localAuthClient.workstationID.isEmpty, localAuthClient.connected else {
            completion(["error": "Reconnect this Mac’s background service to finish sign-in."]); return
        }
        localAuthClient.request(operation, payload: payload, completion: completion)
    }

    private func refreshLocalAuth() {
        guard active, localAuthMonitoring, localAuthProfileID != nil, !localAuthStatusPending,
              localAuthRequestForTesting != nil || localAuthClient?.connected == true else { return }
        localAuthStatusPending = true
        let generation = lifecycle, attempt = localAuthGeneration
        sendLocalAuth("aws.status", payload: [:]) { [weak self] result in
            guard let self, self.active, self.lifecycle == generation, self.localAuthGeneration == attempt else { return }
            self.localAuthStatusPending = false
            self.applyLocalAuthStatus(result)
        }
    }

    private func applyLocalAuthStatus(_ snapshot: NSDictionary) {
        guard localAuthMonitoring, let profileID = localAuthProfileID else { return }
        if snapshot["error"] != nil || snapshot["state"] as? String == "unavailable" {
            if localAuthUncertain {
                localAuthBanner.stringValue = "The sign-in request on This Mac is uncertain. Its status is unavailable; TerminalDB will not repeat it."
                localAuthCancel.isHidden = true
                return
            }
            localAuthBanner.stringValue = "Sign-in status on This Mac is unavailable. Reopen Accounts after reconnecting this Mac’s background service."
            localAuthCancel.isHidden = true
            return
        }
        guard snapshot["state"] as? String == "ready", snapshot["stale"] as? Bool != true,
              let local = snapshot["catalog"] as? [String: Any] else { return }
        let signing = local["signInProfile"] as? String ?? ""
        if localAuthUncertain {
            localAuthCancelable = false; localAuthCancel.isHidden = true
            if !signing.isEmpty {
                localAuthBanner.stringValue = "An AWS sign-in is running on This Mac. The earlier request was not acknowledged, so this view cannot cancel or claim that attempt. TerminalDB will not repeat it."
            } else {
                localAuthBanner.stringValue = "The earlier sign-in request on This Mac is still unconfirmed. No sign-in appears in the latest cached status, but the request may still be pending. TerminalDB will not repeat it."
            }
            return
        }
        if signing == profileID {
            let currentAttempt = local["signInAttempt"] as? String
            if let expected = localAuthAttempt, currentAttempt != expected {
                localAuthCancelable = false; localAuthMonitoring = false; localAuthCancel.isHidden = true
                localAuthBanner.stringValue = "Another sign-in for this profile is running on This Mac. This view does not cancel that attempt."
                return
            }
            localAuthObserved = true; localAuthCancelable = localAuthAttempt != nil
            localAuthBanner.stringValue = "Complete sign-in in your browser on This Mac. Access updates approved Macs when connected; sharing must be enabled on both Macs."
        } else if !signing.isEmpty {
            localAuthCancelable = false; localAuthMonitoring = false
            if Self.localSignInToResume == profileID && Self.localSignInAttemptToResume == localAuthAttempt { Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil }
            localAuthBanner.stringValue = "Another AWS sign-in is open on This Mac. This view does not cancel that sign-in."
        } else if !localAuthStarting && (localAuthObserved || (localAuthSubmittedAt > 0 && ((snapshot["updatedAt"] as? Double).map { $0.isFinite && $0 >= localAuthSubmittedAt } ?? false))) {
            localAuthCancelable = false; localAuthMonitoring = false
            if Self.localSignInToResume == profileID && Self.localSignInAttemptToResume == localAuthAttempt { Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil }
            let phase = local["phase"] as? String ?? ""
            if phase.localizedCaseInsensitiveContains("cancel") {
                localAuthBanner.stringValue = "Sign-in on This Mac was canceled. The execution Mac’s profiles are unchanged."
            } else if phase.localizedCaseInsensitiveContains("fail") || phase.localizedCaseInsensitiveContains("could not") || phase.localizedCaseInsensitiveContains("did not finish") || phase.localizedCaseInsensitiveContains("still needs sign-in") || phase.localizedCaseInsensitiveContains("but") {
                localAuthBanner.stringValue = "Sign-in on This Mac needs attention. Open AWS Access on This Mac to review it."
            } else if !localAuthWasSubmitted && !localAuthObserved {
                localAuthBanner.stringValue = "The sign-in on This Mac is no longer running. Review access on This Mac before relying on renewal."
            } else {
                localAuthBanner.stringValue = "Sign-in on This Mac finished. Access updates approved Macs when connected and sharing is enabled on both Macs."
            }
        }
        localAuthCancel.isHidden = !localAuthCancelable
    }

    @objc private func cancelLocalSignIn() {
        guard active, localAuthCancelable, let profileID = localAuthProfileID, let authAttempt = localAuthAttempt else { return }
        let generation = lifecycle, attempt = localAuthGeneration
        sendLocalAuth("aws.signIn.cancel", payload: ["profileId": profileID, "signInAttempt": authAttempt]) { [weak self] result in
            guard let self, self.active, self.lifecycle == generation, self.localAuthGeneration == attempt else { return }
            if result["error"] != nil { self.localAuthBanner.stringValue = "Sign-in on This Mac could not be canceled. Check its current browser sign-in." }
            else {
                self.localAuthCancelable = false; self.localAuthMonitoring = false; self.localAuthStatusPending = false; self.localAuthCancel.isHidden = true
                self.localAuthGeneration += 1
                if Self.localSignInToResume == self.localAuthProfileID { Self.localSignInToResume = nil; Self.localSignInAttemptToResume = nil }
                self.localAuthBanner.stringValue = "Sign-in on This Mac is no longer running."
            }
        }
    }

    @objc private func showLocalSharing() {
        // Opening a manager is explicit; it does not approve a peer or profile.
        Self.present()
        Self.current?.openSharing()
    }

    private func requestLocalSignIn(_ id: String) {
        guard embedded, !isLocalWorkstation, clientMatchesWorkstation, !snapshotStale, !pending,
              let item = AWSProfilePresentation.rows(catalog: catalog).first(where: { $0.id == id }) else { return }
        let receiver = item.isInstalled && !(catalog["sources"] as? [String] ?? []).contains(id)
        // A sign-in the execution Mac reports as ended needs one as much as a
        // profile whose own check asked for it.
        let ended = !receiver && (AWSSignInPresentation.signIns(catalog: catalog)?.first { $0.profileIDs.contains(id) }?.needsSignIn(now: now) ?? false)
        guard !recoversNativeSource(item), (!receiver && (item.sourceCheck.state == "signInRequired" || ended)) || (receiver && item.usableExpiration() == nil),
              let data = try? JSONEncoder().encode(item.descriptor),
              let profile = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else { return }
        localSignInHandler?(profile)
    }

    @objc private func showHelp() {
        let alert = NSAlert(); alert.messageText = "Shared AWS Access"
        alert.informativeText = "Only selected profiles are shared with explicitly approved Macs. Browser sign-ins remain on their original Mac; each receiver keeps temporary access until AWS’s expiry.\n\nOne SSO sign-in renews all profiles using that same session on This Mac. Only profiles you choose are shared.\n\nYou can sign in on any Mac. Profiles shared while away arrive automatically after LAN or VPN reconnects. Disabling sharing stops future transfers; revoke access in AWS when immediate termination is required. Claude sharing is configured separately."
        alert.addButton(withTitle: "Done"); if let ownerWindow { alert.beginSheetModal(for: ownerWindow) }
    }
    private func canInstallImmediately(_ item: AWSProfilePresentation, suggestedName: String? = nil) -> Bool {
        let occupied = Set(catalog["localProfileNames"] as? [String] ?? [])
        let suggested = suggestedName ?? item.suggestedName(rows: profileRows, occupiedNames: occupied)
        return !recoversNativeSource(item) && suggestedName == nil && !item.hasLocalProfile && !item.isInstalled && suggested == item.descriptor.name && !occupied.contains(suggested)
    }
    private func install(_ item: AWSProfilePresentation, suggestedName: String? = nil) {
        guard allows("aws.use") else { return }
        let sourceRecovery = recoversNativeSource(item)
        let name = item.name, suggested = suggestedName ?? item.suggestedName(rows: profileRows, occupiedNames: Set(catalog["localProfileNames"] as? [String] ?? []))
        if canInstallImmediately(item, suggestedName: suggestedName) {
            request("aws.use", ["profileId": item.id, "targetName": suggested, "replaceSource": false])
            return
        }
        if let confirmInstallForTesting { confirmInstallForTesting(item.id, suggested); return }
        let alert = NSAlert()
        alert.messageText = sourceRecovery ? "Use shared AWS access on " + workstationName + "?" : "Use \(name) on " + workstationName + "?"
        let context: String
        if sourceRecovery {
            let providers = item.incomingSourceNames.isEmpty ? "an approved Mac" : item.incomingSourceNames.joined(separator: ", ")
            context = "Use access from " + providers + " for " + name + ". TerminalDB backs up the current settings and stops renewing this profile’s original sign-in. Other AWS profiles stay unchanged."
        } else if suggestedName != nil {
            context = "Add another name for this AWS access. Existing names stay available."
        } else if item.hasLocalProfile {
            context = "TerminalDB will back up this profile’s settings and use shared access from your approved Macs. Choose a new name to keep the original profile separate."
        } else if suggested != item.descriptor.name {
            context = "A different profile already uses that name. Use the suggested name to keep both."
        } else {
            context = "This profile will use shared access from your approved Macs."
        }
        alert.informativeText = context + "\n\nUse this name with --profile in AWS commands."
        let field = NSTextField(string: suggested); field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        field.setAccessibilityLabel("AWS profile name on " + workstationName); alert.accessoryView = field
        alert.addButton(withTitle: "Use Profile"); alert.addButton(withTitle: "Cancel")
        guard let ownerWindow else { return }
        alert.beginSheetModal(for: ownerWindow) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.confirmInstallation(item.id, targetName: field.stringValue, stopSource: sourceRecovery)
        }
    }

    private func confirmInstallation(_ id: String, targetName: String, stopSource: Bool) {
        guard let item = AWSProfilePresentation.rows(catalog: catalog).first(where: { $0.id == id }) else { return }
        if stopSource && !recoversNativeSource(item) {
            actionError = "Shared access changed. Review this profile again before switching it."; status.stringValue = actionError ?? ""; return
        }
        var payload: [String: Any] = ["profileId": id, "targetName": targetName,
            "replaceSource": stopSource || item.localNames.contains(targetName)]
        if stopSource { payload["stopSource"] = true }
        request("aws.use", payload)
    }

    private func remove(id: String, name: String, source: Bool) {
        guard allows("aws.remove") else { return }
        if let confirmRemoveForTesting { confirmRemoveForTesting(id, source); return }
        let alert = NSAlert()
        alert.messageText = source ? "Stop sharing \(name) from " + workstationName + "?" : "Remove \(name) from TerminalDB on " + workstationName + "?"
        alert.informativeText = scoped("This stops sharing this AWS access from This Mac and removes the profile names TerminalDB added for it. Their original settings are restored when safe. Other AWS profiles stay unchanged. Temporary credentials already copied to other Macs remain valid until AWS expires or revokes them.")
        alert.addButton(withTitle: source ? "Stop Sharing" : "Remove Profile"); alert.addButton(withTitle: "Cancel")
        guard let ownerWindow else { return }
        alert.beginSheetModal(for: ownerWindow) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.request("aws.remove", ["profileId": id]) }
        }
    }

    private func request(_ operation: String, _ payload: [String: Any]) {
        guard allows(operation) else { return }
        if let requestForTesting { requestForTesting(operation, payload); return }
        guard !pending else { return }; pending = true; rowsSignature = ""; actionError = nil; render()
        if operation == "aws.signIn.start" {
            status.stringValue = payload["restart"] as? Bool == true ? "Ending the current AWS session, then opening your browser…" : "Starting AWS sign-in in your browser on This Mac…"
        } else { status.stringValue = operation == "aws.session.configure" ? "Saving session length…" : "Updating AWS access…" }
        let generation = lifecycle
        host.request(operation, payload: payload as NSDictionary) { [weak self] result in
            guard let self, self.lifecycle == generation, self.clientMatchesWorkstation else { return }; self.pending = false; self.rowsSignature = ""
            self.applyActionResult(operation, result: result)
            // A refused start does not hold up the rest of a Sign In to All run.
            if operation == "aws.signIn.start", self.chainRuns, !self.chain.currentID.isEmpty, result["error"] != nil || result["accepted"] as? Bool == false { self.chain.skipCurrent() }
            self.render()
            if self.isLocalWorkstation && self.agent.connected && !["aws.check", "aws.refresh", "aws.session.configure", "aws.signIn.start"].contains(operation) { self.agent.request("aws.sync.now", payload: [:]) { _ in } }
            self.refresh()
        }
    }
    // The editor's operations take the panel's path: the same permission
    // check, one request at a time, and the testing hook. A request is never
    // refused because the status is being refreshed or another request is
    // finishing. It waits its turn, briefly, and is sent in order.
    private func send(_ operation: String, _ payload: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        // Cancelling a sign-in and listing accounts change nothing here, so
        // they do not wait at all. A dropped cancel would leave a sign-in
        // that blocks every edit.
        if isLocalWorkstation && ["aws.signIn.cancel", "aws.sso.directory"].contains(operation) {
            guard hostIsConnected, clientMatchesWorkstation else {
                completion(["error": "Reconnect this Mac’s background service, then try again."]); return
            }
            if let requestForTesting { requestForTesting(operation, payload); completion(replyForTesting?(operation, payload) ?? [:]); return }
            let generation = lifecycle
            host.request(operation, payload: payload as NSDictionary) { [weak self] result in
                guard let self, self.lifecycle == generation, self.clientMatchesWorkstation else {
                    completion(["error": "AWS Access closed before this finished."]); return
                }
                completion(result as? [String: Any] ?? [:])
            }
            return
        }
        guard permits(operation) else { completion(["error": refusal]); return }
        queued.append(.init(operation: operation, payload: payload, deadline: Date().addingTimeInterval(Self.queueWait), completion: completion))
        drainQueue()
    }

    private var refusal: String {
        hostIsConnected ? "AWS access on " + workstationName + " cannot be changed from here." : "Reconnect " + (isLocalWorkstation ? "this Mac’s background service" : workstationName) + ", then try again."
    }

    private func failQueued(_ message: String) {
        let waiting = queued; queued.removeAll(); queueTimer?.invalidate(); queueTimer = nil
        for item in waiting { item.completion(["error": message]) }
    }

    // Sends what is waiting, oldest first, while the status is fresh and no
    // request is in flight. Otherwise asks for a fresh status at once and
    // looks again shortly, giving up on a request after its bounded wait.
    private func drainQueue(at time: Date = Date()) {
        while let next = queued.first {
            guard permits(next.operation) else { failQueued(refusal); return }
            if time >= next.deadline {
                queued.removeFirst()
                next.completion(["error": "AWS status on " + workstationName + " did not update in time, so nothing was changed. Try again in a moment."])
                continue
            }
            if snapshotStale || pending { break }
            queued.removeFirst()
            dispatch(next)
        }
        if queued.isEmpty { queueTimer?.invalidate(); queueTimer = nil; return }
        if snapshotStale { refresh() }
        if queueTimer == nil && active {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.drainQueue() }
            RunLoop.main.add(timer, forMode: .common); queueTimer = timer
        }
    }

    private func dispatch(_ item: QueuedRequest) {
        let operation = item.operation, payload = item.payload
        let finish: ([String: Any]) -> Void = { [weak self] result in
            self?.keepDisclosure(operation, payload: payload, result: result)
            item.completion(result)
        }
        if let requestForTesting { requestForTesting(operation, payload); finish(replyForTesting?(operation, payload) ?? [:]); return }
        pending = true; rowsSignature = ""; actionError = nil; render()
        let generation = lifecycle
        host.request(operation, payload: payload as NSDictionary) { [weak self] result in
            guard let self, self.lifecycle == generation, self.clientMatchesWorkstation else {
                item.completion(["error": "AWS Access closed before this finished."]); return
            }
            self.pending = false; self.rowsSignature = ""
            finish(result as? [String: Any] ?? [:]); self.render()
            self.drainQueue()
        }
    }

    // Renaming a sign-in or changing its Region gives it a new id. Whether
    // its profiles were showing follows it to that id.
    private func keepDisclosure(_ operation: String, payload: [String: Any], result: [String: Any]) {
        guard operation == "aws.signIn.save", result["error"] == nil, let old = payload["id"] as? String, !old.isEmpty,
              let new = result["signInId"] as? String, !new.isEmpty, new != old else { return }
        let expanded = disclosureStore.isExpanded(disclosureKey(old))
        disclosureStore.setExpanded(disclosureKey(new), expanded)
        disclosureStore.setExpanded(disclosureKey(old), false)
        rowsSignature = ""
    }
    private func applyActionResult(_ operation: String, result: NSDictionary) {
        let checking = operation == "aws.check" || operation == "aws.refresh"
        actionError = result["error"] as? String
        if actionError == nil && checking && result["accepted"] as? Bool == false { actionError = "Access checks are busy. TerminalDB checks again automatically." }
        let done: String
        switch operation {
        case _ where checking: done = ""
        case "aws.signIn.start": done = checksItself ? "" : "Complete AWS sign-in in your browser."
        case "aws.session.configure": done = "Session length saved."
        default: done = "Saved. Approved Macs sync automatically over your LAN or VPN."
        }
        status.stringValue = actionError ?? done
    }

    @objc private func syncMacChanged(_ sender: NSButton) {
        guard isLocalWorkstation, canMutate else { return }
        guard let id = choices.first(where: { $0.1 === sender })?.0 else { return }
        var desired = syncDraft ?? Set(peerState["awsPeers"] as? [String] ?? [])
        if sender.state == .on { desired.insert(id) } else { desired.remove(id) }
        syncDraft = desired
        actionError = nil
        saveSync()
    }
    private func saveSync() {
        guard isLocalWorkstation, canMutate, !syncSaving, let desired = syncDraft else { return }
        syncSaving = true
        let peers = Array(desired).sorted()
        let generation = lifecycle
        agent.request("aws.sync.configure", payload: ["peers": peers]) { [weak self] result in
            guard let self, self.lifecycle == generation, self.clientMatchesWorkstation else { return }
            self.syncSaving = false
            if let error = result["error"] as? String {
                self.syncDraft = nil; self.actionError = error; self.status.stringValue = error
                self.closeAfterSync = false
            } else {
                self.peerState = result as? [String: Any] ?? self.peerState
                if self.syncDraft != desired { self.saveSync(); return }
                self.syncDraft = nil
                self.status.stringValue = "Sharing preferences saved."
                if self.closeAfterSync { self.panel.close(); return }
            }
            self.rowsSignature = ""
            self.refresh()
        }
    }
    private func syncNow() {
        guard isLocalWorkstation, canMutate else { return }
        if let syncForTesting { syncForTesting(); return }
        actionError = nil
        let generation = lifecycle
        agent.request("aws.sync.now", payload: [:]) { [weak self] result in
            guard let self, self.lifecycle == generation, self.clientMatchesWorkstation else { return }
            self.actionError = result["error"] as? String
            self.status.stringValue = result["error"] as? String ?? "Checking your approved Macs for updated access…"
            self.refresh()
        }
    }
    // Not held back by a status refresh or by another request.
    @objc private func cancelSignIn() {
        guard canCancelSignIn else { return }
        chain.cancel()
        if let requestForTesting { requestForTesting("aws.signIn.cancel", [:]); return }
        status.stringValue = "Canceling the AWS sign-in…"
        let generation = lifecycle
        host.request("aws.signIn.cancel", payload: [:]) { [weak self] result in
            guard let self, self.lifecycle == generation, self.clientMatchesWorkstation else { return }
            self.actionError = result["error"] as? String
            self.status.stringValue = self.actionError ?? ""
            self.rowsSignature = ""; self.refresh()
        }
    }
    private func prepareClose() -> Bool {
        guard !syncSaving, syncDraft == nil else {
            closeAfterSync = true; status.stringValue = "Saving AWS sync settings…"; return false
        }
        return true
    }
    public func windowShouldClose(_ sender: NSWindow) -> Bool { prepareClose() }
    @objc private func closePanel() { if prepareClose() { panel.close() } }
    public func windowWillClose(_ notification: Notification) {
        stop(); Self.current = nil
    }
}
