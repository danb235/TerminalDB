import AppKit

// Sheets that add, edit and remove AWS sign-ins and profiles. Everything goes
// through the host's service channel: this file never reads or writes AWS
// files, never sees a token, and never logs a payload.

// One entry of the catalog's "signIns" list, reduced to what the sheets need.
struct AWSEditorSignIn {
    var id: String
    var kind: String
    var name: String
    var detail: String
    var startURL: String
    var region: String
    var profileIDs: [String]
    var state: String
    var signedInAt: Double?
    var editable: Bool
    var start: [String: Any]

    var title: String {
        if !name.isEmpty { return name }
        if !detail.isEmpty { return detail }
        return URL(string: startURL)?.host ?? "AWS sign-in"
    }

    static func all(_ catalog: [String: Any]) -> [Self] {
        (catalog["signIns"] as? [[String: Any]] ?? []).compactMap { value in
            guard let id = value["id"] as? String, !id.isEmpty else { return nil }
            let kind = value["kind"] as? String == "console" ? "console" : "sso"
            let name = value["name"] as? String ?? ""
            let profiles = value["profileIds"] as? [String] ?? []
            var start = value["start"] as? [String: Any] ?? [:]
            if start.isEmpty {
                if kind == "sso", !name.isEmpty { start = ["ssoSession": name] }
                else if let first = kind == "console" ? id : profiles.first { start = ["profileId": first, "enroll": false] }
            }
            let state = value["state"] as? String ?? "unknown"
            return Self(id: id, kind: kind, name: name, detail: value["detail"] as? String ?? "",
                        startURL: value["startURL"] as? String ?? "", region: value["region"] as? String ?? "",
                        profileIDs: profiles, state: ["signingIn", "signedOut", "signedIn"].contains(state) ? state : "unknown",
                        signedInAt: value["signedInAt"] as? Double, editable: value["editable"] as? Bool == true, start: start)
        }
    }
    static func find(_ id: String, in catalog: [String: Any]) -> Self? { all(catalog).first { $0.id == id } }
}

enum AWSProfileEditorLogic {
    static let regions = [
        "us-east-1", "us-east-2", "us-west-1", "us-west-2", "ca-central-1", "ca-west-1", "sa-east-1",
        "eu-west-1", "eu-west-2", "eu-west-3", "eu-central-1", "eu-central-2", "eu-north-1", "eu-south-1", "eu-south-2",
        "ap-south-1", "ap-south-2", "ap-southeast-1", "ap-southeast-2", "ap-southeast-3", "ap-southeast-4",
        "ap-northeast-1", "ap-northeast-2", "ap-northeast-3", "ap-east-1",
        "me-south-1", "me-central-1", "il-central-1", "af-south-1", "us-gov-west-1", "us-gov-east-1"
    ]
    static let namePattern = #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#
    static let nameRule = "Use letters, numbers, hyphens, underscores and periods, starting with a letter or number, up to 64 characters."
    static let regionRule = "Enter an AWS Region such as us-east-1."

    static func validRegion(_ value: String) -> Bool {
        value.utf8.count <= 32 && value.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)+-[0-9]+$"#, options: .regularExpression) != nil
    }
    static func validAccountID(_ value: String) -> Bool { value.utf8.count == 12 && value.utf8.allSatisfy { (48...57).contains($0) } }
    static func validRoleName(_ value: String) -> Bool { value.range(of: #"^[A-Za-z0-9+=,.@_-]{1,64}$"#, options: .regularExpression) != nil }

    // Accepts what people paste from the browser: with or without the scheme,
    // with a trailing slash, or with the portal's "#/" fragment.
    static func normalizedStartURL(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 2048,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespaces.contains($0) }) else { return nil }
        if !value.contains("://") { value = "https://" + value }
        if let cut = value.firstIndex(where: { $0 == "#" || $0 == "?" }) { value = String(value[..<cut]) }
        guard let parts = URLComponents(string: value), parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              let host = parts.host?.lowercased(), host.contains("."),
              host.range(of: #"^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$"#, options: .regularExpression) != nil else { return nil }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty && host.hasSuffix(".awsapps.com") { path = "/start" }
        return "https://" + host + (parts.port.map { ":\($0)" } ?? "") + path
    }

    // The newer portal addresses carry the Identity Center Region.
    static func regionHint(startURL: String) -> String? {
        guard let host = URL(string: startURL)?.host?.lowercased(),
              let match = host.range(of: #"\.portal\.[a-z0-9-]+\.app\.aws$"#, options: .regularExpression) else { return nil }
        let region = host[match].dropFirst(".portal.".count).dropLast(".app.aws".count)
        return validRegion(String(region)) ? String(region) : nil
    }

    static func signInName(startURL: String, taken: Set<String> = []) -> String {
        let label = URL(string: startURL)?.host?.split(separator: ".").first.map(String.init) ?? ""
        var base = slug(label)
        if base.isEmpty || base == "www" { base = "sso" }
        return unique(String(base.prefix(48)), taken: taken)
    }

    static func slug(_ text: String, splitWords: Bool = false) -> String {
        var value = text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        if splitWords {
            value = value.replacingOccurrences(of: #"([A-Z]+)([A-Z][a-z])"#, with: "$1-$2", options: .regularExpression)
            value = value.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1-$2", options: .regularExpression)
        }
        var result = "", gap = false
        for scalar in value.lowercased().unicodeScalars {
            if (97...122).contains(scalar.value) || (48...57).contains(scalar.value) {
                if gap && !result.isEmpty { result += "-" }
                gap = false; result.unicodeScalars.append(scalar)
            } else { gap = true }
        }
        return result
    }

    // Names differing only by case are treated as taken: they are too easy to
    // confuse on the command line.
    static func unique(_ base: String, taken: Set<String>) -> String {
        let used = Set(taken.map { $0.lowercased() })
        if !used.contains(base.lowercased()) { return base }
        for number in 2...(used.count + 2) where !used.contains((base + "-\(number)").lowercased()) { return base + "-\(number)" }
        return base + "-\(used.count + 3)"
    }

    static func pairKey(_ accountID: String, _ roleName: String) -> String { accountID + "/" + roleName }

    // A default profile name for every pair that has no profile yet, keyed by
    // pairKey. Deterministic, valid, and unique against `taken` and each other.
    static func defaultProfileNames(accounts: [AWSDirectoryAccount], existing: Set<String>, taken: Set<String>) -> [String: String] {
        var used = taken, names: [String: String] = [:]
        for account in accounts {
            var base = String(slug(account.name).prefix(40))
            while base.hasSuffix("-") { base.removeLast() }
            if base.isEmpty { base = account.id }
            for role in account.roles where !existing.contains(pairKey(account.id, role)) {
                var roleSlug = String(slug(role, splitWords: true).prefix(22))
                while roleSlug.hasSuffix("-") { roleSlug.removeLast() }
                let withRole = roleSlug.isEmpty ? base : base + "-" + roleSlug
                var candidate = account.roles.count > 1 ? withRole : base
                if used.contains(where: { $0.lowercased() == candidate.lowercased() }) && candidate != withRole &&
                    !used.contains(where: { $0.lowercased() == withRole.lowercased() }) { candidate = withRole }
                candidate = unique(candidate, taken: used)
                used.insert(candidate); names[pairKey(account.id, role)] = candidate
            }
        }
        return names
    }

    // Nil when the name can be sent. An unchanged existing name is always
    // accepted, because older configurations use characters outside the rule.
    static func nameProblem(_ name: String, noun: String, taken: Set<String>, original: String? = nil) -> String? {
        if name.isEmpty { return "Enter a name for the " + noun + "." }
        if let original, name == original { return nil }
        guard name.range(of: namePattern, options: .regularExpression) != nil, AWSProfileDescriptor.validName(name) else { return nameRule }
        if taken.contains(name) { return "A " + noun + " named “" + name + "” already exists. Choose another name." }
        return nil
    }
}

struct AWSDirectoryAccount: Equatable {
    var id: String
    var name: String
    var email: String
    var roles: [String]
    var rolesUnavailable = false
}

// The reply of aws.sso.directory: what the signed-in person can access.
struct AWSDirectory {
    var accounts: [AWSDirectoryAccount] = []
    var existing: [String: String] = [:]
    var truncated = false
    // Marks an account whose roles the service could not list.
    static let rolesUnavailableKey = "rolesIncomplete"
    var pairCount: Int { accounts.reduce(0) { $0 + $1.roles.count } }
    var incomplete: Bool { truncated || accounts.contains(where: \.rolesUnavailable) }

    init(reply: [String: Any]) {
        var seen: Set<String> = []
        for value in reply["accounts"] as? [[String: Any]] ?? [] {
            guard let id = value["accountId"] as? String, AWSProfileEditorLogic.validAccountID(id), seen.insert(id).inserted else { continue }
            let roles = Array(Set((value["roles"] as? [String] ?? []).filter { !$0.isEmpty && $0.utf8.count <= 256 }))
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let unavailable = value[Self.rolesUnavailableKey] as? Bool == true
            guard !roles.isEmpty || unavailable else { continue }
            let name = (value["accountName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            accounts.append(.init(id: id, name: name.isEmpty ? id : name, email: value["email"] as? String ?? "", roles: roles, rolesUnavailable: unavailable))
        }
        truncated = reply["truncated"] as? Bool == true
        accounts.sort { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        for value in reply["existing"] as? [[String: Any]] ?? [] {
            guard let account = value["accountId"] as? String, let role = value["roleName"] as? String,
                  let profile = value["profileName"] as? String, !profile.isEmpty else { continue }
            existing[AWSProfileEditorLogic.pairKey(account, role)] = profile
        }
    }
}

// Decides, from catalog snapshots alone, how a browser sign-in ended.
struct AWSSignInWait {
    enum Target: Equatable { case signIn(String), console(String) }
    enum Outcome: Equatable { case waiting(stalled: Bool), signedIn, failed, timedOut }
    static let grace: TimeInterval = 20
    // The panel refreshes its catalog every 2 seconds. Idle evidence counts
    // only after two refreshes, so a snapshot from before the start is not read
    // as the attempt's end.
    static let settle: TimeInterval = 4
    static let limit: TimeInterval = 600

    let target: Target
    let initialState: String
    private(set) var attempt = ""
    private(set) var startedAt: Date
    private(set) var sawActive = false
    private var idleChecks = 0

    init(target: Target, catalog: [String: Any], now: Date) {
        self.target = target; startedAt = now
        initialState = Self.record(target, catalog)?.state ?? "missing"
    }

    mutating func accepted(attempt: String?, now: Date) { self.attempt = attempt ?? ""; startedAt = now }

    static func record(_ target: Target, _ catalog: [String: Any]) -> AWSEditorSignIn? {
        switch target {
        case .signIn(let id): return AWSEditorSignIn.find(id, in: catalog)
        case .console(let name): return AWSEditorSignIn.all(catalog).first { $0.kind == "console" && $0.name == name }
        }
    }

    // `fresh` is false while the host's catalog is known to be out of date.
    mutating func evaluate(catalog: [String: Any], now: Date, fresh: Bool = true) -> Outcome {
        let record = Self.record(target, catalog)
        let running = catalog["signInAttempt"] as? String
        let active = record?.state == "signingIn" || (!attempt.isEmpty && running == attempt)
        if active { sawActive = true; idleChecks = 0 }
        // A sign-in that already read "signed in" before this attempt only
        // counts once the attempt was seen running or its time moved forward.
        if !active, let record, record.state == "signedIn",
           sawActive || initialState != "signedIn" || (record.signedInAt ?? 0) >= startedAt.timeIntervalSince1970 - 5 { return .signedIn }
        let elapsed = now.timeIntervalSince(startedAt)
        if elapsed >= Self.limit { return .timedOut }
        if active { return .waiting(stalled: false) }
        // The service clears the running profile and attempt when a sign-in
        // ends, so a settled snapshot without them means this attempt is over
        // even when it ended too fast to be seen running.
        let over = !attempt.isEmpty && running != nil && running != attempt && (catalog["signInProfile"] as? String ?? "").isEmpty
        if fresh, sawActive || (over && elapsed >= Self.settle) {
            // Two idle snapshots in a row, so one lagging snapshot is not a failure.
            idleChecks += 1
            return idleChecks >= 2 ? .failed : .waiting(stalled: false)
        }
        return .waiting(stalled: elapsed >= Self.grace)
    }
}

// A profile name field that never clips silently: it scrolls while it is being
// edited, shows an ellipsis otherwise, and carries the whole value as its tooltip.
// A wrapping label with a fixed width. Its height always comes from its own
// cell at the width it was laid out with, so it fits on every system font.
final class AWSEditorWrapLabel: NSTextField {
    private var fixedWidth: CGFloat = 0
    private var measuredWidth: CGFloat = -1
    private var widthConstraint: NSLayoutConstraint?
    func fix(width: CGFloat) {
        fixedWidth = width
        if let widthConstraint { widthConstraint.constant = width } else {
            let constraint: NSLayoutConstraint = widthAnchor.constraint(equalToConstant: width)
            constraint.isActive = true; widthConstraint = constraint
        }
        cell?.wraps = true; cell?.isScrollable = false; maximumNumberOfLines = 0
        setContentHuggingPriority(.required, for: .vertical); setContentCompressionResistancePriority(.required, for: .vertical)
        invalidateIntrinsicContentSize()
    }
    override var stringValue: String { didSet { invalidateIntrinsicContentSize() } }
    override var font: NSFont? { didSet { invalidateIntrinsicContentSize() } }
    override var intrinsicContentSize: NSSize {
        guard fixedWidth > 0, let cell else { return super.intrinsicContentSize }
        let width: CGFloat = bounds.width > 1 ? bounds.width : fixedWidth
        let needed: NSSize = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000))
        return NSSize(width: fixedWidth, height: ceil(needed.height))
    }
    override func layout() {
        super.layout()
        if abs(bounds.width - measuredWidth) > 0.25 { measuredWidth = bounds.width; invalidateIntrinsicContentSize() }
    }
}

final class AWSEditorNameField: NSTextField {
    override var stringValue: String { didSet { toolTip = stringValue; if wrapsWholeValue { invalidateIntrinsicContentSize() } } }
    // In the Add Profiles list a name wraps onto more lines instead of
    // scrolling, so the whole value is on screen in every focus state.
    private(set) var wrapsWholeValue = false
    private var wrapWidth: CGFloat = 0
    func wrapWholeValue(width: CGFloat) {
        wrapsWholeValue = true; wrapWidth = width
        usesSingleLineMode = false; maximumNumberOfLines = 0
        cell?.wraps = true; cell?.isScrollable = false; cell?.lineBreakMode = .byCharWrapping
        widthAnchor.constraint(equalToConstant: width).isActive = true
        setContentHuggingPriority(.required, for: .vertical); setContentCompressionResistancePriority(.required, for: .vertical)
    }
    // Measured from the text being typed, which the cell does not hold until editing ends.
    // The cell measures itself at the width the field was laid out with.
    var wrappedHeight: CGFloat {
        guard let cell else { return 0 }
        let measure: NSTextFieldCell = cell.copy() as? NSTextFieldCell ?? NSTextFieldCell()
        let typed: String = currentEditor()?.string ?? stringValue
        measure.stringValue = typed.isEmpty ? "x" : typed
        let width: CGFloat = bounds.width > 1 ? bounds.width : wrapWidth
        // Measured a little narrower than the field: on macOS 15 and earlier the
        // cell reports lines up to four points wider than its bounds, so the text
        // it draws can wrap sooner than the full width suggests. Spare height is
        // harmless; a missing line is not.
        let narrower: CGFloat = max(40, width - 6)
        let needed: NSSize = measure.cellSize(forBounds: NSRect(x: 0, y: 0, width: narrower, height: 10_000))
        let full: NSSize = measure.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000))
        return ceil(max(needed.height, full.height))
    }
    private var measuredWidth: CGFloat = -1
    override var font: NSFont? { didSet { if wrapsWholeValue { invalidateIntrinsicContentSize() } } }
    override var intrinsicContentSize: NSSize {
        wrapsWholeValue ? NSSize(width: wrapWidth, height: wrappedHeight) : super.intrinsicContentSize
    }
    override func layout() {
        super.layout()
        guard wrapsWholeValue, abs(bounds.width - measuredWidth) > 0.25 else { return }
        measuredWidth = bounds.width; invalidateIntrinsicContentSize()
    }
    func showsWholeValue(editing: Bool) {
        guard !wrapsWholeValue else { return }
        cell?.wraps = false; cell?.isScrollable = editing
        cell?.lineBreakMode = editing ? .byClipping : .byTruncatingMiddle
    }
    override func becomeFirstResponder() -> Bool {
        if isEditable { showsWholeValue(editing: true) }
        return super.becomeFirstResponder()
    }
    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification); toolTip = stringValue
        if wrapsWholeValue { invalidateIntrinsicContentSize() }
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification); showsWholeValue(editing: false); toolTip = stringValue
    }
}

// One account and role pair in the Add Profiles checklist.
final class AWSEditorPairRow {
    let account: AWSDirectoryAccount
    let role: String
    let existing: String?
    let check: NSButton
    let field: AWSEditorNameField
    let view: NSStackView
    static let roleWidth: CGFloat = 150
    static let nameWidth: CGFloat = 196
    var isChecked: Bool { existing == nil && check.state == .on }
    var name: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(account: AWSDirectoryAccount, role: String, existing: String?, name: String, target: AnyObject, action: Selector) {
        self.account = account; self.role = role; self.existing = existing
        check = NSButton(checkboxWithTitle: role, target: target, action: action)
        check.lineBreakMode = .byTruncatingMiddle; check.toolTip = role
        // Two fixed columns, so every name field starts at the same left edge.
        check.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        check.setContentHuggingPriority(.init(1), for: .horizontal)
        check.widthAnchor.constraint(equalToConstant: AWSEditorPairRow.roleWidth).isActive = true
        check.identifier = .init("aws-editor-pair"); check.setAccessibilityIdentifier("aws-editor-pair")
        field = AWSEditorNameField(string: existing ?? name)
        field.toolTip = existing ?? name
        field.placeholderString = "Profile name"; field.controlSize = .small; field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.identifier = .init("aws-editor-pair-name"); field.setAccessibilityIdentifier("aws-editor-pair-name")
        field.wrapWholeValue(width: AWSEditorPairRow.nameWidth)
        view = NSStackView(views: [check, field]); view.orientation = .horizontal; view.spacing = 8; view.alignment = .firstBaseline
        view.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)
        if let existing {
            check.state = .on; check.isEnabled = false
            field.isEditable = false; field.isSelectable = false; field.isBordered = false; field.drawsBackground = false
            field.textColor = .secondaryLabelColor; field.stringValue = "Added as " + existing
            field.toolTip = "Added as " + existing
            check.setAccessibilityLabel(role + " in " + account.name + ", already added as profile " + existing)
        } else {
            field.isHidden = true
            check.setAccessibilityLabel("Add " + role + " in " + account.name)
            field.setAccessibilityLabel("Profile name for " + role + " in " + account.name)
        }
    }
}

private final class AWSEditorList: NSStackView {
    override var isFlipped: Bool { true }
}

final class AWSProfileEditor: NSObject, NSTextFieldDelegate, NSComboBoxDelegate, NSSearchFieldDelegate {
    struct Host {
        var window: () -> NSWindow?
        var catalog: () -> [String: Any]          // the panel's current catalog
        var canMutate: () -> Bool
        // Sends one service operation and calls back on the main thread.
        var send: (_ operation: String, _ payload: [String: Any], _ completion: @escaping ([String: Any]) -> Void) -> Void
        var changed: () -> Void                   // a mutation succeeded: refresh now
    }
    struct AlertRequest {
        var title: String
        var text: String
        var buttons: [String]
        var accessory: NSView?
    }
    enum Step: Equatable { case choose, sso, console, waiting, directory, editSignIn, editProfile }
    enum DirectoryState: Equatable { case loading, loaded, empty, signInRequired, failed }
    struct ProfileOriginal: Equatable {
        var id: String
        var name: String
        var region: String
        var accountID: String
        var roleName: String
        var sso: Bool
    }

    private let host: Host
    // Testing hooks. A test receives the sheet in place of presenting it,
    // answers alerts by button index, and drives the clock and waitTick().
    var presentForTesting: ((NSWindow) -> Void)?
    var alertForTesting: ((AlertRequest) -> Int?)?
    var clockForTesting: (() -> Date)?

    private(set) var sheet: NSPanel?
    private(set) var step: Step = .choose
    private(set) var directoryState: DirectoryState = .loading
    private(set) var busy = false
    private(set) var pairRows: [AWSEditorPairRow] = []
    private(set) var profileOriginal: ProfileOriginal?
    private(set) var usesDirectoryChoices = false
    private var addingSignIn = false
    private var epoch = 0
    private var serviceError: String?
    private var notice: String?
    private var savedSignInID: String?
    private var createdConsoleName: String?
    private var signInNameEdited = false
    private var ssoRegionEdited = false
    private var editingSignIn: AWSEditorSignIn?
    private var directorySignInID = ""
    private var directoryError = ""
    private var directoryHeaders: [(view: NSView, accountID: String)] = []
    private var unavailableNotes: [(view: NSView, account: AWSDirectoryAccount)] = []
    private var profileAliases: [ProfileOriginal] = []
    private var editDirectory: AWSDirectory?
    private var wait: AWSSignInWait?
    private var waitTimer: Timer?
        private var waitReturn: Step = .sso
    private var waitFailure = ""
    private var waitThen: (() -> Void)?
    private var deleting = false
    private var waitHint = ""
    private var waitRefused: String?
    private var savedSignInValues: [String]?
    private var canceling = false
    private(set) var cancelFailed = false
    private var keptSelection: [String: (checked: Bool, name: String)] = [:]
    private(set) var directoryIncomplete = false
    private var errorRows: [AWSEditorPairRow] = []
    private(set) weak var focusedErrorField: NSTextField?
    private var identityRow: NSGridRow?

    // Tests set this above 1 to stand in for a system whose font is wider or
    // taller, as on earlier versions of macOS. Every control's text is drawn
    // larger by that factor, and nothing may clip or overlap.
    static var textScaleForTesting: CGFloat = 1
    private let scaled: NSHashTable<NSView> = NSHashTable<NSView>.weakObjects()
    private func applyTextScale() {
        let factor: CGFloat = Self.textScaleForTesting
        guard factor != 1 else { return }
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            pending.append(contentsOf: view.subviews)
            guard let control = view as? NSControl, !scaled.contains(control), let font = control.font else { continue }
            scaled.add(control)
            control.font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * factor) ?? font
        }
    }

    private static let width: CGFloat = 440
    private static let inner: CGFloat = 400
    private static let fieldWidth: CGFloat = 256
    private static let listWidth: CGFloat = 366

    private let root = NSStackView()
    private let heading = NSTextField(labelWithString: "")
    private let body = NSStackView()
    private let spinner = NSProgressIndicator()
    let message = AWSEditorWrapLabel(wrappingLabelWithString: "")
    let primary = NSButton(title: "Continue", target: nil, action: nil)
    let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    let back = NSButton(title: "Back", target: nil, action: nil)

    let kindSSO = NSButton(radioButtonWithTitle: "AWS IAM Identity Center (SSO)", target: nil, action: nil)
    let kindConsole = NSButton(radioButtonWithTitle: "AWS console sign-in", target: nil, action: nil)
    let urlField = AWSEditorNameField(string: "")
    let ssoRegionBox = NSComboBox()
    let signInNameField = AWSEditorNameField(string: "")
    let consoleNameField = AWSEditorNameField(string: "")
    let consoleRegionBox = NSComboBox()
    let waitingLabel = AWSEditorWrapLabel(wrappingLabelWithString: "")
    let waitingDetail = AWSEditorWrapLabel(wrappingLabelWithString: "")
    private let waitingSpinner = NSProgressIndicator()
    let directoryStatus = AWSEditorWrapLabel(wrappingLabelWithString: "")
    let filterField = NSSearchField()
    let selectAll = NSButton(title: "Select All", target: nil, action: nil)
    let selectNone = NSButton(title: "Select None", target: nil, action: nil)
    let profilesRegionBox = NSComboBox()
    private let directoryList = AWSEditorList()
    private let directoryScroll = NSScrollView()
    let aliasPopup = NSPopUpButton()
    let profileNameField = AWSEditorNameField(string: "")
    let profileRegionBox = NSComboBox()
    let accountField = AWSEditorNameField(string: "")
    let roleField = AWSEditorNameField(string: "")
    let accountPopup = NSPopUpButton()
    let rolePopup = NSPopUpButton()
    let identityHint = AWSEditorWrapLabel(wrappingLabelWithString: "")
    let sharingWarning = AWSEditorWrapLabel(wrappingLabelWithString: "")
    let directoryNote = AWSEditorWrapLabel(wrappingLabelWithString: "")
    let loadAgain = NSButton(title: "Load Again", target: nil, action: nil)

    init(host: Host) {
        self.host = host
        super.init()
        root.orientation = .vertical; root.alignment = .leading; root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        root.translatesAutoresizingMaskIntoConstraints = false
        heading.font = .boldSystemFont(ofSize: 14); heading.lineBreakMode = .byTruncatingMiddle
        heading.identifier = .init("aws-editor-heading"); heading.setAccessibilityIdentifier("aws-editor-heading")
        body.orientation = .vertical; body.alignment = .leading; body.spacing = 10
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize); message.fix(width: Self.inner)
        message.isSelectable = true
        message.identifier = .init("aws-editor-message"); message.setAccessibilityIdentifier("aws-editor-message")
        message.setAccessibilityLabel("AWS setup message")
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Working")
        waitingSpinner.style = .spinning; waitingSpinner.controlSize = .small; waitingSpinner.isDisplayedWhenStopped = false
        waitingSpinner.setAccessibilityLabel("Waiting for AWS sign-in")
        primary.keyEquivalent = "\r"; primary.target = self; primary.action = #selector(primaryClicked(_:))
        primary.identifier = .init("aws-editor-primary"); primary.setAccessibilityIdentifier("aws-editor-primary")
        cancel.keyEquivalent = "\u{1b}"; cancel.target = self; cancel.action = #selector(cancelClicked(_:))
        cancel.identifier = .init("aws-editor-cancel"); cancel.setAccessibilityIdentifier("aws-editor-cancel")
        back.target = self; back.action = #selector(backClicked(_:)); back.setAccessibilityLabel("Back to the previous step")
        let spacer = NSView(); spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [back, spinner, spacer, cancel, primary]); buttons.orientation = .horizontal; buttons.spacing = 8
        sharingWarning.font = .systemFont(ofSize: NSFont.smallSystemFontSize); sharingWarning.fix(width: Self.inner)
        sharingWarning.textColor = .systemOrange; sharingWarning.isHidden = true
        sharingWarning.identifier = .init("aws-editor-sharing-warning"); sharingWarning.setAccessibilityIdentifier("aws-editor-sharing-warning")
        directoryNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize); directoryNote.fix(width: Self.inner - 130)
        directoryNote.textColor = .systemOrange
        directoryNote.identifier = .init("aws-editor-directory-note"); directoryNote.setAccessibilityIdentifier("aws-editor-directory-note")
        loadAgain.target = self; loadAgain.action = #selector(loadAgainClicked(_:)); loadAgain.controlSize = .small; loadAgain.bezelStyle = .rounded
        loadAgain.font = .systemFont(ofSize: NSFont.smallSystemFontSize); loadAgain.setAccessibilityLabel("Load the accounts and roles again")
        for view in [heading, body, sharingWarning, message, buttons] as [NSView] { root.addArrangedSubview(view) }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.width),
            body.widthAnchor.constraint(equalToConstant: Self.inner),
            buttons.widthAnchor.constraint(equalToConstant: Self.inner),
            heading.widthAnchor.constraint(lessThanOrEqualToConstant: Self.inner),
        ])

        for radio in [kindSSO, kindConsole] { radio.target = self; radio.action = #selector(kindChanged(_:)) }
        func field(_ value: AWSEditorNameField, _ label: String, _ identifier: String, placeholder: String = "") {
            value.delegate = self; value.placeholderString = placeholder; value.setAccessibilityLabel(label)
            value.identifier = .init(identifier); value.setAccessibilityIdentifier(identifier)
            value.showsWholeValue(editing: false)
            value.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        }
        func regionBox(_ value: NSComboBox, _ label: String, _ identifier: String, width: CGFloat = Self.fieldWidth) {
            value.addItems(withObjectValues: AWSProfileEditorLogic.regions); value.completes = true; value.numberOfVisibleItems = 12
            value.delegate = self; value.setAccessibilityLabel(label); value.placeholderString = "us-east-1"
            value.identifier = .init(identifier); value.setAccessibilityIdentifier(identifier)
            value.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        func popup(_ value: NSPopUpButton, _ label: String, _ identifier: String, _ action: Selector) {
            value.target = self; value.action = action; value.setAccessibilityLabel(label)
            value.identifier = .init(identifier); value.setAccessibilityIdentifier(identifier)
            value.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        }
        field(urlField, "Start URL", "aws-editor-start-url", placeholder: "https://your-company.awsapps.com/start")
        regionBox(ssoRegionBox, "SSO Region", "aws-editor-sso-region")
        field(signInNameField, "Sign-in name", "aws-editor-sign-in-name", placeholder: "your-company")
        field(consoleNameField, "Profile name", "aws-editor-console-name", placeholder: "my-account")
        regionBox(consoleRegionBox, "Region", "aws-editor-console-region")
        field(profileNameField, "Profile name", "aws-editor-profile-name")
        regionBox(profileRegionBox, "Region", "aws-editor-profile-region")
        field(accountField, "Account ID", "aws-editor-account-id", placeholder: "12-digit account ID")
        field(roleField, "Role name", "aws-editor-role-name", placeholder: "Role name")
        popup(aliasPopup, "Profile to edit", "aws-editor-alias", #selector(aliasChosen(_:)))
        popup(accountPopup, "Account", "aws-editor-account", #selector(accountChosen(_:)))
        popup(rolePopup, "Role", "aws-editor-role", #selector(roleChosen(_:)))
        regionBox(profilesRegionBox, "Default Region for the added profiles", "aws-editor-profiles-region", width: Self.fieldWidth)

        for label in [waitingLabel, waitingDetail, directoryStatus] { label.fix(width: Self.inner - 28) }
        waitingDetail.font = .systemFont(ofSize: NSFont.smallSystemFontSize); waitingDetail.textColor = .secondaryLabelColor
        waitingLabel.identifier = .init("aws-editor-waiting"); waitingLabel.setAccessibilityIdentifier("aws-editor-waiting")
        directoryStatus.identifier = .init("aws-editor-directory-status"); directoryStatus.setAccessibilityIdentifier("aws-editor-directory-status")
        identityHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize); identityHint.textColor = .secondaryLabelColor
        identityHint.fix(width: Self.fieldWidth)
        filterField.delegate = self; filterField.placeholderString = "Filter accounts and roles"
        filterField.setAccessibilityLabel("Filter accounts and roles")
        filterField.identifier = .init("aws-editor-filter"); filterField.setAccessibilityIdentifier("aws-editor-filter")
        for (button, action, label) in [(selectAll, #selector(selectAllClicked(_:)), "Select all listed accounts and roles"),
                                        (selectNone, #selector(selectNoneClicked(_:)), "Clear the selection of all listed accounts and roles")] {
            button.target = self; button.action = action; button.controlSize = .small; button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize); button.setAccessibilityLabel(label)
        }
        directoryList.orientation = .vertical; directoryList.alignment = .leading; directoryList.spacing = 4
        directoryList.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
        directoryList.translatesAutoresizingMaskIntoConstraints = false
        directoryScroll.documentView = directoryList; directoryScroll.hasVerticalScroller = true; directoryScroll.borderType = .bezelBorder
        directoryScroll.drawsBackground = true; directoryScroll.autohidesScrollers = true
        directoryScroll.setAccessibilityLabel("Accounts and roles")
        NSLayoutConstraint.activate([
            directoryScroll.widthAnchor.constraint(equalToConstant: Self.inner), directoryScroll.heightAnchor.constraint(equalToConstant: 210),
            directoryList.leadingAnchor.constraint(equalTo: directoryScroll.contentView.leadingAnchor),
            directoryList.trailingAnchor.constraint(equalTo: directoryScroll.contentView.trailingAnchor),
            directoryList.topAnchor.constraint(equalTo: directoryScroll.contentView.topAnchor),
        ])
    }

    deinit { waitTimer?.invalidate() }

    // MARK: Entry points

    func addSignIn() {
        guard ready() else { return }
        reset(); addingSignIn = true
        kindSSO.state = .on; kindConsole.state = .off
        ssoRegionBox.stringValue = "us-east-1"; consoleRegionBox.stringValue = commonRegion(nil) ?? "us-east-1"
        show(.choose); present()
    }

    func addProfiles(signInID: String) {
        guard ready() else { return }
        guard let record = AWSEditorSignIn.find(signInID, in: host.catalog()), record.kind == "sso" else { return }
        reset(); directorySignInID = record.id
        show(.directory); guard present() else { return }
        loadDirectory()
    }

    func editSignIn(signInID: String) {
        guard ready(), let record = AWSEditorSignIn.find(signInID, in: host.catalog()) else { return }
        if record.kind == "console" { beginProfileEdit(record.id); return }
        guard record.editable else {
            alert("This sign-in can’t be edited in TerminalDB", "“" + record.title + "” is defined in a way TerminalDB does not change. Edit it in the AWS configuration file on this Mac."); return
        }
        reset(); editingSignIn = record
        signInNameField.stringValue = record.name; urlField.stringValue = record.startURL; ssoRegionBox.stringValue = record.region
        signInNameEdited = true; ssoRegionEdited = true
        show(.editSignIn); present()
    }

    func deleteSignIn(signInID: String) {
        guard ready(), !deleting, let record = AWSEditorSignIn.find(signInID, in: host.catalog()) else { return }
        if record.kind == "console" { confirmProfileDelete(record.id); return }
        guard record.editable else {
            alert("This sign-in can’t be removed in TerminalDB", "“" + record.title + "” is defined in a way TerminalDB does not change. Remove it in the AWS configuration file on this Mac."); return
        }
        let rows = AWSProfilePresentation.rows(catalog: host.catalog())
        let names = record.profileIDs.flatMap { id in rows.first { $0.id == id }.map { $0.localNames.isEmpty ? [$0.name] : $0.localNames } ?? [] }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let count = max(record.profileIDs.count, names.count)
        let title: String, text: String, confirm: String
        if count == 0 {
            title = "Remove the sign-in “" + record.title + "”?"
            text = "TerminalDB removes this sign-in from the AWS configuration on this Mac and " + Self.backupPhrase + ". No profiles use this sign-in."
            confirm = "Remove Sign-In"
        } else {
            let profiles = count == 1 ? "1 profile" : "\(count) profiles"
            var listed = names.prefix(8).joined(separator: ", ")
            if names.count > 8 { listed += " and \(names.count - 8) more" }
            title = "Remove the sign-in “" + record.title + "” and its " + profiles + "?"
            text = "TerminalDB removes this sign-in and the " + profiles + (count == 1 ? " that uses it" : " that use it") + " from the AWS configuration on this Mac" +
                (listed.isEmpty ? "." : ": " + listed + ".") +
                " TerminalDB " + Self.backupPhrase + ". Sharing of " + (count == 1 ? "this profile" : "these profiles") +
                " from this Mac stops. Credentials already copied to other Macs or tools stay valid until AWS expires them."
            confirm = count == 1 ? "Remove Sign-In and 1 Profile" : "Remove Sign-In and \(count) Profiles"
        }
        alert(title, text, buttons: [confirm, "Cancel"], destructive: true, accessory: backupAccessory(nil)) { [weak self] choice in
            guard choice == 0 else { return }
            self?.sendDelete("aws.signIn.delete", ["id": record.id, "deleteProfiles": count > 0], failure: "The sign-in could not be removed")
        }
    }

    func editProfile(profileID: String) {
        guard ready() else { return }
        beginProfileEdit(profileID)
    }

    // For a row that stands for one configured name: edits exactly that name, without the chooser.
    func editProfile(profileID: String, name: String) {
        guard ready() else { return }
        beginProfileEdit(profileID, name: name)
    }

    // Deletes exactly that name, without the chooser.
    func deleteProfile(profileID: String, name: String) {
        guard ready(), !deleting else { return }
        confirmProfileDelete(profileID, name: name)
    }

    func deleteProfile(profileID: String) {
        guard ready(), !deleting else { return }
        confirmProfileDelete(profileID)
    }

    // MARK: Backups

    static let backupPhrase = "keeps a backup of the previous file in TerminalDB’s private AWS backups"
    // The catalog key that carries the backups folder. The service sends it to this Mac's windows only.
    static let backupDirectoryKey = "configBackupDirectory"
    var revealForTesting: ((URL) -> Void)?

    private var backupDirectory: URL? {
        guard let path = host.catalog()[Self.backupDirectoryKey] as? String, path.hasPrefix("/"), path.utf8.count <= 4096,
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    // Adds "Show Backups in Finder" under an alert when the folder is known.
    private func backupAccessory(_ other: NSView?) -> NSView? {
        guard backupDirectory != nil else { return other }
        let reveal = NSButton(title: "Show Backups in Finder", target: self, action: #selector(revealBackups(_:)))
        reveal.controlSize = .small; reveal.bezelStyle = .rounded; reveal.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        reveal.identifier = .init("aws-editor-reveal-backups"); reveal.setAccessibilityLabel("Show TerminalDB’s AWS backups in Finder")
        let stack = NSStackView(views: ([other, reveal] as [NSView?]).compactMap { $0 }); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.frame = NSRect(origin: .zero, size: NSSize(width: 300, height: other == nil ? 24 : 58))
        return stack
    }

    @objc func revealBackups(_ sender: Any?) {
        guard let url = backupDirectory else { return }
        if let revealForTesting { revealForTesting(url); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Guards and plumbing

    private var now: Date { clockForTesting?() ?? Date() }

    private func ready() -> Bool {
        guard host.canMutate(), sheet == nil else { return false }
        let catalog = host.catalog()
        guard catalog["configWritable"] as? Bool == true else {
            let issue = (catalog["configIssue"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            alert("The AWS configuration on this Mac can’t be changed", issue ?? "TerminalDB can’t change the AWS configuration on this Mac right now. Try again in a moment.")
            return false
        }
        return true
    }

    private func alert(_ title: String, _ text: String, buttons: [String] = ["OK"], destructive: Bool = false,
                       accessory: NSView? = nil, then: ((Int) -> Void)? = nil) {
        if let alertForTesting {
            if let choice = alertForTesting(.init(title: title, text: text, buttons: buttons, accessory: accessory)) { then?(choice) }
            return
        }
        guard let window = host.window() else { return }
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = text; alert.accessoryView = accessory
        for button in buttons { alert.addButton(withTitle: button) }
        if destructive, let first = alert.buttons.first {
            // Return must not confirm a removal. Escape still cancels.
            first.hasDestructiveAction = true; first.keyEquivalent = ""
        }
        alert.beginSheetModal(for: window) { response in
            then?(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        }
    }

    // Replies for a step the person has left, or a sheet they closed, are dropped.
    // `late` still runs for them, so a change that did happen is never ignored.
    private func send(_ operation: String, _ payload: [String: Any], late: (([String: Any]) -> Void)? = nil,
                      _ completion: @escaping ([String: Any]) -> Void) {
        let sent = epoch
        host.send(operation, payload) { [weak self] result in
            guard let self else { return }
            guard self.epoch == sent else { late?(result); return }
            completion(result)
        }
    }

    // A change that finished after its sheet was dismissed still refreshes the panel.
    private func changedLate(_ result: [String: Any]) { if result["error"] == nil { host.changed() } }

    // Ends an attempt whose sheet has moved on. A refusal is never silent.
    private func cancelLate(_ attempt: String) {
        host.send("aws.signIn.cancel", ["signInAttempt": attempt]) { [weak self] result in
            guard let self, let error = result["error"] as? String else { return }
            let text = "The AWS sign-in could not be canceled, so it may still finish in your browser. " + error
            if self.sheet == nil { self.alert("The AWS sign-in is still running", text) }
            else if self.step != .waiting { self.notice = nil; self.serviceError = text; self.validate() }
        }
    }

    private func sendDelete(_ operation: String, _ payload: [String: Any], failure: String) {
        // No check of the host's state here: the host queues a request while it
        // is busy, and answers with an error when it cannot send it.
        deleting = true
        host.send(operation, payload) { [weak self] result in
            guard let self else { return }
            self.deleting = false
            if let error = result["error"] as? String { self.alert(failure, error); return }
            self.host.changed()
        }
    }

    private func trimmed(_ field: NSTextField) -> String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func commonRegion(_ profileIDs: [String]?) -> String? {
        let wanted = profileIDs.map(Set.init)
        var counts: [String: Int] = [:]
        for profile in host.catalog()["profiles"] as? [[String: Any]] ?? [] {
            guard let region = profile["region"] as? String, AWSProfileEditorLogic.validRegion(region) else { continue }
            if let wanted, !wanted.contains(profile["id"] as? String ?? "") { continue }
            counts[region, default: 0] += 1
        }
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    private var localNames: Set<String> { Set(host.catalog()["localProfileNames"] as? [String] ?? []) }
    private var signInNames: Set<String> { Set(AWSEditorSignIn.all(host.catalog()).filter { $0.kind == "sso" }.map(\.name)) }

    // MARK: Sheet

    private func reset() {
        epoch += 1; stopWaiting()
        addingSignIn = false; busy = false; serviceError = nil; notice = nil; savedSignInID = nil; createdConsoleName = nil; savedSignInValues = nil
        signInNameEdited = false; ssoRegionEdited = false; editingSignIn = nil
        directorySignInID = ""; directoryError = ""; directoryState = .loading; pairRows = []; directoryHeaders = []
        keptSelection = [:]; directoryIncomplete = false
        profileAliases = []; profileOriginal = nil; editDirectory = nil; usesDirectoryChoices = false
        for field in [urlField, signInNameField, consoleNameField, profileNameField, accountField, roleField, filterField] as [NSTextField] { field.stringValue = "" }
        for box in [ssoRegionBox, consoleRegionBox, profileRegionBox, profilesRegionBox] { box.stringValue = "" }
        identityHint.stringValue = ""; identityRow = nil
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 240), styleMask: [.titled], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false; panel.contentView = NSView()
        root.removeFromSuperview(); panel.contentView?.addSubview(root)
        if let content = panel.contentView {
            NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo: content.leadingAnchor), root.topAnchor.constraint(equalTo: content.topAnchor)])
        }
        panel.setAccessibilityLabel("AWS setup")
        sheet = panel
    }

    @discardableResult private func present() -> Bool {
        guard let sheet else { return false }
        if let presentForTesting { presentForTesting(sheet); return true }
        guard let window = host.window() else { close(); return false }
        window.beginSheet(sheet)
        focus()
        return true
    }

    func close() {
        epoch += 1; stopWaiting()
        guard let panel = sheet else { return }
        sheet = nil
        if let parent = panel.sheetParent { parent.endSheet(panel) } else { panel.orderOut(nil) }
    }

    private func show(_ next: Step) {
        epoch += 1; step = next; busy = false; serviceError = nil
        spinner.stopAnimation(nil)
        rebuild()
    }

    private func label(_ text: String) -> NSTextField {
        let value = NSTextField(labelWithString: text); value.alignment = .right; return value
    }
    private func note(_ text: String, width: CGFloat = AWSProfileEditor.inner, small: Bool = true) -> NSTextField {
        let value = AWSEditorWrapLabel(wrappingLabelWithString: text); value.fix(width: width)
        if small { value.font = .systemFont(ofSize: NSFont.smallSystemFontSize); value.textColor = .secondaryLabelColor }
        return value
    }
    private func grid(_ rows: [(String, NSView, String?)]) -> NSGridView {
        var cells: [[NSView]] = []
        for (title, control, help) in rows {
            cells.append([label(title), control])
            if let help { cells.append([NSGridCell.emptyContentView, note(help, width: Self.fieldWidth)]) }
        }
        let grid = NSGridView(views: cells)
        grid.rowSpacing = 6; grid.columnSpacing = 8; grid.rowAlignment = .none
        grid.column(at: 0).xPlacement = .trailing; grid.column(at: 1).xPlacement = .leading
        for index in 0..<grid.numberOfRows { grid.row(at: index).yPlacement = .center }
        return grid
    }
    private func setBody(_ views: [NSView]) {
        for view in body.arrangedSubviews { body.removeArrangedSubview(view); view.removeFromSuperview() }
        for view in views { body.addArrangedSubview(view) }
    }

    private func rebuild() {
        back.isHidden = true; primary.isHidden = false; cancel.title = "Cancel"; cancel.isEnabled = true
        switch step {
        case .choose:
            heading.stringValue = "Add AWS Access"; primary.title = "Continue"
            let ssoHelp = note("For organizations that sign in through an AWS access portal. One sign-in covers all of your accounts and roles.", width: Self.inner - 20)
            let consoleHelp = note("For the user name and password you use for the AWS Management Console. Adds one profile.", width: Self.inner - 20)
            func indented(_ view: NSView) -> NSView {
                let value = NSStackView(views: [view]); value.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0); return value
            }
            setBody([note("What do you want to add?", small: false), kindSSO, indented(ssoHelp), kindConsole, indented(consoleHelp)])
        case .sso:
            heading.stringValue = "Add an IAM Identity Center Sign-In"; primary.title = "Continue"; back.isHidden = !addingSignIn
            setBody([grid([
                ("Start URL:", urlField, "Paste the address of your AWS access portal."),
                ("SSO Region:", ssoRegionBox, "The AWS Region where your organization set up IAM Identity Center. Ask your AWS administrator if you are not sure."),
                ("Sign-in name:", signInNameField, "A name for this sign-in on this Mac."),
            ])])
        case .console:
            heading.stringValue = "Add an AWS Console Sign-In"; primary.title = "Sign In"; back.isHidden = !addingSignIn
            setBody([grid([
                ("Profile name:", consoleNameField, "Use this name with --profile in AWS commands."),
                ("Region:", consoleRegionBox, "The default AWS Region for commands that use this profile."),
            ]), note("Your browser opens so you can sign in to AWS. TerminalDB never sees your password.")])
        case .waiting:
            heading.stringValue = "Complete the Sign-In"; primary.isHidden = !cancelFailed; primary.title = "Stop Waiting"
            if cancelFailed { cancel.title = "Try to Cancel Again" }
            waitingLabel.stringValue = "Complete the sign-in in your browser…"
            waitingDetail.stringValue = "TerminalDB opened the AWS sign-in page in your browser. This continues on its own when AWS confirms the sign-in."
            let text = NSStackView(views: [waitingLabel, waitingDetail]); text.orientation = .vertical; text.alignment = .leading; text.spacing = 4
            let line = NSStackView(views: [waitingSpinner, text]); line.orientation = .horizontal; line.spacing = 8; line.alignment = .top
            setBody([line])
            waitingSpinner.startAnimation(nil)
        case .directory: buildDirectory()
        case .editSignIn:
            heading.stringValue = "Edit Sign-In"; primary.title = "Save"
            setBody([grid([
                ("Sign-in name:", signInNameField, nil),
                ("Start URL:", urlField, nil),
                ("SSO Region:", ssoRegionBox, nil),
            ]), note("Changing the start URL or the SSO Region requires signing in again. Renaming the sign-in keeps its profiles attached.")])
        case .editProfile:
            heading.stringValue = "Edit Profile"; primary.title = "Save"
            var rows: [(String, NSView, String?)] = []
            if profileAliases.count > 1 { rows.append(("Profile:", aliasPopup, "More than one profile on this Mac uses this account and role.")) }
            rows.append(("Profile name:", profileNameField, "Use this name with --profile in AWS commands."))
            rows.append(("Region:", profileRegionBox, nil))
            if profileOriginal?.sso == true {
                let account = NSStackView(views: [accountField, accountPopup]), role = NSStackView(views: [roleField, rolePopup])
                rows.append(("Account:", account, nil)); rows.append(("Role:", role, nil))
                let table = grid(rows)
                identityRow = table.addRow(with: [NSGridCell.emptyContentView, identityHint])
                setBody([table])
            } else { setBody([grid(rows)]) }
            applyDirectoryChoices()
        }
        if step != .waiting { waitingSpinner.stopAnimation(nil) }
        applyTextScale()
        validate()
        focus()
    }

    private func focus() {
        guard let sheet else { return }
        let target: NSView?
        switch step {
        case .choose: target = kindSSO.state == .on ? kindSSO : kindConsole
        case .sso: target = urlField
        case .console: target = consoleNameField
        case .waiting: target = cancel
        case .directory: target = directoryState == .loaded ? (filterField.superview != nil ? filterField : pairRows.first { $0.existing == nil }?.check) : (primary.isEnabled ? primary : cancel)
        case .editSignIn: target = signInNameField
        case .editProfile: target = profileNameField
        }
        sheet.initialFirstResponder = target
        if sheet.isVisible, let target { sheet.makeFirstResponder(target) }
    }

    private func resize() {
        guard let sheet else { return }
        // Twice: a wrapping label learns its width in the first pass and its height in the second.
        root.layoutSubtreeIfNeeded(); root.needsLayout = true; root.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: ceil(root.fittingSize.height))
        var frame = sheet.frame
        let wanted = sheet.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        guard abs(frame.height - wanted.height) > 0.5 || abs(frame.width - wanted.width) > 0.5 else { return }
        frame.origin.y += frame.height - wanted.height; frame.size = wanted
        sheet.setFrame(frame, display: true)
    }

    private func setBusy(_ value: Bool) {
        busy = value
        if value { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        validate()
    }

    private func fail(_ error: String) { busy = false; spinner.stopAnimation(nil); serviceError = explained(error); validate(); revealFirstError() }

    // The service's sentence for a concurrent edit does not say what happened.
    private func explained(_ error: String) -> String {
        guard error.hasPrefix("The AWS configuration changed") else { return error }
        return "Another program changed the AWS configuration file while TerminalDB was saving, so nothing was written. What you entered is still here. Click " + primary.title + " to try again."
    }

    // The service names the panel's Sign In button. In a sheet the way to retry is the sheet's own button.
    private func signInFailure(_ phase: String, action: String) -> String {
        var text = phase
        for wording in ["Try Sign In again.", "Choose Sign In again."] { text = text.replacingOccurrences(of: wording, with: "Click " + action + " to try again.") }
        return text
    }

    // MARK: Validation

    // Returns the first problem worth showing and whether the form can be sent.
    // An untouched empty field blocks the button without an error message.
    private func formState() -> (problem: String?, complete: Bool) {
        switch step {
        case .choose: return (nil, true)
        case .waiting: return (nil, cancelFailed)
        case .sso, .editSignIn:
            let name = trimmed(signInNameField), url = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), region = trimmed(ssoRegionBox)
            let original = editingSignIn
            var problem: String?, complete = true
            if url.isEmpty { complete = false }
            else if url != original?.startURL, AWSProfileEditorLogic.normalizedStartURL(url) == nil {
                problem = "Enter the address of your AWS access portal, such as https://your-company.awsapps.com/start. It must start with https."
            }
            if region.isEmpty { complete = false }
            else if problem == nil, !AWSProfileEditorLogic.validRegion(region) { problem = AWSProfileEditorLogic.regionRule }
            if name.isEmpty { complete = false }
            else if problem == nil {
                var taken = signInNames
                if let original { taken.remove(original.name) }
                // A sign-in this sheet already saved is being renamed, not duplicated.
                if savedSignInID != nil, let saved = AWSEditorSignIn.find(savedSignInID ?? "", in: host.catalog()) { taken.remove(saved.name) }
                problem = AWSProfileEditorLogic.nameProblem(name, noun: "sign-in", taken: taken, original: original?.name)
            }
            if step == .editSignIn, let original, problem == nil, complete {
                complete = name != original.name || signInURL() != original.startURL || region != original.region
            }
            return (problem, complete && problem == nil)
        case .console:
            let name = trimmed(consoleNameField), region = trimmed(consoleRegionBox)
            var problem: String?, complete = true
            if name.isEmpty { complete = false }
            else {
                var taken = localNames
                if let createdConsoleName { taken.remove(createdConsoleName) }
                problem = AWSProfileEditorLogic.nameProblem(name, noun: "profile", taken: taken)
            }
            if region.isEmpty { complete = false }
            else if problem == nil, !AWSProfileEditorLogic.validRegion(region) { problem = AWSProfileEditorLogic.regionRule }
            return (problem, complete && problem == nil)
        case .directory:
            switch directoryState {
            case .loading: return (nil, false)
            case .empty, .signInRequired, .failed: return (nil, true)
            case .loaded:
                let checked = pairRows.filter(\.isChecked), taken = localNames
                var flagged: [AWSEditorPairRow] = []
                defer { errorRows = flagged }
                var problem: String?, counts: [String: Int] = [:]
                for row in checked { counts[row.name.lowercased(), default: 0] += 1 }
                for row in pairRows where row.existing == nil {
                    var issue: String?
                    if row.isChecked {
                        issue = AWSProfileEditorLogic.nameProblem(row.name, noun: "profile", taken: taken)
                        if issue == nil, counts[row.name.lowercased()] ?? 0 > 1 {
                            issue = "More than one selected profile is named “" + row.name + "”. Give each profile its own name."
                        } else if let found = issue, !row.name.isEmpty, !found.contains("already exists") {
                            issue = "Profile name for " + row.role + " in " + row.account.name + ": " + found
                        }
                    }
                    row.field.textColor = issue == nil ? .labelColor : .systemRed
                    if issue != nil { flagged.append(row) }
                    if problem == nil { problem = issue }
                }
                let region = trimmed(profilesRegionBox)
                if problem == nil, !region.isEmpty, !AWSProfileEditorLogic.validRegion(region) {
                    problem = AWSProfileEditorLogic.regionRule + " You can also leave it empty."
                }
                return (problem, !checked.isEmpty && problem == nil)
            }
        case .editProfile:
            guard let original = profileOriginal else { return (nil, false) }
            let name = trimmed(profileNameField), region = trimmed(profileRegionBox)
            var problem: String?, complete = true
            if name.isEmpty { complete = false }
            else {
                var taken = localNames; taken.remove(original.name)
                problem = AWSProfileEditorLogic.nameProblem(name, noun: "profile", taken: taken, original: original.name)
            }
            if problem == nil, !region.isEmpty, region != original.region, !AWSProfileEditorLogic.validRegion(region) {
                problem = AWSProfileEditorLogic.regionRule + " You can also leave it empty."
            }
            if original.sso {
                let account = currentAccountID, role = currentRoleName
                if account.isEmpty || role.isEmpty { complete = false }
                if problem == nil, !account.isEmpty, account != original.accountID, !AWSProfileEditorLogic.validAccountID(account) {
                    problem = "An AWS account ID has 12 digits."
                }
                if problem == nil, !role.isEmpty, role != original.roleName, !AWSProfileEditorLogic.validRoleName(role) {
                    problem = "Enter the role name as it appears in your AWS access portal, such as AdministratorAccess."
                }
            }
            return (problem, complete && problem == nil && !profileChanges().isEmpty)
        }
    }

    func validate() {
        let state = formState()
        primary.isEnabled = state.complete && !busy
        if step == .directory, directoryState == .loaded {
            let count = pairRows.filter(\.isChecked).count
            primary.title = count == 0 ? "Add Profiles" : count == 1 ? "Add 1 Profile" : "Add \(count) Profiles"
        }
        primary.setAccessibilityLabel(primary.title); heading.toolTip = heading.stringValue
        for popup in [aliasPopup, accountPopup, rolePopup] { popup.toolTip = popup.titleOfSelectedItem }
        let warning = sharingWarningText()
        sharingWarning.stringValue = warning; sharingWarning.isHidden = warning.isEmpty
        let text = serviceError ?? state.problem ?? notice ?? ""
        message.stringValue = text; message.isHidden = text.isEmpty
        message.textColor = serviceError != nil || state.problem != nil ? .systemRed : .secondaryLabelColor
        // Resizing the sheet for a message must not move the list.
        let listed = step == .directory && directoryState == .loaded
        let origin = directoryScroll.contentView.bounds.origin
        resize()
        if listed {
            root.layoutSubtreeIfNeeded()
            directoryScroll.contentView.scroll(to: origin); directoryScroll.reflectScrolledClipView(directoryScroll.contentView)
        } else { errorRows = [] }
        focusedErrorField = nil
    }

    // The service stops sharing when a shared profile's identity changes: a
    // sign-in's start URL or region, or a profile's account or role.
    private func sharingWarningText() -> String {
        let sources = Set(host.catalog()["sources"] as? [String] ?? [])
        if step == .editSignIn, let original = editingSignIn {
            let shared = original.profileIDs.filter(sources.contains).count
            guard shared > 0, signInURL() != original.startURL || trimmed(ssoRegionBox) != original.region else { return "" }
            return shared == 1
                ? "Saving this change stops sharing 1 profile of this sign-in with your approved Macs. Share it again after you sign in."
                : "Saving this change stops sharing \(shared) profiles of this sign-in with your approved Macs. Share them again after you sign in."
        }
        if step == .editProfile, let original = profileOriginal, original.sso,
           currentAccountID != original.accountID || currentRoleName != original.roleName {
            var lines: [String] = []
            if sources.contains(original.id) {
                lines.append("Saving this change stops sharing this profile with your approved Macs, because its account or role changes. Share it again afterward.")
            }
            // Two profiles for one account and role are allowed, so this only informs.
            let siblings = AWSEditorSignIn.all(host.catalog()).first { $0.kind == "sso" && $0.profileIDs.contains(original.id) }?.profileIDs ?? []
            if let twin = AWSProfilePresentation.rows(catalog: host.catalog()).first(where: {
                $0.id != original.id && siblings.contains($0.id) && $0.hasLocalProfile && $0.descriptor.accountID == currentAccountID && $0.descriptor.roleName == currentRoleName
            }) {
                lines.append("The profile “" + twin.name + "” already uses this account and role. You can still save: both profiles will then give the same access.")
            }
            return lines.joined(separator: "\n")
        }
        return ""
    }

    // Keeps a name with a problem on screen. Typing only scrolls to the row
    // being typed in. Actions on many rows, and a refusal from the service, go to
    // the first problem and put the cursor in it.
    private func reveal(_ row: AWSEditorPairRow, focus: Bool) {
        root.layoutSubtreeIfNeeded()
        row.view.scrollToVisible(row.view.bounds.insetBy(dx: 0, dy: -6))
        focusedErrorField = row.field
        if focus, sheet?.isVisible == true { sheet?.makeFirstResponder(row.field) }
    }
    private func revealFirstError() {
        guard step == .directory, directoryState == .loaded, let row = errorRows.first(where: { !$0.view.isHidden }) else { return }
        reveal(row, focus: true)
    }

    // MARK: Control events

    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField { edited(field) }
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let box = notification.object as? NSComboBox, box.indexOfSelectedItem >= 0,
              let value = box.itemObjectValue(at: box.indexOfSelectedItem) as? String else { return }
        box.stringValue = value; edited(box)
    }

    // Every typed change lands here. A service error describes what was sent,
    // so it is cleared as soon as the person edits anything.
    func edited(_ field: NSTextField) {
        serviceError = nil; notice = nil
        if field === urlField, step == .sso {
            if let url = AWSProfileEditorLogic.normalizedStartURL(urlField.stringValue) {
                if !signInNameEdited {
                    var taken = signInNames
                    if let saved = savedSignInID.flatMap({ AWSEditorSignIn.find($0, in: host.catalog()) }) { taken.remove(saved.name) }
                    signInNameField.stringValue = AWSProfileEditorLogic.signInName(startURL: url, taken: taken)
                }
                if !ssoRegionEdited, let hint = AWSProfileEditorLogic.regionHint(startURL: url) { ssoRegionBox.stringValue = hint }
            }
        } else if field === signInNameField { signInNameEdited = !trimmed(signInNameField).isEmpty }
        else if field === ssoRegionBox { ssoRegionEdited = true }
        else if field === filterField { applyFilter() }
        validate()
        if let row = pairRows.first(where: { $0.field === field }), errorRows.contains(where: { $0 === row }) { reveal(row, focus: false) }
    }

    @objc private func kindChanged(_ sender: NSButton) {
        kindSSO.state = sender === kindSSO ? .on : .off; kindConsole.state = sender === kindConsole ? .on : .off
    }

    @objc func primaryClicked(_ sender: Any?) {
        guard !busy, primary.isEnabled, !primary.isHidden else { return }
        switch step {
        case .choose: show(kindSSO.state == .on ? .sso : .console)
        case .sso: saveSignInAndStart()
        case .console: addConsole()
        case .waiting: if cancelFailed { stopWaitingWithoutCancel() }
        case .directory:
            switch directoryState {
            case .loaded: addSelectedProfiles()
            case .signInRequired: signInForDirectory()
            case .empty, .failed: loadDirectory()
            case .loading: break
            }
        case .editSignIn: saveSignInEdit()
        case .editProfile: saveProfileEdit()
        }
    }

    @objc func cancelClicked(_ sender: Any?) {
        if step == .waiting { cancelWaiting() } else { close() }
    }

    @objc func backClicked(_ sender: Any?) {
        guard addingSignIn, step == .sso || step == .console, !busy else { return }
        show(.choose)
    }

    // MARK: Add a sign-in

    private func signInURL() -> String {
        let text = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let original = editingSignIn, text == original.startURL { return text }
        return AWSProfileEditorLogic.normalizedStartURL(text) ?? text
    }

    private func saveSignInAndStart() {
        let name = trimmed(signInNameField), url = signInURL(), region = trimmed(ssoRegionBox)
        urlField.stringValue = url
        var payload: [String: Any] = ["name": name, "startURL": url, "region": region]
        if let savedSignInID { payload["id"] = savedSignInID }
        let begin: (AWSEditorSignIn?, String) -> Void = { [weak self] record, id in
            guard let self else { return }
            if record?.state == "signedIn" { self.show(.directory); self.loadDirectory(); return }
            self.startSignIn(record?.start ?? ["ssoSession": name], target: .signIn(id), returnTo: .sso,
                             failure: "AWS did not confirm the sign-in. Check the start URL and the SSO Region, then try again.",
                             hint: "If this keeps happening, check the start URL and the SSO Region.",
                             refused: "The sign-in “" + name + "” is saved, but signing in could not start. %@ Click Continue to sign in.") { [weak self] in
                self?.show(.directory); self?.loadDirectory()
            }
        }
        // Already saved with these values: only the sign-in is retried.
        if let savedSignInID, let last = savedSignInValues, last == [name, url, region],
           let record = AWSEditorSignIn.find(savedSignInID, in: host.catalog()) { begin(record, savedSignInID); return }
        setBusy(true)
        send("aws.signIn.save", payload, late: { [weak self] in self?.changedLate($0) }) { [weak self] result in
            guard let self else { return }
            if let error = result["error"] as? String { self.fail(error); return }
            self.host.changed()
            let reported = result["signInId"] as? String ?? ""
            let match: (AWSEditorSignIn) -> Bool = { reported.isEmpty ? $0.kind == "sso" && $0.name == name : $0.id == reported }
            let record = AWSEditorSignIn.all(result).first(where: match) ?? AWSEditorSignIn.all(self.host.catalog()).first(where: match)
            let id = record?.id ?? reported
            guard !id.isEmpty else {
                self.fail("The sign-in was saved, but TerminalDB could not find it yet. Close this sheet and choose Sign In next to “" + name + "”."); return
            }
            self.savedSignInID = id; self.directorySignInID = id; self.savedSignInValues = [name, url, region]
            begin(record, id)
        }
    }

    private func addConsole() {
        let name = trimmed(consoleNameField), region = trimmed(consoleRegionBox)
        let failure = "AWS did not confirm the sign-in. Try again."
        let finish: () -> Void = { [weak self] in self?.close() }
        // The first attempt created the profile. A retry signs in to it.
        if createdConsoleName == name,
           let record = AWSEditorSignIn.all(host.catalog()).first(where: { $0.kind == "console" && $0.name == name }), !record.start.isEmpty {
            startSignIn(record.start, target: .console(name), returnTo: .console, failure: failure, then: finish); return
        }
        setBusy(true)
        send("aws.console.add", ["name": name, "region": region], late: { [weak self] result in
            // The sheet was dismissed first: the profile exists, and its browser sign-in is ended.
            guard let self, result["error"] == nil else { return }
            self.host.changed()
            if result["accepted"] as? Bool == true, let attempt = result["signInAttempt"] as? String { self.cancelLate(attempt) }
        }) { [weak self] result in
            guard let self else { return }
            if let error = result["error"] as? String { self.fail(error); return }
            guard result["accepted"] as? Bool == true else { self.fail("AWS sign-in could not start. Try again."); return }
            let created = result["profileName"] as? String ?? name
            self.createdConsoleName = created; self.host.changed()
            self.beginWaiting(target: .console(created), returnTo: .console, failure: failure, then: finish)
            self.wait?.accepted(attempt: result["signInAttempt"] as? String, now: self.now)
            self.startWaitTimer()
        }
    }

    // MARK: Waiting for the browser

    private func beginWaiting(target: AWSSignInWait.Target, returnTo: Step, failure: String, hint: String = "", then: @escaping () -> Void) {
        waitReturn = returnTo; waitFailure = failure; waitHint = hint; waitThen = then; waitRefused = nil
        canceling = false; cancelFailed = false
        wait = AWSSignInWait(target: target, catalog: host.catalog(), now: now)
        show(.waiting)
    }

    private func startSignIn(_ payload: [String: Any], target: AWSSignInWait.Target, returnTo: Step, failure: String, hint: String = "",
                             refused: String? = nil, then: @escaping () -> Void) {
        beginWaiting(target: target, returnTo: returnTo, failure: failure, hint: hint, then: then)
        waitRefused = refused
        let sent = epoch
        host.send("aws.signIn.start", payload) { [weak self] result in
            guard let self else { return }
            let attempt = result["signInAttempt"] as? String
            guard self.epoch == sent, self.step == .waiting else {
                // Cancelled or dismissed before the service answered: end exactly this attempt.
                if result["accepted"] as? Bool == true, let attempt { self.cancelLate(attempt) }
                return
            }
            // What was saved before this step stays saved: say so, and how to go on.
            let refusal: (String) -> String = { [refused = self.waitRefused] reason in refused.map { String(format: $0, reason) } ?? reason }
            if let error = result["error"] as? String { self.endWaiting(error: refusal(error)); return }
            guard result["accepted"] as? Bool == true else { self.endWaiting(error: refusal("AWS did not accept the request.")); return }
            self.wait?.accepted(attempt: attempt, now: self.now)
            self.startWaitTimer()
        }
    }

    private func startWaitTimer() {
        waitTimer?.invalidate(); waitTimer = nil
        guard presentForTesting == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.waitTick() }
        RunLoop.main.add(timer, forMode: .common); waitTimer = timer
    }

    private func stopWaiting() { waitTimer?.invalidate(); waitTimer = nil; wait = nil; waitThen = nil; canceling = false; cancelFailed = false }

    // One read of the panel's catalog, which the panel keeps fresh on its own.
    // Nothing is requested here: a refresh request would also start a peer sync.
    func waitTick() {
        guard step == .waiting, wait != nil, !canceling else { return }
        let catalog = host.catalog()
        switch wait?.evaluate(catalog: catalog, now: now, fresh: host.canMutate()) {
        case .waiting(let stalled):
            if stalled {
                let text = "Still waiting for AWS. If your browser did not open, click Cancel and try again."
                if waitingDetail.stringValue != text { waitingDetail.stringValue = text; resize() }
            }
        case .signedIn:
            let then = waitThen
            stopWaiting(); then?()
        case .failed:
            // The service's own sentence says why, when it left one.
            let phase = (catalog["phase"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let said = signInFailure(phase, action: waitReturn == .sso ? "Continue" : "Sign In")
            endWaiting(error: phase.isEmpty ? waitFailure : waitHint.isEmpty ? said : said + " " + waitHint)
        case .timedOut:
            if let attempt = wait?.attempt, !attempt.isEmpty { cancelLate(attempt) }
            endWaiting(error: "The sign-in was not finished within 10 minutes, so TerminalDB stopped waiting. Try again when you are ready.")
        case nil: break
        }
    }

    // Cancel is only reported once the service confirms it.
    private func cancelWaiting() {
        guard !canceling else { return }
        guard let attempt = wait?.attempt, !attempt.isEmpty else {
            // Not acknowledged yet: the start reply ends its own attempt when it arrives.
            endWaiting(error: nil); notice = "Sign-in canceled. Nothing you entered was lost."; validate(); return
        }
        canceling = true; cancel.isEnabled = false; serviceError = nil
        waitingLabel.stringValue = "Canceling the sign-in…"; validate()
        let sent = epoch
        host.send("aws.signIn.cancel", ["signInAttempt": attempt]) { [weak self] result in
            guard let self, self.epoch == sent, self.step == .waiting else { return }
            self.canceling = false; self.cancel.isEnabled = true
            if let error = result["error"] as? String {
                self.cancelFailed = true; self.rebuild()
                self.serviceError = "The sign-in could not be canceled. " + error; self.validate()
                return
            }
            self.endWaiting(error: nil)
            self.notice = "Sign-in canceled. Nothing you entered was lost."; self.validate()
        }
    }

    private func stopWaitingWithoutCancel() {
        endWaiting(error: nil)
        notice = "TerminalDB stopped waiting. The sign-in was not canceled and may still finish in your browser."; validate()
    }

    private func endWaiting(error: String?) {
        let destination = waitReturn
        stopWaiting()
        if destination == .directory { directoryState = .signInRequired }
        show(destination)
        serviceError = error; validate()
    }

    // MARK: Add profiles

    private var directoryTitle: String { AWSEditorSignIn.find(directorySignInID, in: host.catalog())?.title ?? "this sign-in" }

    func loadDirectory() {
        // A reload keeps what was checked and typed.
        for row in pairRows where row.existing == nil { keptSelection[AWSProfileEditorLogic.pairKey(row.account.id, row.role)] = (row.isChecked, row.name) }
        epoch += 1; directoryState = .loading; directoryError = ""; pairRows = []; directoryHeaders = []; serviceError = nil
        rebuild()
        send("aws.sso.directory", ["id": directorySignInID]) { [weak self] result in
            guard let self else { return }
            let code = result["code"] as? String
            if let error = result["error"] as? String ?? (code != nil ? "" : nil) {
                self.directoryState = code == "signInRequired" ? .signInRequired : .failed
                self.directoryError = error.isEmpty ? (code == "network" ? "AWS could not be reached. Check this Mac’s internet connection." : "Your accounts could not be loaded.") : error
            } else {
                let directory = AWSDirectory(reply: result)
                let listed = directory.pairCount > 0 || directory.incomplete
                self.directoryState = listed ? .loaded : .empty
                self.directoryIncomplete = directory.incomplete
                if listed { self.makePairRows(directory) }
            }
            self.rebuild()
        }
    }

    private func makePairRows(_ directory: AWSDirectory) {
        let names = AWSProfileEditorLogic.defaultProfileNames(accounts: directory.accounts, existing: Set(directory.existing.keys),
                                                             taken: localNames.union(directory.existing.values))
        for view in directoryList.arrangedSubviews { directoryList.removeArrangedSubview(view); view.removeFromSuperview() }
        pairRows = []; directoryHeaders = []; unavailableNotes = []
        for account in directory.accounts {
            let factor: CGFloat = Self.textScaleForTesting
            let title = NSMutableAttributedString(string: account.name, attributes: [.font: NSFont.boldSystemFont(ofSize: 12 * factor), .foregroundColor: NSColor.labelColor])
            let detail = [account.name == account.id ? "" : account.id, account.email].filter { !$0.isEmpty }.joined(separator: " · ")
            if !detail.isEmpty {
                title.append(NSAttributedString(string: "  " + detail, attributes: [.font: NSFont.systemFont(ofSize: 11 * factor), .foregroundColor: NSColor.secondaryLabelColor]))
            }
            // A long account name wraps inside the list, so all of it can be read.
            let header = AWSEditorWrapLabel(labelWithAttributedString: title)
            header.cell?.lineBreakMode = .byWordWrapping; header.fix(width: Self.listWidth); scaled.add(header)
            header.identifier = .init("aws-editor-account-header"); header.setAccessibilityIdentifier("aws-editor-account-header")
            header.setAccessibilityLabel("Account " + account.name + ", " + account.id)
            header.toolTip = [account.name, detail].filter { !$0.isEmpty }.joined(separator: " · ")
            directoryList.addArrangedSubview(header)
            if !directoryHeaders.isEmpty { directoryList.setCustomSpacing(10, after: directoryList.arrangedSubviews[directoryList.arrangedSubviews.count - 2]) }
            directoryHeaders.append((header, account.id))
            if account.rolesUnavailable {
                let missing = AWSEditorWrapLabel(wrappingLabelWithString: "The roles for this account could not be loaded.")
                missing.font = .systemFont(ofSize: 11); missing.textColor = .systemOrange; missing.fix(width: Self.listWidth - 12)
                missing.identifier = .init("aws-editor-roles-unavailable"); missing.setAccessibilityIdentifier("aws-editor-roles-unavailable")
                let line = NSStackView(views: [missing]); line.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)
                directoryList.addArrangedSubview(line); unavailableNotes.append((line, account))
            }
            for role in account.roles {
                let key = AWSProfileEditorLogic.pairKey(account.id, role)
                let row = AWSEditorPairRow(account: account, role: role, existing: directory.existing[key], name: names[key] ?? "",
                                           target: self, action: #selector(pairToggled(_:)))
                row.field.delegate = self
                if row.existing == nil, let kept = keptSelection[key] {
                    if !kept.name.isEmpty { row.field.stringValue = kept.name }
                    row.check.state = kept.checked ? .on : .off; row.field.isHidden = !kept.checked
                }
                directoryList.addArrangedSubview(row.view)
                pairRows.append(row)
            }
        }
        // With a single choice there is nothing to decide.
        let fresh = pairRows.filter { $0.existing == nil }
        if fresh.count == 1, pairRows.count == 1 { fresh[0].check.state = .on; fresh[0].field.isHidden = false }
        if trimmed(profilesRegionBox).isEmpty {
            let record = AWSEditorSignIn.find(directorySignInID, in: host.catalog())
            profilesRegionBox.stringValue = commonRegion(record?.profileIDs ?? []) ?? record?.region ?? ""
        }
        filterField.stringValue = ""
    }

    private func buildDirectory() {
        heading.stringValue = "Add Profiles from " + directoryTitle
        cancel.title = addingSignIn && directoryState == .loaded ? "Not Now" : "Cancel"
        func status(_ text: String, working: Bool = false) -> NSView {
            directoryStatus.stringValue = text
            guard working else { return directoryStatus }
            let progress = NSProgressIndicator(); progress.style = .spinning; progress.controlSize = .small; progress.startAnimation(nil)
            progress.setAccessibilityLabel("Loading")
            let line = NSStackView(views: [progress, directoryStatus]); line.orientation = .horizontal; line.spacing = 8; line.alignment = .centerY
            return line
        }
        switch directoryState {
        case .loading:
            primary.title = "Add Profiles"
            setBody([status("Loading your AWS accounts and roles…", working: true)])
        case .empty:
            primary.title = "Check Again"
            setBody([status("AWS did not list any accounts or roles for this sign-in. Ask your AWS administrator to give you access in IAM Identity Center, then check again.")])
        case .signInRequired:
            primary.title = "Sign In"
            setBody([status("Sign in to “" + directoryTitle + "” to see the accounts and roles you can add."),
                     note(directoryError.isEmpty ? "Your browser opens so you can sign in to AWS." : directoryError)])
        case .failed:
            primary.title = "Try Again"
            setBody([status(directoryError.isEmpty ? "Your accounts could not be loaded." : directoryError)])
        case .loaded:
            var views: [NSView] = [note("Choose the accounts and roles to add. Each one becomes a profile you can use with --profile in AWS commands.")]
            let tools = NSStackView(views: [selectAll, selectNone]); tools.orientation = .horizontal; tools.spacing = 6
            if pairRows.count > 10 {
                filterField.removeFromSuperview(); tools.insertArrangedSubview(filterField, at: 0)
                filterField.setContentHuggingPriority(.init(1), for: .horizontal)
                tools.widthAnchor.constraint(equalToConstant: Self.inner).isActive = true
            } else { filterField.removeFromSuperview() }
            let region: NSGridView = grid([("Default Region:", profilesRegionBox, "Optional. Applies to the profiles you add.")])
            views += [tools, directoryScroll]
            if directoryIncomplete {
                directoryNote.stringValue = "This list is incomplete. AWS did not return every account or role."
                let spacer = NSView(); spacer.setContentHuggingPriority(.init(1), for: .horizontal)
                let line = NSStackView(views: [directoryNote, spacer, loadAgain]); line.orientation = .horizontal; line.spacing = 8; line.alignment = .centerY
                line.widthAnchor.constraint(equalToConstant: Self.inner).isActive = true
                views.append(line)
            }
            views.append(region)
            setBody(views)
            applyFilter()
        }
    }

    private func visible(_ row: AWSEditorPairRow) -> Bool {
        let terms = filterField.stringValue.lowercased().split(separator: " ")
        guard !terms.isEmpty, filterField.superview != nil else { return true }
        let text = [row.account.name, row.account.id, row.account.email, row.role, row.existing ?? row.name].joined(separator: " ").lowercased()
        return terms.allSatisfy { text.contains($0) }
    }

    private func applyFilter() {
        var shown: Set<String> = []
        for row in pairRows {
            let show = visible(row); row.view.isHidden = !show
            if show { shown.insert(row.account.id) }
        }
        let terms = filterField.superview == nil ? [] : filterField.stringValue.lowercased().split(separator: " ")
        for note in unavailableNotes {
            let text = [note.account.name, note.account.id, note.account.email].joined(separator: " ").lowercased()
            let show = terms.allSatisfy { text.contains($0) }; note.view.isHidden = !show
            if show { shown.insert(note.account.id) }
        }
        for header in directoryHeaders { header.view.isHidden = !shown.contains(header.accountID) }
        let selectable = pairRows.filter { $0.existing == nil && visible($0) }
        selectAll.isEnabled = selectable.contains { !$0.isChecked }; selectNone.isEnabled = selectable.contains(where: \.isChecked)
    }

    @objc func pairToggled(_ sender: NSButton) {
        guard let row = pairRows.first(where: { $0.check === sender }), row.existing == nil else { return }
        row.field.isHidden = sender.state != .on
        serviceError = nil; notice = nil; applyFilter(); validate()
        if sender.state == .on { reveal(row, focus: true) }
    }

    private func setSelection(_ on: Bool) {
        for row in pairRows where row.existing == nil && visible(row) { row.check.state = on ? .on : .off; row.field.isHidden = !on }
        serviceError = nil; notice = nil; applyFilter(); validate(); revealFirstError()
    }
    @objc func loadAgainClicked(_ sender: Any?) { guard !busy else { return }; loadDirectory() }
    @objc func selectAllClicked(_ sender: Any?) { setSelection(true) }
    @objc func selectNoneClicked(_ sender: Any?) { setSelection(false) }

    private func addSelectedProfiles() {
        let region = trimmed(profilesRegionBox)
        let profiles: [[String: Any]] = pairRows.filter(\.isChecked).map { row in
            var value: [String: Any] = ["name": row.name, "accountId": row.account.id, "roleName": row.role]
            if !region.isEmpty { value["region"] = region }
            return value
        }
        guard !profiles.isEmpty else { return }
        setBusy(true)
        send("aws.profile.add", ["signInId": directorySignInID, "profiles": profiles], late: { [weak self] in self?.changedLate($0) }) { [weak self] result in
            guard let self else { return }
            if let error = result["error"] as? String { self.fail(error); return }
            self.host.changed(); self.close()
        }
    }

    private func signInForDirectory() {
        guard let record = AWSEditorSignIn.find(directorySignInID, in: host.catalog()), !record.start.isEmpty else {
            fail("This sign-in is no longer in the AWS configuration on this Mac. Close this sheet and try again."); return
        }
        startSignIn(record.start, target: .signIn(record.id), returnTo: .directory, failure: "AWS did not confirm the sign-in. Try again.") { [weak self] in
            self?.show(.directory); self?.loadDirectory()
        }
    }

    // MARK: Edit a sign-in

    private func saveSignInEdit() {
        guard let original = editingSignIn else { return }
        let name = trimmed(signInNameField), url = signInURL(), region = trimmed(ssoRegionBox)
        urlField.stringValue = url
        setBusy(true)
        send("aws.signIn.save", ["id": original.id, "name": name, "startURL": url, "region": region], late: { [weak self] in self?.changedLate($0) }) { [weak self] result in
            guard let self else { return }
            if let error = result["error"] as? String { self.fail(error); return }
            self.host.changed(); self.close()
        }
    }

    // MARK: Edit a profile

    private func aliases(_ row: AWSProfilePresentation) -> [ProfileOriginal] {
        let raw = (host.catalog()["profiles"] as? [[String: Any]] ?? []).filter { $0["id"] as? String == row.id }
        return row.localNames.map { name in
            let match = raw.first { $0["name"] as? String == name }
            return ProfileOriginal(id: row.id, name: name, region: match?["region"] as? String ?? row.descriptor.region,
                                   accountID: row.descriptor.accountID, roleName: row.descriptor.roleName, sso: row.descriptor.kind == "sso")
        }
    }

    private func missing(_ name: String) {
        alert("“" + name + "” is no longer on this Mac", "This profile is not in the AWS configuration on this Mac any more. Nothing was changed.")
    }

    private func beginProfileEdit(_ profileID: String, name: String? = nil) {
        guard let row = AWSProfilePresentation.rows(catalog: host.catalog()).first(where: { $0.id == profileID }) else {
            if let name { missing(name) }
            return
        }
        guard row.hasLocalProfile, !row.isInstalled else {
            alert("“" + row.name + "” can’t be edited on this Mac",
                  row.isInstalled ? "This profile uses access shared from another Mac, so TerminalDB manages its settings. Edit the profile on the Mac that shares it."
                                  : "This profile is not in the AWS configuration on this Mac."); return
        }
        var choices = aliases(row)
        if let name {
            choices = choices.filter { $0.name == name }
            guard !choices.isEmpty else { missing(name); return }
        }
        reset(); profileAliases = choices
        aliasPopup.removeAllItems(); aliasPopup.addItems(withTitles: profileAliases.map(\.name))
        loadAlias(0)
        show(.editProfile); guard present() else { return }
        guard row.descriptor.kind == "sso" else { return }
        let signIn = AWSEditorSignIn.all(host.catalog()).first { $0.kind == "sso" && $0.profileIDs.contains(profileID) }
        guard let signIn, signIn.state == "signedIn" else {
            setIdentityHint("Sign in to choose from your accounts and roles. You can also type them."); return
        }
        setIdentityHint("Loading your accounts and roles…")
        send("aws.sso.directory", ["id": signIn.id]) { [weak self] result in
            guard let self, self.step == .editProfile else { return }
            let directory = AWSDirectory(reply: result)
            if result["error"] == nil, result["code"] == nil, directory.pairCount > 0 {
                self.editDirectory = directory
                self.setIdentityHint(directory.incomplete ? "AWS did not return every account or role, so this list may be incomplete." : "")
                self.applyDirectoryChoices(adopt: true)
            } else {
                self.setIdentityHint(result["code"] as? String == "signInRequired"
                    ? "Sign in to choose from your accounts and roles. You can also type them."
                    : "Your accounts could not be loaded. Type the account ID and role name.")
            }
            self.validate()
        }
    }

    private func loadAlias(_ index: Int) {
        guard profileAliases.indices.contains(index) else { return }
        let original = profileAliases[index]; profileOriginal = original
        aliasPopup.selectItem(at: index)
        profileNameField.stringValue = original.name; profileRegionBox.stringValue = original.region
        accountField.stringValue = original.accountID; roleField.stringValue = original.roleName
        if usesDirectoryChoices { fillAccounts(selecting: original.accountID, role: original.roleName) }
    }

    @objc func aliasChosen(_ sender: Any?) {
        serviceError = nil; loadAlias(aliasPopup.indexOfSelectedItem); validate()
    }

    var currentAccountID: String {
        usesDirectoryChoices ? (accountPopup.selectedItem?.representedObject as? String ?? "") : trimmed(accountField)
    }
    var currentRoleName: String {
        usesDirectoryChoices ? (rolePopup.selectedItem?.representedObject as? String ?? "") : trimmed(roleField)
    }

    // Shows pop-up choices once the directory is known, and the typed fields
    // otherwise. Whatever was typed is carried into the pop-ups.
    private func applyDirectoryChoices(adopt: Bool = false) {
        if adopt, editDirectory != nil {
            let account = trimmed(accountField), role = trimmed(roleField)
            usesDirectoryChoices = true
            fillAccounts(selecting: account, role: role)
        }
        accountField.isHidden = usesDirectoryChoices; roleField.isHidden = usesDirectoryChoices
        accountPopup.isHidden = !usesDirectoryChoices; rolePopup.isHidden = !usesDirectoryChoices
        identityRow?.isHidden = identityHint.stringValue.isEmpty
        resize()
    }

    private func setIdentityHint(_ text: String) {
        identityHint.stringValue = text; identityRow?.isHidden = text.isEmpty; resize()
    }

    private func fillAccounts(selecting accountID: String, role: String) {
        guard let directory = editDirectory else { return }
        accountPopup.removeAllItems()
        if !accountID.isEmpty, !directory.accounts.contains(where: { $0.id == accountID }) {
            accountPopup.addItem(withTitle: accountID + " (current)"); accountPopup.lastItem?.representedObject = accountID
        }
        for account in directory.accounts {
            accountPopup.addItem(withTitle: account.name == account.id ? account.id : account.name + " (" + account.id + ")")
            accountPopup.lastItem?.representedObject = account.id
        }
        if let index = accountPopup.itemArray.firstIndex(where: { $0.representedObject as? String == accountID }) { accountPopup.selectItem(at: index) }
        fillRoles(selecting: role)
    }

    private func fillRoles(selecting role: String) {
        let account = accountPopup.selectedItem?.representedObject as? String ?? ""
        var roles = editDirectory?.accounts.first { $0.id == account }?.roles ?? []
        // Keep the configured role selectable, even when AWS no longer lists it.
        if let original = profileOriginal, original.accountID == account, !original.roleName.isEmpty, !roles.contains(original.roleName) { roles.insert(original.roleName, at: 0) }
        if !role.isEmpty, !roles.contains(role), editDirectory?.accounts.contains(where: { $0.id == account }) != true { roles.insert(role, at: 0) }
        rolePopup.removeAllItems()
        for value in roles { rolePopup.addItem(withTitle: value); rolePopup.lastItem?.representedObject = value }
        if let index = roles.firstIndex(of: role) { rolePopup.selectItem(at: index) }
    }

    @objc func accountChosen(_ sender: Any?) {
        serviceError = nil; fillRoles(selecting: currentRoleName); validate()
    }
    @objc func roleChosen(_ sender: Any?) { serviceError = nil; validate() }

    // Only what differs from the configuration is sent.
    func profileChanges() -> [String: Any] {
        guard let original = profileOriginal else { return [:] }
        var changes: [String: Any] = [:]
        let name = trimmed(profileNameField), region = trimmed(profileRegionBox)
        if name != original.name { changes["name"] = name }
        if region != original.region { changes["region"] = region }
        if original.sso {
            if currentAccountID != original.accountID { changes["accountId"] = currentAccountID }
            if currentRoleName != original.roleName { changes["roleName"] = currentRoleName }
        }
        return changes
    }

    private func saveProfileEdit() {
        guard let original = profileOriginal else { return }
        let changes = profileChanges()
        guard !changes.isEmpty else { return }
        setBusy(true)
        send("aws.profile.update", ["profileId": original.id, "name": original.name, "changes": changes], late: { [weak self] in self?.changedLate($0) }) { [weak self] result in
            guard let self else { return }
            if let error = result["error"] as? String { self.fail(error); return }
            self.host.changed(); self.close()
        }
    }

    // MARK: Delete a profile

    private func confirmProfileDelete(_ profileID: String, name: String? = nil) {
        let catalog = host.catalog()
        guard let row = AWSProfilePresentation.rows(catalog: catalog).first(where: { $0.id == profileID }) else {
            if let name { missing(name) }
            return
        }
        var names = row.installedNames.isEmpty ? row.localNames : Array(Set(row.installedNames + row.localNames)).sorted()
        if let name {
            guard names.contains(name) else { missing(name); return }
            names = [name]
        }
        guard let first = names.first else {
            alert("“" + row.name + "” is not on this Mac", "This profile is offered by another Mac and has not been added to the AWS configuration on this Mac, so there is nothing to delete."); return
        }
        var chooser: NSPopUpButton?
        if names.count > 1 {
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26)); popup.addItems(withTitles: names)
            popup.setAccessibilityLabel("Profile to delete"); chooser = popup
        }
        let shared = (catalog["sources"] as? [String] ?? []).contains(profileID)
        let title = names.count > 1 ? "Delete a profile for this account and role?" : "Delete the profile “" + first + "”?"
        let text = (names.count > 1 ? "More than one profile on this Mac uses this account and role. Choose the one to delete. " : "") +
            "TerminalDB removes the profile’s section from the AWS configuration on this Mac and " + Self.backupPhrase + ". " +
            (shared ? "Sharing of this profile with your approved Macs stops. " : "If this profile is shared, sharing of it stops. ") +
            "Credentials already copied to other Macs or tools stay valid until AWS expires them. Other profiles and the sign-in are not changed."
        alert(title, text, buttons: ["Delete Profile", "Cancel"], destructive: true, accessory: backupAccessory(chooser)) { [weak self] choice in
            guard choice == 0 else { return }
            self?.sendDelete("aws.profile.delete", ["profileId": profileID, "name": chooser?.titleOfSelectedItem ?? first], failure: "The profile could not be deleted")
        }
    }
}
