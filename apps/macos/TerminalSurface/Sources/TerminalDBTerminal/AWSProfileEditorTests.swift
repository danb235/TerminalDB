import AppKit

// Drives the AWS management sheets through their testing hooks. No sheet is
// presented, no service is contacted, and every identity is a fixture.
private final class AWSProfileEditorFixture {
    var catalog: [String: Any]
    var canMutate = true
    var sent: [(String, [String: Any])] = []
    var replies: [String: [String: Any]] = [:]
    var held: Set<String> = []
    var pending: [(String, ([String: Any]) -> Void)] = []
    var changed = 0
    var alerts: [AWSProfileEditor.AlertRequest] = []
    var alertChoice: Int? = 0
    var sheets: [NSWindow] = []
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    private(set) var editor: AWSProfileEditor!

    init(catalog: [String: Any]) {
        self.catalog = catalog
        editor = AWSProfileEditor(host: .init(
            window: { nil },
            catalog: { [unowned self] in self.catalog },
            canMutate: { [unowned self] in self.canMutate },
            send: { [unowned self] operation, payload, completion in
                self.sent.append((operation, payload))
                if self.held.contains(operation) { self.pending.append((operation, completion)); return }
                completion(self.replies[operation] ?? ["accepted": true])
            },
            changed: { [unowned self] in self.changed += 1 }))
        editor.presentForTesting = { [unowned self] in self.sheets.append($0) }
        editor.alertForTesting = { [unowned self] request in self.alerts.append(request); return self.alertChoice }
        editor.clockForTesting = { [unowned self] in self.now }
    }

    func release(_ operation: String, _ reply: [String: Any]) {
        guard let index = pending.firstIndex(where: { $0.0 == operation }) else { return }
        pending.remove(at: index).1(reply)
    }
    func type(_ field: NSTextField, _ text: String) { field.stringValue = text; editor.edited(field) }
    func setSignIn(_ id: String, _ change: (inout [String: Any]) -> Void) {
        var all = catalog["signIns"] as? [[String: Any]] ?? []
        for index in all.indices where all[index]["id"] as? String == id { change(&all[index]) }
        catalog["signIns"] = all
    }
    func count(_ operation: String) -> Int { sent.filter { $0.0 == operation }.count }
    func last(_ operation: String) -> [String: Any]? { sent.last { $0.0 == operation }?.1 }
}

@objc(TDBAWSProfileEditorTests)
public final class TDBAWSProfileEditorTests: NSObject {
    @objc public static func runSelfTests() -> Bool {
        guard Thread.isMainThread else { return false }
        var checks = 0
        var failed = 0
        var scale: CGFloat = 1
        defer { AWSProfileEditor.textScaleForTesting = 1 }
        let keepGoing: Bool = ProcessInfo.processInfo.environment["TERMINALDB_SELFTEST_KEEP_GOING"] == "1"
        do {
            // With TERMINALDB_SELFTEST_KEEP_GOING=1 a failed check is reported and
            // the run goes on, so one run on another system lists every failure.
            func check(_ condition: Bool, _ detail: String) throws {
                if condition { checks += 1; return }
                let where_: String = scale == 1 ? "" : " (text scale " + String(Double(scale)) + ")"
                guard keepGoing else { throw PeerFailure("AWS profile editor: " + detail + where_) }
                failed += 1
                FileHandle.standardError.write(Data(("AWS profile editor regression failed: " + detail + where_ + "\n").utf8))
            }
            func same(_ a: [String: Any]?, _ b: [String: Any]) -> Bool { a.map { NSDictionary(dictionary: $0).isEqual(to: b) } ?? false }
            func object(_ profile: AWSProfileDescriptor) throws -> [String: Any] {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as! [String: Any]
            }
            typealias Logic = AWSProfileEditorLogic
            // The whole run repeats with wider and taller text, standing in for other system fonts.
            let scales: [CGFloat] = [1, 1.08, 1.3]
            for current in scales {
            scale = current; AWSProfileEditor.textScaleForTesting = current

            // Pasted portal addresses.
            try check(Logic.normalizedStartURL("https://d-1234567890.awsapps.com/start") == "https://d-1234567890.awsapps.com/start", "canonical start URL is kept")
            try check(Logic.normalizedStartURL("https://acme.awsapps.com/start/#/") == "https://acme.awsapps.com/start", "portal fragment is removed")
            try check(Logic.normalizedStartURL("  acme.awsapps.com  ") == "https://acme.awsapps.com/start", "bare portal host gains scheme and path")
            try check(Logic.normalizedStartURL("HTTPS://Acme.AWSapps.com/start/?tab=accounts#/") == "https://acme.awsapps.com/start", "case, query and slash are normalized")
            try check(Logic.normalizedStartURL("https://ssoins-1234abcd.portal.us-west-2.app.aws/") == "https://ssoins-1234abcd.portal.us-west-2.app.aws", "new portal address is kept")
            for bad in ["", "http://acme.awsapps.com/start", "not a url", "https://user:secret@acme.awsapps.com/start", "https://localhost", "ftp://acme.awsapps.com"] {
                try check(Logic.normalizedStartURL(bad) == nil, "invalid start URL is rejected: " + bad)
            }
            try check(Logic.regionHint(startURL: "https://ssoins-1234abcd.portal.us-west-2.app.aws") == "us-west-2" && Logic.regionHint(startURL: "https://acme.awsapps.com/start") == nil, "region hint only from regional portals")
            try check(Logic.signInName(startURL: "https://d-1234567890.awsapps.com/start") == "d-1234567890" && Logic.signInName(startURL: "https://acme.awsapps.com/start") == "acme", "sign-in name from subdomain")
            try check(Logic.signInName(startURL: "https://acme.awsapps.com/start", taken: ["acme", "ACME-2"]) == "acme-3", "derived sign-in name avoids existing ones")
            try check(Logic.slug("Acme Prod (EU)") == "acme-prod-eu" && Logic.slug("Café Ünité") == "cafe-unite" && Logic.slug("  ") == "", "account slugs")
            try check(Logic.slug("AWSAdministratorAccess", splitWords: true) == "aws-administrator-access" && Logic.slug("ReadOnlyAccess", splitWords: true) == "read-only-access", "role slugs split words")

            // Names and regions.
            try check(Logic.nameProblem("", noun: "profile", taken: []) != nil && Logic.nameProblem("ok-name_1.2", noun: "profile", taken: []) == nil, "name presence")
            for bad in ["bad name", "[x]", "-lead", "a/b", String(repeating: "a", count: 65)] {
                try check(Logic.nameProblem(bad, noun: "profile", taken: []) == Logic.nameRule, "name rule: " + bad)
            }
            try check(Logic.nameProblem("taken", noun: "profile", taken: ["taken"])?.contains("already exists") == true, "name collision")
            try check(Logic.nameProblem("legacy name", noun: "profile", taken: ["legacy name"], original: "legacy name") == nil, "an unchanged older name stays valid")
            try check(Logic.validRegion("us-east-1") && Logic.validRegion("us-gov-west-1") && !Logic.validRegion("US-EAST-1") && !Logic.validRegion("virginia") && !Logic.validRegion(""), "region rule")
            try check(Logic.regions.allSatisfy(Logic.validRegion) && Set(Logic.regions).count == Logic.regions.count, "offered regions are valid and unique")
            try check(Logic.validAccountID("111111111111") && !Logic.validAccountID("1111") && !Logic.validAccountID("11111111111a"), "account id rule")

            // Default profile names.
            let acmeProd = AWSDirectoryAccount(id: "111111111111", name: "Acme Prod", email: "", roles: ["AdministratorAccess", "Developer", "ReadOnlyAccess"])
            let acmeDev = AWSDirectoryAccount(id: "222222222222", name: "Acme Dev", email: "", roles: ["Developer"])
            let acmeDevTwin = AWSDirectoryAccount(id: "333333333333", name: "Acme Dev", email: "", roles: ["Developer"])
            let unnamed = AWSDirectoryAccount(id: "444444444444", name: "!!!", email: "", roles: ["Developer"])
            let defaults = Logic.defaultProfileNames(accounts: [acmeProd, acmeDev, acmeDevTwin, unnamed],
                existing: [Logic.pairKey("111111111111", "Developer")], taken: ["acme-prod-administrator-access", "engineering"])
            try check(defaults[Logic.pairKey("111111111111", "Developer")] == nil && defaults.count == 5, "existing pairs get no default name")
            try check(defaults[Logic.pairKey("111111111111", "AdministratorAccess")] == "acme-prod-administrator-access-2", "taken default gains a number")
            try check(defaults[Logic.pairKey("111111111111", "ReadOnlyAccess")] == "acme-prod-read-only-access", "role is appended when an account has several")
            try check(defaults[Logic.pairKey("222222222222", "Developer")] == "acme-dev" && defaults[Logic.pairKey("333333333333", "Developer")] == "acme-dev-developer", "single role uses the account name, and a twin account adds the role")
            try check(defaults[Logic.pairKey("444444444444", "Developer")] == "444444444444", "an unusable account name falls back to the account id")
            try check(Set(defaults.values).count == defaults.count && defaults.values.allSatisfy { Logic.nameProblem($0, noun: "profile", taken: ["acme-prod-administrator-access", "engineering"]) == nil }, "defaults are valid and unique")

            // Directory replies.
            let parsed = AWSDirectory(reply: [
                "accounts": [["accountId": "222222222222", "accountName": "Zeta", "email": "z@example.com", "roles": ["B", "A", "A"]],
                             ["accountId": "111111111111", "accountName": "alpha", "roles": ["Only"]],
                             ["accountId": "bad", "accountName": "Bad", "roles": ["X"]],
                             ["accountId": "333333333333", "accountName": "", "roles": [String]()]],
                "existing": [["accountId": "111111111111", "roleName": "Only", "profileName": "alpha"]]])
            try check(parsed.accounts.map(\.name) == ["alpha", "Zeta"] && parsed.accounts[1].roles == ["A", "B"] && parsed.pairCount == 3 && parsed.existing == [Logic.pairKey("111111111111", "Only"): "alpha"], "directory replies are cleaned and sorted")

            // Fixture catalog: one SSO sign-in with two profiles, one console sign-in.
            let sessionID = String(repeating: "a", count: 64), emptySessionID = String(repeating: "b", count: 64)
            let engineering = AWSProfileDescriptor(name: "engineering", kind: "sso", region: "us-west-2", ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1", accountID: "111111111111", roleName: "Developer", ssoSessionName: "workspace-sso")
            let production = AWSProfileDescriptor(name: "production", kind: "sso", region: "us-west-2", ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1", accountID: "222222222222", roleName: "Developer", ssoSessionName: "workspace-sso")
            let personal = AWSProfileDescriptor(name: "personal", kind: "login", region: "eu-west-1", loginSession: "arn:aws:iam::333333333333:user/pat")
            let start = 1_800_000_000.0
            let base: [String: Any] = [
                "profiles": try [object(engineering), object(production), object(personal)],
                "configuredProfileIDs": [engineering.id, production.id, personal.id],
                "localProfileNames": ["engineering", "production", "personal"],
                "accounts": [[String: Any]](), "installed": [[String: Any]](), "sources": [production.id],
                "configWritable": true, "configIssue": "",
                "signIns": [
                    ["id": sessionID, "kind": "sso", "name": "workspace-sso", "detail": "example.awsapps.com", "startURL": "https://example.awsapps.com/start",
                     "region": "us-east-1", "profileIds": [engineering.id, production.id].sorted(), "state": "signedIn", "signedInAt": start - 3600,
                     "editable": true, "start": ["profileId": engineering.id]],
                    ["id": emptySessionID, "kind": "sso", "name": "spare-sso", "detail": "spare.awsapps.com", "startURL": "https://spare.awsapps.com/start",
                     "region": "eu-west-1", "profileIds": [String](), "state": "signedOut", "editable": true, "start": ["ssoSession": "spare-sso"]],
                    ["id": personal.id, "kind": "console", "name": "personal", "detail": "pat", "startURL": "", "region": "",
                     "profileIds": [personal.id], "state": "signedOut", "editable": true, "start": ["profileId": personal.id]],
                ] as [[String: Any]],
            ]
            let attempt = "00000000-0000-4000-8000-000000000001"

            // The wait state machine, on catalog snapshots alone.
            func snapshot(_ state: String, signedInAt: Double? = nil, running: String = "") -> [String: Any] {
                var value: [String: Any] = ["id": sessionID, "kind": "sso", "name": "workspace-sso", "state": state]
                if let signedInAt { value["signedInAt"] = signedInAt }
                return ["signIns": [value], "signInAttempt": running]
            }
            let began = Date(timeIntervalSince1970: start)
            var wait = AWSSignInWait(target: .signIn(sessionID), catalog: snapshot("signedOut"), now: began)
            wait.accepted(attempt: attempt, now: began)
            try check(wait.evaluate(catalog: snapshot("signedOut"), now: began.addingTimeInterval(1)) == .waiting(stalled: false), "wait starts quietly")
            try check(wait.evaluate(catalog: snapshot("signingIn"), now: began.addingTimeInterval(2)) == .waiting(stalled: false) && wait.sawActive, "running sign-in is observed")
            try check(wait.evaluate(catalog: snapshot("signedIn", signedInAt: start + 3), now: began.addingTimeInterval(3)) == .signedIn, "wait succeeds when the sign-in reads signed in")
            wait = AWSSignInWait(target: .signIn(sessionID), catalog: snapshot("signedOut"), now: began); wait.accepted(attempt: attempt, now: began)
            try check(wait.evaluate(catalog: snapshot("signedOut", running: attempt), now: began.addingTimeInterval(1)) == .waiting(stalled: false) && wait.sawActive, "the attempt id also marks a running sign-in")
            try check(wait.evaluate(catalog: snapshot("signedOut"), now: began.addingTimeInterval(2)) == .waiting(stalled: false), "one idle snapshot is not yet a failure")
            try check(wait.evaluate(catalog: snapshot("signedOut"), now: began.addingTimeInterval(3)) == .failed, "a sign-in that ended signed out failed")
            wait = AWSSignInWait(target: .signIn(sessionID), catalog: snapshot("signedIn", signedInAt: start - 3600), now: began); wait.accepted(attempt: attempt, now: began)
            try check(wait.evaluate(catalog: snapshot("signedIn", signedInAt: start - 3600), now: began.addingTimeInterval(1)) == .waiting(stalled: false), "an older signed-in reading is not this attempt's success")
            try check(wait.evaluate(catalog: snapshot("signedIn", signedInAt: start + 30), now: began.addingTimeInterval(31)) == .signedIn, "a newer sign-in time is success")
            wait = AWSSignInWait(target: .signIn(sessionID), catalog: snapshot("signedOut"), now: began); wait.accepted(attempt: attempt, now: began)
            // A catalog without the attempt key (an older service) gives no evidence that the attempt ended.
            var silent = snapshot("signedOut"); silent["signInAttempt"] = nil
            try check(wait.evaluate(catalog: silent, now: began.addingTimeInterval(21)) == .waiting(stalled: true), "an unobserved sign-in without evidence is reported as still waiting, not failed")
            try check(wait.evaluate(catalog: silent, now: began.addingTimeInterval(600)) == .timedOut, "wait times out")
            // A sign-in that ends before it is ever seen running.
            func ended(_ state: String = "signedOut", profile: String = "", running: String = "") -> [String: Any] {
                var value = snapshot(state, running: running); value["signInProfile"] = profile; return value
            }
            wait = AWSSignInWait(target: .signIn(sessionID), catalog: snapshot("signedOut"), now: began); wait.accepted(attempt: attempt, now: began)
            try check(wait.evaluate(catalog: ended(), now: began.addingTimeInterval(1)) == .waiting(stalled: false) && wait.evaluate(catalog: ended(), now: began.addingTimeInterval(3)) == .waiting(stalled: false), "a snapshot that may predate the start is not read as the end")
            try check(wait.evaluate(catalog: ended(), now: began.addingTimeInterval(4)) == .waiting(stalled: false) && wait.evaluate(catalog: ended(), now: began.addingTimeInterval(5)) == .failed, "a fast failure is detected within seconds from the cleared attempt")
            wait = AWSSignInWait(target: .signIn(sessionID), catalog: snapshot("signedOut"), now: began); wait.accepted(attempt: attempt, now: began)
            try check(wait.evaluate(catalog: ended(), now: began.addingTimeInterval(30), fresh: false) == .waiting(stalled: true) && wait.evaluate(catalog: ended(), now: began.addingTimeInterval(31), fresh: false) == .waiting(stalled: true), "an out-of-date catalog never fails the attempt")
            try check(wait.evaluate(catalog: ended(profile: "other", running: "00000000-0000-4000-8000-000000000009"), now: began.addingTimeInterval(32)) == .waiting(stalled: true), "another running sign-in is not evidence about this one")
            wait = AWSSignInWait(target: .signIn(sessionID), catalog: snapshot("signedIn", signedInAt: start - 3600), now: began); wait.accepted(attempt: attempt, now: began)
            _ = wait.evaluate(catalog: ended("signedIn"), now: began.addingTimeInterval(5))
            try check(wait.evaluate(catalog: { var value = snapshot("signedIn", signedInAt: start + 2); value["signInProfile"] = ""; return value }(), now: began.addingTimeInterval(6)) == .signedIn, "a fast success is still decided from the sign-in's state and time")
            wait = AWSSignInWait(target: .console("sandbox"), catalog: [:], now: began); wait.accepted(attempt: attempt, now: began)
            try check(wait.evaluate(catalog: [:], now: began.addingTimeInterval(1)) == .waiting(stalled: false), "a console profile may not be listed yet")
            try check(wait.evaluate(catalog: ["signIns": [["id": "x", "kind": "console", "name": "sandbox", "state": "signedIn"]]], now: began.addingTimeInterval(2)) == .signedIn, "a console profile that appears signed in is success")

            func allSubviews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allSubviews) }
            let snapshotDirectory = ProcessInfo.processInfo.environment["TERMINALDB_AWS_EDITOR_SNAPSHOTS"]
            // Geometry, keyboard and accessibility of whatever the sheet shows now.
            func inspect(_ fixture: AWSProfileEditorFixture, _ name: String) throws {
                guard let sheet = fixture.editor.sheet, let content = sheet.contentView else { throw PeerFailure("AWS profile editor: no sheet for " + name) }
                content.layoutSubtreeIfNeeded()
                try check(abs(sheet.contentRect(forFrameRect: sheet.frame).width - 440) < 1 && content.bounds.height >= 100, "sheet fits the narrow Accounts width: " + name)
                try check(fixture.editor.primary.keyEquivalent == "\r" && fixture.editor.cancel.keyEquivalent == "\u{1b}", "Return and Escape: " + name)
                var placed: [(NSControl, NSRect)] = []
                for view in allSubviews(content) where !view.isHiddenOrHasHiddenAncestor {
                    guard let control = view as? NSControl, !(control is NSScroller) else { continue }
                    // Alignment rects: on macOS 15 and earlier a button's frame is wider
                    // than what it draws, and neighbouring frames overlap by design.
                    var frame = control.convert(control.alignmentRect(forFrame: control.bounds), to: content)
                    // Rows scrolled out of view are not on screen: compare only what the list shows.
                    if let clip = control.enclosingScrollView?.contentView { frame = frame.intersection(clip.convert(clip.bounds, to: content)) }
                    if frame.isNull || frame.isEmpty { continue }
                    for (other, otherFrame) in placed where !control.isDescendant(of: other) && !other.isDescendant(of: control) {
                        let overlap = frame.intersection(otherFrame)
                        try check(overlap.isNull || overlap.width < 1 || overlap.height < 1, "controls do not overlap: " + name)
                    }
                    placed.append((control, frame))
                    if let text = control as? NSTextField, !text.stringValue.isEmpty, let cell = text.cell, !text.isEditable || text is AWSEditorNameField {
                        let truncates = [.byTruncatingTail, .byTruncatingMiddle, .byTruncatingHead].contains(cell.lineBreakMode)
                        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: text.bounds.width, height: 10_000))
                        // Wrapped text is whole when its height fits: the width a wrapping
                        // cell reports can pass its bounds by its bezel on older systems.
                        let cut = !cell.wraps && needed.width > text.bounds.width + 1.5
                        var numbers: String = " [" + (text.identifier?.rawValue ?? "") + " “" + String(text.stringValue.prefix(28)) + "”"
                        numbers += " needs " + String(Double(needed.width)) + " x " + String(Double(needed.height))
                        numbers += ", has " + String(Double(text.bounds.width)) + " x " + String(Double(text.bounds.height))
                        numbers += ", line break mode " + String(cell.lineBreakMode.rawValue) + ", wraps " + String(cell.wraps) + "]"
                        try check(needed.height <= text.bounds.height + 1.5 && (!cut || truncates), "text is never clipped without an ellipsis: " + name + numbers)
                        if cut { try check(text.toolTip?.isEmpty == false, "shortened text keeps its whole value in a tooltip: " + name) }
                    }
                    if let button = control as? NSButton, !(control is NSPopUpButton) {
                        let need: CGFloat = button.intrinsicContentSize.width
                        let have: CGFloat = button.alignmentRect(forFrame: button.frame).width
                        let shortens: Bool = button.lineBreakMode == .byTruncatingMiddle && button.toolTip?.isEmpty == false
                        let fits: Bool = need <= have + 0.5 || shortens
                        try check(fits, "a button's title fits: " + name + " [" + button.title + " needs " + String(Double(need)) + ", has " + String(Double(have)) + "]")
                    }
                    if let popup = control as? NSPopUpButton { try check(popup.toolTip == popup.titleOfSelectedItem, "a pop-up shows its whole choice in a tooltip: " + name) }
                    if control.enclosingScrollView == nil {
                        try check(frame.minX >= -0.5 && frame.maxX <= content.bounds.maxX + 0.5 && frame.minY >= -0.5 && frame.maxY <= content.bounds.maxY + 0.5, "control stays inside the sheet: " + name)
                    }
                    let label = control.accessibilityLabel() ?? "", title = (control as? NSButton)?.title ?? "", text = (control as? NSTextField).map { $0.isEditable ? "" : $0.stringValue } ?? ""
                    try check(!(label + title + text).isEmpty, "every control is labelled: " + name)
                }
                guard let snapshotDirectory, scale == 1 || scale == 1.3 else { return }
                let name: String = scale == 1 ? name : name + "@1.3"
                sheet.appearance = NSAppearance(named: .darkAqua)
                guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds), let context = NSGraphicsContext(bitmapImageRep: image) else { return }
                NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
                NSColor(calibratedWhite: 0.16, alpha: 1).setFill(); content.bounds.fill()
                NSGraphicsContext.restoreGraphicsState()
                content.cacheDisplay(in: content.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snapshotDirectory).appendingPathComponent(name + ".png"))
            }

            // Guards: no mutation without permission, no form without a writable configuration.
            var fixture = AWSProfileEditorFixture(catalog: base)
            fixture.canMutate = false
            fixture.editor.addSignIn(); fixture.editor.addProfiles(signInID: sessionID); fixture.editor.editSignIn(signInID: sessionID)
            fixture.editor.deleteSignIn(signInID: sessionID); fixture.editor.editProfile(profileID: engineering.id); fixture.editor.deleteProfile(profileID: engineering.id)
            try check(fixture.sheets.isEmpty && fixture.alerts.isEmpty && fixture.sent.isEmpty && fixture.editor.sheet == nil, "nothing opens when the panel cannot mutate")
            fixture.canMutate = true; fixture.catalog["configWritable"] = false; fixture.catalog["configIssue"] = "The AWS configuration file is a symbolic link."
            fixture.editor.addSignIn(); fixture.editor.addProfiles(signInID: sessionID); fixture.editor.editSignIn(signInID: sessionID)
            fixture.editor.deleteSignIn(signInID: sessionID); fixture.editor.editProfile(profileID: engineering.id); fixture.editor.deleteProfile(profileID: engineering.id)
            try check(fixture.alerts.count == 6 && fixture.alerts.allSatisfy { $0.text == "The AWS configuration file is a symbolic link." && $0.buttons == ["OK"] } && fixture.sheets.isEmpty && fixture.sent.isEmpty, "an unwritable configuration shows its reason and no form")
            fixture.catalog["configWritable"] = nil; fixture.catalog["configIssue"] = nil; fixture.editor.addSignIn()
            try check(fixture.alerts.count == 7 && !fixture.alerts[6].text.isEmpty && fixture.sheets.isEmpty, "an older service without the writable flag is treated as not writable")

            // Add an SSO sign-in.
            fixture = AWSProfileEditorFixture(catalog: base)
            var editor = fixture.editor!
            editor.addSignIn()
            try check(fixture.sheets.count == 1 && editor.step == .choose && editor.kindSSO.state == .on && editor.primary.isEnabled && editor.primary.title == "Continue", "Add opens on the kind choice")
            try inspect(fixture, "add-choose")
            editor.addSignIn()
            try check(fixture.sheets.count == 1, "a second sheet never stacks on the first")
            editor.primaryClicked(nil)
            try check(editor.step == .sso && !editor.primary.isEnabled && editor.message.isHidden && editor.ssoRegionBox.stringValue == "us-east-1", "an empty form is disabled without an error")
            fixture.type(editor.urlField, "http://acme.awsapps.com/start")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("https"), "an invalid start URL is explained inline")
            fixture.type(editor.urlField, "https://acme.awsapps.com/start/#/")
            try check(editor.signInNameField.stringValue == "acme" && editor.primary.isEnabled && editor.message.isHidden, "the sign-in name is prefilled from the portal subdomain")
            try inspect(fixture, "add-sso")
            fixture.type(editor.signInNameField, "workspace-sso")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("already exists"), "an existing sign-in name is refused inline")
            fixture.type(editor.urlField, "https://other.awsapps.com/start")
            try check(editor.signInNameField.stringValue == "workspace-sso", "a typed name is never overwritten")
            fixture.type(editor.signInNameField, "acme"); fixture.type(editor.ssoRegionBox, "Virginia")
            try check(!editor.primary.isEnabled && editor.message.stringValue == Logic.regionRule, "an invalid region is explained inline")
            fixture.type(editor.ssoRegionBox, "eu-west-1"); fixture.type(editor.urlField, "acme.awsapps.com/start/#/")
            fixture.replies["aws.signIn.save"] = ["error": "The AWS configuration changed while saving. Try again; your edits were kept."]
            editor.primaryClicked(nil)
            try check(fixture.sent.count == 1 && fixture.sent[0].0 == "aws.signIn.save" && same(fixture.sent[0].1, ["name": "acme", "startURL": "https://acme.awsapps.com/start", "region": "eu-west-1"]), "save sends the normalized sign-in")
            try check(editor.step == .sso && editor.message.stringValue == "Another program changed the AWS configuration file while TerminalDB was saving, so nothing was written. What you entered is still here. Click Continue to try again." && editor.primary.isEnabled && editor.signInNameField.stringValue == "acme" && editor.urlField.stringValue == "https://acme.awsapps.com/start" && fixture.changed == 0, "a service error stays in the sheet with everything typed")
            try inspect(fixture, "add-sso-error")
            let newID = String(repeating: "c", count: 64)
            let newSignIn: [String: Any] = ["id": newID, "kind": "sso", "name": "acme", "detail": "acme.awsapps.com", "startURL": "https://acme.awsapps.com/start",
                                            "region": "eu-west-1", "profileIds": [String](), "state": "signedOut", "editable": true, "start": ["ssoSession": "acme"]]
            var saved = base; saved["signIns"] = (base["signIns"] as! [[String: Any]]) + [newSignIn]; saved["signInId"] = newID
            fixture.replies["aws.signIn.save"] = saved
            fixture.replies["aws.signIn.start"] = ["accepted": true, "signInAttempt": attempt]
            fixture.held = ["aws.sso.directory"]
            editor.primaryClicked(nil)
            fixture.catalog = saved
            try check(fixture.sent.map(\.0) == ["aws.signIn.save", "aws.signIn.save", "aws.signIn.start"] && same(fixture.sent[2].1, ["ssoSession": "acme"]), "sign-in starts with the new sign-in's start payload")
            try check(editor.step == .waiting && editor.waitingLabel.stringValue == "Complete the sign-in in your browser…" && editor.primary.isHidden && editor.cancel.title == "Cancel" && fixture.changed >= 1, "the browser wait is shown")
            try inspect(fixture, "add-waiting")
            fixture.setSignIn(newID) { $0["state"] = "signingIn" }; editor.waitTick()
            try check(editor.step == .waiting, "a running sign-in keeps waiting")
            // Failure returns to the form with everything typed.
            fixture.setSignIn(newID) { $0["state"] = "signedOut" }; editor.waitTick(); editor.waitTick()
            try check(editor.step == .sso && editor.message.stringValue.contains("did not confirm") && editor.urlField.stringValue == "https://acme.awsapps.com/start" && editor.signInNameField.stringValue == "acme" && editor.primary.isEnabled, "a failed sign-in explains itself and can be retried")
            editor.primaryClicked(nil)
            try check(fixture.count("aws.signIn.save") == 2 && fixture.count("aws.signIn.start") == 2 && editor.step == .waiting, "a retry with nothing changed only signs in again, without another save")
            // Cancel.
            let beforeCancel = fixture.count("aws.signIn.cancel")
            editor.cancelClicked(nil)
            try check(fixture.count("aws.signIn.cancel") == beforeCancel + 1 && same(fixture.last("aws.signIn.cancel"), ["signInAttempt": attempt]) && editor.step == .sso && editor.message.stringValue.hasPrefix("Sign-in canceled") && editor.sheet != nil, "Cancel ends exactly this attempt and returns to the form")
            // Timeout. A changed form edits the saved sign-in first and never adds a duplicate.
            fixture.type(editor.ssoRegionBox, "eu-west-2")
            editor.primaryClicked(nil)
            try check(fixture.count("aws.signIn.save") == 3 && same(fixture.last("aws.signIn.save"), ["id": newID, "name": "acme", "startURL": "https://acme.awsapps.com/start", "region": "eu-west-2"]) && editor.step == .waiting, "a retry after a change edits the saved sign-in by its id")
            fixture.now = fixture.now.addingTimeInterval(601); editor.waitTick()
            try check(editor.step == .sso && editor.message.stringValue.contains("10 minutes") && fixture.count("aws.signIn.cancel") == beforeCancel + 2, "a timeout stops the attempt and says so")
            // The service refuses to start.
            fixture.replies["aws.signIn.start"] = ["error": "Another AWS sign-in is running."]
            editor.primaryClicked(nil)
            try check(editor.step == .sso && editor.message.stringValue == "The sign-in “acme” is saved, but signing in could not start. Another AWS sign-in is running. Click Continue to sign in." && editor.primary.isEnabled && editor.primary.title == "Continue", "a refused start says the sign-in is saved and how to sign in from the sheet")
            // Cancelled before the service acknowledged the start.
            fixture.held = ["aws.sso.directory", "aws.signIn.start"]
            editor.primaryClicked(nil)
            let cancelsBefore = fixture.count("aws.signIn.cancel")
            editor.cancelClicked(nil)
            try check(fixture.count("aws.signIn.cancel") == cancelsBefore && editor.step == .sso, "an unacknowledged attempt is not cancelled blindly")
            fixture.release("aws.signIn.start", ["accepted": true, "signInAttempt": "00000000-0000-4000-8000-000000000002"])
            try check(fixture.count("aws.signIn.cancel") == cancelsBefore + 1 && same(fixture.last("aws.signIn.cancel"), ["signInAttempt": "00000000-0000-4000-8000-000000000002"]) && editor.step == .sso, "a late acknowledgement cancels exactly that attempt")
            // Success moves on to the account picker.
            fixture.held = ["aws.sso.directory"]; fixture.replies["aws.signIn.start"] = ["accepted": true, "signInAttempt": attempt]
            editor.primaryClicked(nil)
            fixture.setSignIn(newID) { $0["state"] = "signingIn" }; editor.waitTick()
            fixture.setSignIn(newID) { $0["state"] = "signedIn"; $0["signedInAt"] = fixture.now.timeIntervalSince1970 }; editor.waitTick()
            try check(editor.step == .directory && editor.directoryState == .loading && same(fixture.sent.last?.1, ["id": newID]) && fixture.sent.last?.0 == "aws.sso.directory" && !editor.primary.isEnabled, "a finished sign-in loads the accounts for that sign-in")
            try check(editor.directoryStatus.stringValue == "Loading your AWS accounts and roles…", "loading is stated")
            try inspect(fixture, "directory-loading")
            fixture.release("aws.sso.directory", ["accounts": [["accountId": "555555555555", "accountName": "Acme Sandbox", "email": "", "roles": ["Developer"]]], "existing": [[String: Any]]()])
            try check(editor.directoryState == .loaded && editor.pairRows.count == 1 && editor.pairRows[0].isChecked && editor.pairRows[0].name == "acme-sandbox" && editor.primary.title == "Add 1 Profile" && editor.primary.isEnabled && editor.cancel.title == "Not Now", "a single choice is preselected with a default name")
            try check(editor.profilesRegionBox.stringValue == "eu-west-1" && editor.filterField.superview == nil, "the default region follows the sign-in and a short list has no filter")
            try inspect(fixture, "directory-single")
            fixture.replies["aws.profile.add"] = saved
            let changedBefore = fixture.changed
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.profile.add"), ["signInId": newID, "profiles": [["name": "acme-sandbox", "accountId": "555555555555", "roleName": "Developer", "region": "eu-west-1"]]]) && editor.sheet == nil && fixture.changed == changedBefore + 1, "adding sends the chosen pairs, refreshes and closes")

            // A sign-in that is already signed in skips the browser.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            var already = saved; already["signIns"] = (base["signIns"] as! [[String: Any]]) + [newSignIn.merging(["state": "signedIn"]) { $1 }]
            fixture.replies["aws.signIn.save"] = already; fixture.held = ["aws.sso.directory"]
            editor.addSignIn(); editor.primaryClicked(nil)
            fixture.type(editor.urlField, "https://ssoins-1234abcd.portal.ap-southeast-2.app.aws")
            try check(editor.ssoRegionBox.stringValue == "ap-southeast-2" && editor.signInNameField.stringValue == "ssoins-1234abcd", "a regional portal address fills the region")
            editor.backClicked(nil)
            try check(editor.step == .choose, "Back returns to the choice")
            editor.primaryClicked(nil)
            try check(editor.urlField.stringValue == "https://ssoins-1234abcd.portal.ap-southeast-2.app.aws", "Back keeps what was typed")
            editor.primaryClicked(nil)
            try check(fixture.count("aws.signIn.start") == 0 && editor.step == .directory && fixture.sent.last?.0 == "aws.sso.directory", "an already signed-in sign-in goes straight to its accounts")
            editor.cancelClicked(nil)
            try check(editor.sheet == nil, "Cancel closes the sheet")

            // Add a console sign-in.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            editor.addSignIn(); editor.kindConsole.performClick(nil); editor.primaryClicked(nil)
            try check(editor.step == .console && editor.primary.title == "Sign In" && !editor.primary.isEnabled && editor.consoleRegionBox.stringValue == "us-west-2", "console form starts with the most used region")
            fixture.type(editor.consoleNameField, "engineering")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("already exists"), "an existing profile name is refused inline")
            fixture.type(editor.consoleNameField, "sandbox")
            try check(editor.primary.isEnabled && editor.message.isHidden, "a valid console form can be sent")
            try inspect(fixture, "add-console")
            fixture.replies["aws.console.add"] = ["error": "The AWS CLI on this Mac is too old for console sign-in."]
            editor.primaryClicked(nil)
            try check(same(fixture.sent.last?.1, ["name": "sandbox", "region": "us-west-2"]) && fixture.sent.last?.0 == "aws.console.add" && editor.step == .console && editor.message.stringValue.contains("too old") && editor.consoleNameField.stringValue == "sandbox", "a console error stays in the sheet")
            fixture.replies["aws.console.add"] = ["accepted": true, "signInAttempt": attempt, "profileName": "sandbox"]
            editor.primaryClicked(nil)
            try check(editor.step == .waiting && fixture.count("aws.console.add") == 2 && editor.waitingLabel.stringValue == "Complete the sign-in in your browser…", "console sign-in shows the same browser wait")
            // It fails once: the retry signs in to the created profile.
            let sandboxID = String(repeating: "d", count: 64)
            fixture.catalog["signIns"] = (base["signIns"] as! [[String: Any]]) + [["id": sandboxID, "kind": "console", "name": "sandbox", "detail": "", "profileIds": [sandboxID], "state": "signingIn", "editable": true, "start": ["profileId": sandboxID]]]
            fixture.catalog["localProfileNames"] = ["engineering", "production", "personal", "sandbox"]
            editor.waitTick()
            fixture.setSignIn(sandboxID) { $0["state"] = "signedOut" }; editor.waitTick(); editor.waitTick()
            try check(editor.step == .console && editor.message.stringValue.contains("did not confirm") && editor.consoleNameField.stringValue == "sandbox", "a failed console sign-in returns to the form")
            fixture.type(editor.consoleRegionBox, "us-west-2")
            try check(editor.primary.isEnabled, "the profile this sheet created does not collide with itself")
            fixture.replies["aws.signIn.start"] = ["accepted": true, "signInAttempt": attempt]
            editor.primaryClicked(nil)
            try check(fixture.count("aws.console.add") == 2 && same(fixture.last("aws.signIn.start"), ["profileId": sandboxID]) && editor.step == .waiting, "a retry signs in to the created profile and does not add it twice")
            fixture.setSignIn(sandboxID) { $0["state"] = "signingIn" }; editor.waitTick()
            let consoleChanged = fixture.changed
            fixture.setSignIn(sandboxID) { $0["state"] = "signedIn" }; editor.waitTick()
            try check(editor.sheet == nil && fixture.changed == consoleChanged && consoleChanged == 1, "a finished console sign-in closes, and the panel was refreshed once when the profile was added")

            // Add profiles to an existing sign-in.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.held = ["aws.sso.directory"]
            editor.addProfiles(signInID: personal.id)
            try check(fixture.sheets.isEmpty && fixture.sent.isEmpty, "console sign-ins have no account list")
            editor.addProfiles(signInID: sessionID)
            try check(fixture.sheets.count == 1 && editor.step == .directory && editor.directoryState == .loading && same(fixture.sent.last?.1, ["id": sessionID]) && !editor.primary.isEnabled && editor.cancel.title == "Cancel", "Add Profiles loads the directory")
            var accounts: [[String: Any]] = [["accountId": "111111111111", "accountName": "Acme Prod", "email": "prod@example.com", "roles": ["ReadOnlyAccess", "Developer", "AdministratorAccess"]]]
            for number in 1...5 { accounts.append(["accountId": String(repeating: "\(number + 3)", count: 12), "accountName": "Team \(number)", "email": "", "roles": ["Developer", "ReadOnlyAccess"]]) }
            let directoryReply: [String: Any] = ["accounts": accounts, "existing": [["accountId": "111111111111", "roleName": "Developer", "profileName": "engineering"]]]
            fixture.release("aws.sso.directory", directoryReply)
            try check(editor.directoryState == .loaded && editor.pairRows.count == 13 && editor.filterField.superview != nil && editor.primary.title == "Add Profiles" && !editor.primary.isEnabled, "a long list is shown with a filter and nothing selected")
            guard let existingRow = editor.pairRows.first(where: { $0.existing != nil }) else { return false }
            try check(existingRow.role == "Developer" && existingRow.account.id == "111111111111" && existingRow.check.state == .on && !existingRow.check.isEnabled && existingRow.field.stringValue == "Added as engineering" && !existingRow.field.isEditable && !existingRow.isChecked, "a pair that already has a profile is checked, disabled and named")
            let freshRows = editor.pairRows.filter { $0.existing == nil }
            let local = Set(fixture.catalog["localProfileNames"] as! [String])
            try check(Set(freshRows.map(\.name)).count == 12 && freshRows.allSatisfy { !local.contains($0.name) && Logic.nameProblem($0.name, noun: "profile", taken: local) == nil } && freshRows.allSatisfy { $0.field.isHidden }, "every new pair has a valid unique default name, shown once it is checked")
            guard let admin = freshRows.first(where: { $0.role == "AdministratorAccess" }), let readOnly = freshRows.first(where: { $0.role == "ReadOnlyAccess" && $0.account.id == "111111111111" }) else { return false }
            try check(admin.name == "acme-prod-administrator-access" && readOnly.name == "acme-prod-read-only-access", "default names join account and role")
            admin.check.performClick(nil)
            try check(admin.isChecked && !admin.field.isHidden && editor.primary.title == "Add 1 Profile" && editor.primary.isEnabled && editor.profilesRegionBox.stringValue == "us-west-2", "checking a pair reveals its name and enables Add")
            try inspect(fixture, "directory-list")
            editor.sheet?.contentView?.layoutSubtreeIfNeeded()
            guard let listScroll = admin.view.enclosingScrollView, let listDocument = listScroll.documentView else { return false }
            func column(_ row: AWSEditorPairRow) -> CGFloat { row.field.convert(row.field.bounds, to: listDocument).minX }
            readOnly.check.state = .on; editor.pairToggled(readOnly.check); editor.sheet?.contentView?.layoutSubtreeIfNeeded()
            try check(abs(column(admin) - column(readOnly)) < 0.5 && abs(column(admin) - column(existingRow)) < 2.5 && abs(admin.field.bounds.width - AWSEditorPairRow.nameWidth) < 0.5, "name fields share one column whatever the role's length")
            try check(admin.field.cell?.wraps == true && admin.field.cell?.isScrollable == false && admin.field.wrappedHeight <= admin.field.bounds.height + 0.5 && admin.field.toolTip == admin.name, "the suggested name is shown whole")
            let oneLine = admin.field.bounds.height
            fixture.type(admin.field, "fixture-staging-operator-with-a-deliberately-long-name-of-59-ch")
            _ = admin.field.becomeFirstResponder(); editor.sheet?.contentView?.layoutSubtreeIfNeeded()
            try check(admin.field.bounds.height > oneLine + 8 && admin.field.wrappedHeight <= admin.field.bounds.height + 0.5 && admin.field.cell?.isScrollable == false && admin.field.toolTip == admin.name && editor.primary.isEnabled, "a long name wraps onto another line in its field in every focus state, never clipped")
            try inspect(fixture, "directory-long-name")
            fixture.type(admin.field, "acme-prod-administrator-access")
            readOnly.check.state = .off; editor.pairToggled(readOnly.check)
            readOnly.check.performClick(nil); fixture.type(readOnly.field, "acme-prod-administrator-access")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("More than one selected profile"), "two selected profiles cannot share a name")
            fixture.type(readOnly.field, "production")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("already exists") && readOnly.field.textColor == .systemRed, "a selected profile cannot reuse an existing name")
            fixture.type(readOnly.field, "bad name")
            try check(!editor.primary.isEnabled && editor.message.stringValue.hasPrefix("Profile name for ReadOnlyAccess in Acme Prod"), "an invalid name says which pair it belongs to")
            try inspect(fixture, "directory-error")
            fixture.type(readOnly.field, "prod-readonly")
            try check(editor.primary.isEnabled && editor.primary.title == "Add 2 Profiles" && editor.message.isHidden && readOnly.field.textColor == .labelColor, "corrected names enable Add")
            fixture.type(editor.filterField, "team 3")
            try check(editor.pairRows.filter { !$0.view.isHidden }.count == 2 && admin.view.isHidden && admin.isChecked, "the filter hides rows without clearing them")
            editor.selectAll.performClick(nil)
            try check(editor.pairRows.filter(\.isChecked).count == 4 && editor.primary.title == "Add 4 Profiles" && !editor.selectAll.isEnabled, "Select All acts on the filtered rows")
            editor.selectNone.performClick(nil)
            try check(editor.pairRows.filter(\.isChecked).count == 2 && !editor.selectNone.isEnabled, "Select None acts on the filtered rows")
            fixture.type(editor.filterField, "")
            try check(editor.pairRows.allSatisfy { !$0.view.isHidden }, "clearing the filter shows every row")
            fixture.type(editor.profilesRegionBox, "oregon")
            try check(!editor.primary.isEnabled && editor.message.stringValue.hasPrefix(Logic.regionRule), "an invalid default region is refused")
            fixture.type(editor.profilesRegionBox, "")
            fixture.replies["aws.profile.add"] = ["error": "A profile named prod-readonly was just added by another tool."]
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.profile.add"), ["signInId": sessionID, "profiles": [
                ["name": "acme-prod-administrator-access", "accountId": "111111111111", "roleName": "AdministratorAccess"],
                ["name": "prod-readonly", "accountId": "111111111111", "roleName": "ReadOnlyAccess"]]]), "an empty region is left out of the added profiles")
            try check(editor.sheet != nil && editor.message.stringValue.contains("just added") && readOnly.name == "prod-readonly" && readOnly.isChecked && editor.primary.isEnabled, "an add error keeps the sheet and the selection")
            fixture.replies["aws.profile.add"] = base
            let addChanged = fixture.changed
            editor.primaryClicked(nil)
            try check(editor.sheet == nil && fixture.changed == addChanged + 1, "a successful add refreshes and closes")

            // Directory states that are not a list.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.replies["aws.sso.directory"] = ["accounts": [[String: Any]](), "existing": [[String: Any]]()]
            editor.addProfiles(signInID: sessionID)
            try check(editor.directoryState == .empty && editor.directoryStatus.stringValue.contains("did not list any accounts") && editor.primary.title == "Check Again" && editor.primary.isEnabled, "an empty directory is stated plainly")
            try inspect(fixture, "directory-empty")
            fixture.replies["aws.sso.directory"] = ["error": "AWS could not be reached. Check this Mac’s internet connection.", "code": "network"]
            editor.primaryClicked(nil)
            try check(fixture.count("aws.sso.directory") == 2 && editor.directoryState == .failed && editor.directoryStatus.stringValue.contains("could not be reached") && editor.primary.title == "Try Again", "a network failure offers a retry")
            fixture.replies["aws.sso.directory"] = ["error": "AWS returned an unexpected answer.", "code": "failed"]
            editor.primaryClicked(nil)
            try check(fixture.count("aws.sso.directory") == 3 && editor.directoryState == .failed && editor.directoryStatus.stringValue == "AWS returned an unexpected answer.", "a failure shows the service's reason")
            fixture.replies["aws.sso.directory"] = ["error": "Your AWS sign-in has ended.", "code": "signInRequired"]
            editor.primaryClicked(nil)
            try check(editor.directoryState == .signInRequired && editor.primary.title == "Sign In" && editor.directoryStatus.stringValue.contains("Sign in to “workspace-sso”"), "an ended sign-in offers Sign In")
            try inspect(fixture, "directory-sign-in")
            fixture.replies["aws.signIn.start"] = ["accepted": true, "signInAttempt": attempt]
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.signIn.start"), ["profileId": engineering.id]) && editor.step == .waiting, "Sign In uses the sign-in's start payload")
            editor.waitTick()
            try check(editor.step == .waiting, "the stale signed-in reading does not end the wait")
            editor.cancelClicked(nil)
            try check(editor.step == .directory && editor.directoryState == .signInRequired && editor.primary.title == "Sign In", "cancelling returns to the sign-in offer")
            editor.primaryClicked(nil)
            fixture.setSignIn(sessionID) { $0["state"] = "signingIn" }; editor.waitTick()
            fixture.replies["aws.sso.directory"] = directoryReply
            fixture.setSignIn(sessionID) { $0["state"] = "signedIn"; $0["signedInAt"] = fixture.now.timeIntervalSince1970 }; editor.waitTick()
            try check(editor.step == .directory && editor.directoryState == .loaded && editor.pairRows.count == 13, "after signing in the accounts load")
            editor.close()

            // Edit a sign-in.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            editor.editSignIn(signInID: sessionID)
            try check(editor.step == .editSignIn && editor.signInNameField.stringValue == "workspace-sso" && editor.urlField.stringValue == "https://example.awsapps.com/start" && editor.ssoRegionBox.stringValue == "us-east-1" && !editor.primary.isEnabled && editor.primary.title == "Save", "Edit Sign-In opens filled and unchanged")
            guard let content = editor.sheet?.contentView else { return false }
            try check(allSubviews(content).compactMap { ($0 as? NSTextField)?.stringValue }.contains { $0.contains("requires signing in again") }, "the sheet says a URL or region change needs a new sign-in")
            try inspect(fixture, "edit-sign-in")
            fixture.type(editor.signInNameField, "spare-sso")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("already exists"), "renaming onto another sign-in is refused")
            fixture.type(editor.signInNameField, "work")
            try check(editor.primary.isEnabled, "a change enables Save")
            fixture.type(editor.signInNameField, "workspace-sso")
            try check(!editor.primary.isEnabled, "reverting disables Save")
            fixture.type(editor.signInNameField, "work"); fixture.type(editor.ssoRegionBox, "eu-central-1")
            fixture.replies["aws.signIn.save"] = ["error": "The configuration file could not be written."]
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.signIn.save"), ["id": sessionID, "name": "work", "startURL": "https://example.awsapps.com/start", "region": "eu-central-1"]) && editor.sheet != nil && editor.message.stringValue.contains("could not be written") && editor.signInNameField.stringValue == "work", "edit sends the id and keeps the sheet on an error")
            fixture.replies["aws.signIn.save"] = base
            editor.primaryClicked(nil)
            try check(editor.sheet == nil && fixture.changed == 1, "a saved edit refreshes and closes")
            fixture.setSignIn(sessionID) { $0["editable"] = false }
            editor.editSignIn(signInID: sessionID); editor.deleteSignIn(signInID: sessionID)
            try check(fixture.alerts.count == 2 && fixture.sheets.count == 1 && fixture.count("aws.signIn.delete") == 0, "a sign-in the app may not change is explained, not edited")
            editor.editSignIn(signInID: personal.id)
            try check(editor.step == .editProfile && editor.profileOriginal?.name == "personal", "editing a console sign-in edits its profile")
            try check(editor.sheet?.contentView.map { !allSubviews($0).contains(editor.accountField) && !allSubviews($0).contains(editor.roleField) } == true, "a console profile has no account or role fields")
            fixture.type(editor.profileRegionBox, "us-east-2")
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.profile.update"), ["profileId": personal.id, "name": "personal", "changes": ["region": "us-east-2"]]), "a console profile sends only its changed region")

            // Edit an SSO profile.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.held = ["aws.sso.directory"]
            editor.editProfile(profileID: engineering.id)
            try check(editor.step == .editProfile && editor.profileNameField.stringValue == "engineering" && editor.profileRegionBox.stringValue == "us-west-2" && editor.accountField.stringValue == "111111111111" && editor.roleField.stringValue == "Developer" && !editor.primary.isEnabled, "Edit Profile opens filled and unchanged")
            try check(same(fixture.sent.last?.1, ["id": sessionID]) && fixture.sent.last?.0 == "aws.sso.directory" && !editor.usesDirectoryChoices && editor.identityHint.stringValue.hasPrefix("Loading"), "a signed-in sign-in loads account choices")
            try inspect(fixture, "edit-profile-typed")
            fixture.type(editor.profileRegionBox, "eu-west-1")
            try check(same(editor.profileChanges(), ["region": "eu-west-1"]) && editor.primary.isEnabled, "only the changed region is pending")
            fixture.type(editor.accountField, "1234")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("12 digits"), "a typed account id is validated")
            fixture.type(editor.accountField, "111111111111")
            fixture.release("aws.sso.directory", directoryReply)
            try check(editor.usesDirectoryChoices && editor.currentAccountID == "111111111111" && editor.currentRoleName == "Developer" && editor.accountPopup.titleOfSelectedItem == "Acme Prod (111111111111)" && editor.rolePopup.itemTitles == ["AdministratorAccess", "Developer", "ReadOnlyAccess"] && !editor.accountPopup.isHidden && editor.accountField.isHidden, "loaded choices replace the typed fields and keep the selection")
            try check(same(editor.profileChanges(), ["region": "eu-west-1"]), "loading choices does not invent changes")
            try inspect(fixture, "edit-profile-choices")
            editor.rolePopup.selectItem(withTitle: "ReadOnlyAccess"); editor.roleChosen(nil)
            try check(same(editor.profileChanges(), ["region": "eu-west-1", "roleName": "ReadOnlyAccess"]), "a chosen role is the only identity change")
            editor.accountPopup.selectItem(withTitle: "Team 2 (555555555555)"); editor.accountChosen(nil)
            try check(editor.currentAccountID == "555555555555" && editor.currentRoleName == "ReadOnlyAccess" && editor.rolePopup.itemTitles == ["Developer", "ReadOnlyAccess"], "choosing an account lists that account's roles")
            fixture.type(editor.profileNameField, "production")
            try check(!editor.primary.isEnabled && editor.message.stringValue.contains("already exists"), "renaming onto another profile is refused")
            fixture.type(editor.profileNameField, "team-two")
            fixture.replies["aws.profile.update"] = ["error": "That profile changed on disk. Try again."]
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.profile.update"), ["profileId": engineering.id, "name": "engineering", "changes": ["name": "team-two", "region": "eu-west-1", "accountId": "555555555555", "roleName": "ReadOnlyAccess"]]), "update sends the current name and exactly the changed fields")
            try check(editor.sheet != nil && editor.message.stringValue.contains("changed on disk") && editor.profileNameField.stringValue == "team-two", "an update error keeps the sheet")
            fixture.replies["aws.profile.update"] = base
            editor.primaryClicked(nil)
            try check(editor.sheet == nil && fixture.changed == 1, "a saved profile refreshes and closes")

            // Rename only, with the directory unavailable.
            fixture.replies["aws.sso.directory"] = ["error": "AWS could not be reached.", "code": "network"]; fixture.held = []
            editor.editProfile(profileID: production.id)
            try check(!editor.usesDirectoryChoices && !editor.accountField.isHidden && editor.identityHint.stringValue.contains("Type the account ID"), "typed fields remain when choices cannot load")
            fixture.type(editor.profileNameField, "prod")
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.profile.update"), ["profileId": production.id, "name": "production", "changes": ["name": "prod"]]), "a rename sends only the name")
            fixture.setSignIn(sessionID) { $0["state"] = "signedOut" }
            let directoryRequests = fixture.count("aws.sso.directory")
            editor.editProfile(profileID: production.id)
            try check(fixture.count("aws.sso.directory") == directoryRequests && editor.identityHint.stringValue.hasPrefix("Sign in to choose"), "a signed-out sign-in does not ask AWS for choices")
            fixture.type(editor.roleField, "PowerUser"); fixture.type(editor.profileRegionBox, "")
            try check(same(editor.profileChanges(), ["roleName": "PowerUser", "region": ""]) && editor.primary.isEnabled, "a typed role and a cleared region are changes")
            editor.close()
            var managed = base; managed["installed"] = [["profileId": production.id, "descriptor": try object(production), "targetName": "production"]]
            fixture.catalog = managed
            let managedSheets = fixture.sheets.count, managedAlerts = fixture.alerts.count
            editor.editProfile(profileID: production.id)
            try check(fixture.sheets.count == managedSheets && fixture.alerts.count == managedAlerts + 1 && fixture.alerts.last?.title.contains("can’t be edited") == true, "a profile managed for shared access is not edited here")

            // Delete confirmations.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.alertChoice = 1
            editor.deleteProfile(profileID: production.id)
            guard let profileAlert = fixture.alerts.last else { return false }
            try check(profileAlert.title == "Delete the profile “production”?" && profileAlert.buttons == ["Delete Profile", "Cancel"], "profile deletion asks by name")
            for phrase in ["AWS configuration on this Mac", "keeps a backup", "Sharing of this profile with your approved Macs stops", "stay valid until AWS expires them"] {
                try check(profileAlert.text.contains(phrase), "profile deletion states: " + phrase)
            }
            try check(fixture.sent.isEmpty, "Cancel deletes nothing")
            fixture.alertChoice = 0; fixture.replies["aws.profile.delete"] = ["error": "The profile is in use by a running sync."]
            editor.deleteProfile(profileID: production.id)
            try check(fixture.sent.count == 1 && fixture.sent[0].0 == "aws.profile.delete" && same(fixture.sent[0].1, ["profileId": production.id, "name": "production"]), "confirmed deletion sends the profile and its name")
            try check(fixture.alerts.last?.text == "The profile is in use by a running sync." && fixture.changed == 0, "a refused deletion is reported")
            fixture.replies["aws.profile.delete"] = base
            editor.deleteProfile(profileID: engineering.id)
            try check(fixture.changed == 1 && fixture.alerts.last?.text.contains("If this profile is shared") == true, "a successful deletion refreshes")
            fixture.alertChoice = 1
            editor.deleteSignIn(signInID: sessionID)
            guard let signInAlert = fixture.alerts.last else { return false }
            try check(signInAlert.title == "Remove the sign-in “workspace-sso” and its 2 profiles?" && signInAlert.buttons == ["Remove Sign-In and 2 Profiles", "Cancel"] && signInAlert.text.contains("engineering, production") && signInAlert.text.contains("backup") && signInAlert.text.contains("stay valid until AWS expires them") && signInAlert.text.contains("Sharing of these profiles"), "removing a sign-in names how many profiles go with it")
            try check(fixture.count("aws.signIn.delete") == 0, "Cancel removes nothing")
            fixture.alertChoice = 0
            editor.deleteSignIn(signInID: sessionID)
            try check(same(fixture.last("aws.signIn.delete"), ["id": sessionID, "deleteProfiles": true]) && fixture.changed == 2, "profiles are deleted only after the explicit confirmation")
            editor.deleteSignIn(signInID: emptySessionID)
            try check(fixture.alerts.last?.title == "Remove the sign-in “spare-sso”?" && fixture.alerts.last?.buttons == ["Remove Sign-In", "Cancel"] && same(fixture.last("aws.signIn.delete"), ["id": emptySessionID, "deleteProfiles": false]), "a sign-in without profiles is removed alone")
            editor.deleteSignIn(signInID: personal.id)
            try check(fixture.alerts.last?.title == "Delete the profile “personal”?" && same(fixture.last("aws.profile.delete"), ["profileId": personal.id, "name": "personal"]), "removing a console sign-in deletes its profile")
            // Two local names for one account and role: the person chooses which.
            var twin = base
            twin["profiles"] = try [object(engineering), object(AWSProfileDescriptor(name: "eng-alias", kind: "sso", region: "eu-west-1", ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1", accountID: "111111111111", roleName: "Developer", ssoSessionName: "workspace-sso"))]
            twin["configuredProfileIDs"] = [engineering.id]; twin["localProfileNames"] = ["engineering", "eng-alias"]
            fixture = AWSProfileEditorFixture(catalog: twin); editor = fixture.editor
            fixture.editor.alertForTesting = { request in
                fixture.alerts.append(request)
                (request.accessory as? NSPopUpButton)?.selectItem(withTitle: "engineering")
                return 0
            }
            editor.deleteProfile(profileID: engineering.id)
            try check((fixture.alerts.last?.accessory as? NSPopUpButton)?.itemTitles == ["eng-alias", "engineering"] && same(fixture.last("aws.profile.delete"), ["profileId": engineering.id, "name": "engineering"]), "with two names for one identity the chosen one is deleted")
            fixture.setSignIn(sessionID) { $0["state"] = "signedOut" }
            editor.editProfile(profileID: engineering.id)
            try check(editor.aliasPopup.itemTitles == ["eng-alias", "engineering"] && editor.profileNameField.stringValue == "eng-alias" && editor.profileRegionBox.stringValue == "eu-west-1", "editing starts on the first name with its own region")
            try inspect(fixture, "edit-profile-aliases")
            editor.aliasPopup.selectItem(at: 1); editor.aliasChosen(nil)
            fixture.type(editor.profileRegionBox, "us-east-1")
            editor.primaryClicked(nil)
            try check(same(fixture.last("aws.profile.update"), ["profileId": engineering.id, "name": "engineering", "changes": ["region": "us-east-1"]]), "the chosen name is the one updated")

            // A start payload built here can never begin sharing.
            let built = AWSEditorSignIn.all(["signIns": [["id": "s", "kind": "sso", "name": "", "profileIds": ["p1"]], ["id": "c", "kind": "console", "name": "c"]]])
            try check(built.count == 2 && same(built[0].start, ["profileId": "p1", "enroll": false]) && same(built[1].start, ["profileId": "c", "enroll": false]), "a built profile start payload opts out of sharing")
            try check(same(AWSEditorSignIn.find(sessionID, in: base)?.start, ["profileId": engineering.id]) && same(AWSEditorSignIn.find(emptySessionID, in: base)?.start, ["ssoSession": "spare-sso"]), "a start payload from the catalog is passed through unchanged")

            // A sign-in that fails at once reports the service's reason within seconds, without refresh requests.
            var live = saved
            live["signInAttempt"] = ""; live["signInProfile"] = ""; live["phase"] = "AWS sign-in did not finish. Try Sign In again."
            fixture = AWSProfileEditorFixture(catalog: live); editor = fixture.editor
            fixture.replies["aws.signIn.save"] = saved; fixture.replies["aws.signIn.start"] = ["accepted": true, "signInAttempt": attempt]
            editor.addSignIn(); editor.primaryClicked(nil)
            fixture.type(editor.urlField, "https://acme.awsapps.com/start"); fixture.type(editor.ssoRegionBox, "eu-west-1")
            editor.primaryClicked(nil)
            let waitChanged = fixture.changed, waitSent = fixture.sent.count
            try check(editor.step == .waiting && waitChanged == 1, "the wait begins after one refresh for the saved sign-in")
            fixture.canMutate = false
            for _ in 0..<6 { fixture.now = fixture.now.addingTimeInterval(1); editor.waitTick() }
            try check(editor.step == .waiting, "a stale panel catalog is not trusted as the end of the attempt")
            fixture.canMutate = true
            editor.waitTick()
            try check(editor.step == .waiting, "one idle reading is not yet a failure")
            fixture.now = fixture.now.addingTimeInterval(1); editor.waitTick()
            try check(editor.step == .sso && editor.message.stringValue.hasPrefix("AWS sign-in did not finish. Click Continue to try again.") && !editor.message.stringValue.contains("Try Sign In again") && editor.message.stringValue.contains("check the start URL and the SSO Region"), "a fast failure shows the service's sentence in the form")
            try check(fixture.changed == waitChanged && fixture.sent.count == waitSent, "waiting only reads the catalog: no refresh and no request")

            // Cancel is believed only when the service confirms it.
            editor.primaryClicked(nil)
            fixture.replies["aws.signIn.cancel"] = ["error": "AWS Access is busy."]
            editor.cancelClicked(nil)
            try check(editor.step == .waiting && editor.cancelFailed && editor.message.stringValue == "The sign-in could not be canceled. AWS Access is busy." && editor.cancel.title == "Try to Cancel Again" && editor.cancel.isEnabled && !editor.primary.isHidden && editor.primary.title == "Stop Waiting" && editor.primary.isEnabled, "a refused cancel keeps the wait and offers a retry")
            try inspect(fixture, "cancel-failed")
            fixture.replies["aws.signIn.cancel"] = ["accepted": true]
            editor.cancelClicked(nil)
            try check(editor.step == .sso && editor.message.stringValue.hasPrefix("Sign-in canceled"), "a confirmed retry reports the cancel")
            editor.primaryClicked(nil)
            fixture.replies["aws.signIn.cancel"] = ["error": "AWS Access is busy."]
            editor.cancelClicked(nil); editor.primaryClicked(nil)
            try check(editor.step == .sso && editor.message.stringValue.contains("was not canceled and may still finish"), "Stop Waiting never claims a cancel")
            editor.close()
            // A console profile whose sheet closed before the service answered.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.held = ["aws.console.add"]
            editor.addSignIn(); editor.kindConsole.performClick(nil); editor.primaryClicked(nil)
            fixture.type(editor.consoleNameField, "sandbox"); editor.primaryClicked(nil); editor.close()
            fixture.release("aws.console.add", ["accepted": true, "signInAttempt": attempt, "profileName": "sandbox"])
            try check(same(fixture.last("aws.signIn.cancel"), ["signInAttempt": attempt]) && fixture.changed == 1, "a start that lands after the sheet closed is cancelled and the panel refreshed")

            // A confirmed removal always goes to the host, which queues it while it is busy.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.editor.alertForTesting = { request in
                fixture.alerts.append(request); fixture.canMutate = false
                return 0
            }
            editor.deleteProfile(profileID: engineering.id)
            try check(fixture.alerts.count == 1 && fixture.count("aws.profile.delete") == 1 && fixture.changed == 1, "a confirmed removal is sent even when the host became busy meanwhile")
            fixture.canMutate = true; fixture.replies["aws.profile.delete"] = ["error": "AWS Access did not become ready in time. Try again."]
            editor.deleteProfile(profileID: production.id)
            try check(fixture.alerts.count == 3 && fixture.alerts[2].title == "The profile could not be deleted" && fixture.alerts[2].text == "AWS Access did not become ready in time. Try again." && fixture.alerts[2].buttons == ["OK"] && fixture.changed == 1, "only a real error reply is reported")

            // A row that stands for one configured name edits and deletes exactly that name.
            fixture = AWSProfileEditorFixture(catalog: twin); editor = fixture.editor
            fixture.setSignIn(sessionID) { $0["state"] = "signedOut" }
            editor.editProfile(profileID: engineering.id, name: "engineering")
            guard let named = editor.sheet?.contentView else { return false }
            try check(editor.step == .editProfile && editor.profileOriginal?.name == "engineering" && editor.profileNameField.stringValue == "engineering" && editor.profileRegionBox.stringValue == "us-west-2" && !allSubviews(named).contains(editor.aliasPopup), "the named profile opens without the chooser")
            fixture.type(editor.profileRegionBox, "eu-north-1"); editor.primaryClicked(nil)
            try check(same(fixture.last("aws.profile.update"), ["profileId": engineering.id, "name": "engineering", "changes": ["region": "eu-north-1"]]), "the named profile is the one updated")
            editor.deleteProfile(profileID: engineering.id, name: "eng-alias")
            try check(fixture.alerts.last?.title == "Delete the profile “eng-alias”?" && fixture.alerts.last?.accessory == nil && same(fixture.last("aws.profile.delete"), ["profileId": engineering.id, "name": "eng-alias"]), "the named profile is deleted without the chooser")
            let namedSent = fixture.sent.count, namedSheets = fixture.sheets.count
            editor.editProfile(profileID: engineering.id, name: "gone"); editor.deleteProfile(profileID: engineering.id, name: "gone")
            try check(fixture.sent.count == namedSent && fixture.sheets.count == namedSheets && fixture.alerts.suffix(2).allSatisfy { $0.title == "“gone” is no longer on this Mac" }, "a name that is no longer configured is explained and nothing is sent")
            editor.editProfile(profileID: engineering.id)
            try check(editor.aliasPopup.itemTitles == ["eng-alias", "engineering"], "the entry point without a name still offers the chooser")
            editor.close()

            // An edit that stops sharing says so before Save.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            editor.editSignIn(signInID: sessionID)
            fixture.type(editor.signInNameField, "work")
            try check(editor.sharingWarning.isHidden, "a rename keeps sharing and shows no warning")
            fixture.type(editor.ssoRegionBox, "eu-central-1")
            try check(!editor.sharingWarning.isHidden && editor.sharingWarning.stringValue.hasPrefix("Saving this change stops sharing 1 profile of this sign-in"), "a region change warns that sharing stops")
            try inspect(fixture, "edit-sign-in-warning")
            fixture.type(editor.ssoRegionBox, "us-east-1"); fixture.type(editor.urlField, "https://moved.awsapps.com/start")
            try check(!editor.sharingWarning.isHidden, "a start URL change warns that sharing stops")
            editor.close()
            fixture.setSignIn(sessionID) { $0["state"] = "signedOut" }
            editor.editProfile(profileID: production.id)
            fixture.type(editor.profileNameField, "prod"); fixture.type(editor.profileRegionBox, "eu-west-1")
            try check(editor.sharingWarning.isHidden, "a profile rename or region change keeps sharing")
            fixture.type(editor.roleField, "PowerUser")
            try check(!editor.sharingWarning.isHidden && editor.sharingWarning.stringValue.contains("because its account or role changes"), "a role change on a shared profile warns that sharing stops")
            editor.close(); editor.editProfile(profileID: engineering.id)
            fixture.type(editor.accountField, "999999999999")
            try check(editor.sharingWarning.isHidden && editor.primary.isEnabled, "an unshared profile has nothing to warn about")
            editor.close()

            // A directory that loaded only in part.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.replies["aws.sso.directory"] = ["truncated": true, "existing": [[String: Any]](), "accounts": [
                ["accountId": "666666666666", "accountName": "Acme Lab", "email": "", "roles": ["Admin", "Reader"]],
                ["accountId": "777777777777", "accountName": "Broken", "email": "", "roles": [String](), AWSDirectory.rolesUnavailableKey: true]]]
            editor.addProfiles(signInID: sessionID)
            guard let partial = editor.sheet?.contentView else { return false }
            try check(editor.directoryState == .loaded && editor.directoryIncomplete && editor.pairRows.count == 2 && allSubviews(partial).contains(editor.loadAgain) && editor.directoryNote.stringValue.hasPrefix("This list is incomplete"), "a partial list is shown with a note and Load Again")
            try check(allSubviews(partial).filter { $0.identifier?.rawValue == "aws-editor-roles-unavailable" && !$0.isHiddenOrHasHiddenAncestor }.count == 1 && allSubviews(partial).filter { $0.identifier?.rawValue == "aws-editor-account-header" }.count == 2, "an account whose roles did not load is listed as such")
            try inspect(fixture, "directory-partial")
            editor.pairRows[0].check.performClick(nil); fixture.type(editor.pairRows[0].field, "lab-admin")
            fixture.replies["aws.sso.directory"] = ["truncated": false, "existing": [[String: Any]](), "accounts": [
                ["accountId": "666666666666", "accountName": "Acme Lab", "email": "", "roles": ["Admin", "Reader"]],
                ["accountId": "777777777777", "accountName": "Broken", "email": "", "roles": ["Reader"]]]]
            editor.loadAgain.performClick(nil)
            try check(fixture.count("aws.sso.directory") == 2 && editor.directoryState == .loaded && !editor.directoryIncomplete && editor.pairRows.count == 3 && editor.pairRows[0].isChecked && editor.pairRows[0].name == "lab-admin" && !editor.pairRows[1].isChecked && editor.sheet?.contentView.map { !allSubviews($0).contains(editor.loadAgain) } == true, "Load Again completes the list and keeps what was checked and typed")
            fixture.replies["aws.sso.directory"] = ["truncated": false, "existing": [[String: Any]](), "accounts": [["accountId": "777777777777", "accountName": "Broken", "roles": [String](), AWSDirectory.rolesUnavailableKey: true]]]
            editor.loadAgainClicked(nil)
            try check(editor.directoryState == .loaded && editor.directoryIncomplete && editor.pairRows.isEmpty && !editor.primary.isEnabled, "a list with nothing loaded is incomplete, not empty")
            editor.close()

            // Long values: 64 character names, a long start URL, long account and role names.
            let long64 = "platform-engineering-shared-services-production-administrator-eu"
            let longURL = "https://" + String(repeating: "identity-center-", count: 6) + "example.awsapps.com/start"
            let longAccount = "Acme Platform Engineering Shared Services Production Environment (Europe, Middle East and Africa)"
            let longRole = "AWSReservedSSO_PlatformEngineeringAdministratorAccessBreakGlass1"
            try check(long64.count == 64 && longRole.count == 64, "long fixtures have the maximum length")
            let longProfile = AWSProfileDescriptor(name: long64, kind: "sso", region: "ap-southeast-2", ssoStartURL: longURL, ssoRegion: "ap-southeast-2", accountID: "111111111111", roleName: longRole, ssoSessionName: long64)
            let longCatalog: [String: Any] = [
                "profiles": try [object(longProfile)], "configuredProfileIDs": [longProfile.id], "localProfileNames": [long64],
                "accounts": [[String: Any]](), "installed": [[String: Any]](), "sources": [longProfile.id], "configWritable": true, "configIssue": "",
                "signIns": [["id": sessionID, "kind": "sso", "name": long64, "detail": "example.awsapps.com", "startURL": longURL, "region": "ap-southeast-2",
                             "profileIds": [longProfile.id], "state": "signedIn", "signedInAt": start, "editable": true, "start": ["ssoSession": long64]]] as [[String: Any]]]
            let longDirectory: [String: Any] = ["truncated": true, "existing": [["accountId": "111111111111", "roleName": longRole, "profileName": long64]], "accounts": [
                ["accountId": "111111111111", "accountName": longAccount, "email": "platform-engineering-shared-services@example.com", "roles": [longRole, "ReadOnlyAccess", "AdministratorAccess"]],
                ["accountId": "222222222222", "accountName": longAccount + " Two", "email": "", "roles": [longRole]]]]
            fixture = AWSProfileEditorFixture(catalog: longCatalog); editor = fixture.editor
            fixture.replies["aws.sso.directory"] = longDirectory
            editor.addSignIn(); editor.primaryClicked(nil)
            fixture.type(editor.urlField, longURL + "/#/"); fixture.type(editor.signInNameField, String(long64.dropLast(2)) + "-2")
            try check(editor.primary.isEnabled, "a long start URL and a 64 character name are accepted")
            try inspect(fixture, "long-add-sso")
            try check(editor.urlField.cell?.lineBreakMode == .byTruncatingMiddle && editor.urlField.toolTip == editor.urlField.stringValue && editor.signInNameField.toolTip == editor.signInNameField.stringValue, "long form values shorten with an ellipsis and keep the whole value in a tooltip")
            fixture.replies["aws.signIn.save"] = ["error": "The AWS configuration changed while saving. Try again; your edits were kept."]
            editor.primaryClicked(nil)
            try inspect(fixture, "long-add-sso-error")
            editor.close()
            editor.editSignIn(signInID: sessionID); fixture.type(editor.ssoRegionBox, "eu-west-1")
            try inspect(fixture, "long-edit-sign-in")
            editor.close()
            editor.addProfiles(signInID: sessionID)
            let longRows = editor.pairRows.filter { $0.existing == nil }
            try check(editor.pairRows.count == 4 && longRows.count == 3 && longRows.allSatisfy { $0.name.count <= 64 && Logic.nameProblem($0.name, noun: "profile", taken: [long64]) == nil }, "default names for long accounts and roles stay valid")
            editor.selectAll.performClick(nil)
            if let row = longRows.first(where: { $0.role == longRole }) { fixture.type(row.field, String(long64.dropLast(2)) + "-3") }
            try check(editor.primary.isEnabled && longRows.allSatisfy { $0.field.toolTip == $0.name } && editor.pairRows.allSatisfy { abs($0.field.bounds.width - AWSEditorPairRow.nameWidth) < 4.5 }, "long names are accepted, kept whole in tooltips, and their fields keep a usable width")
            try inspect(fixture, "long-directory")
            fixture.replies["aws.sso.directory"] = ["error": "Sign in to list your accounts and roles.", "code": "signInRequired"]
            editor.loadAgainClicked(nil)
            try inspect(fixture, "long-directory-sign-in")
            fixture.replies["aws.signIn.cancel"] = ["error": "Another AWS change is still in progress. Try again in a moment."]
            editor.primaryClicked(nil); editor.cancelClicked(nil)
            try inspect(fixture, "long-waiting-cancel-failed")
            editor.close()
            fixture.replies["aws.sso.directory"] = longDirectory
            editor.editProfile(profileID: longProfile.id)
            try check(editor.usesDirectoryChoices && editor.currentRoleName == longRole, "long choices load into the pop-ups")
            editor.rolePopup.selectItem(withTitle: "ReadOnlyAccess"); editor.roleChosen(nil)
            fixture.type(editor.profileNameField, "bad name")
            try inspect(fixture, "long-edit-profile")
            editor.close()

            // A name with a problem below the fold is brought into view.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.replies["aws.sso.directory"] = directoryReply
            editor.addProfiles(signInID: sessionID); editor.sheet?.contentView?.layoutSubtreeIfNeeded()
            guard let lastRow = editor.pairRows.last, let scroller = lastRow.view.enclosingScrollView else { return false }
            func onScreen(_ row: AWSEditorPairRow) -> Bool { scroller.documentVisibleRect.insetBy(dx: -1, dy: -1).contains(row.view.frame) }
            try check(!onScreen(lastRow), "the fixture's last row starts below the fold")
            lastRow.check.state = .on; editor.pairToggled(lastRow.check)
            try check(onScreen(lastRow), "a checked row's name field is scrolled into view")
            scroller.contentView.scroll(to: .zero)
            fixture.type(lastRow.field, "bad name")
            try check(onScreen(lastRow) && editor.focusedErrorField === lastRow.field && !editor.message.isHidden, "typing a name with a problem keeps its row on screen when the message appears")
            scroller.contentView.scroll(to: .zero)
            editor.selectAllClicked(nil)
            try check(onScreen(lastRow) && editor.focusedErrorField === lastRow.field, "an action on many rows goes to the first name with a problem")
            fixture.type(lastRow.field, "team-five-reader"); scroller.contentView.scroll(to: .zero)
            fixture.replies["aws.profile.add"] = ["error": "A profile could not be written."]
            let top = scroller.contentView.bounds.origin
            editor.primaryClicked(nil)
            try check(scroller.contentView.bounds.origin == top && editor.focusedErrorField == nil, "a message without a named problem leaves the list where it was")
            editor.close()

            // Counts read correctly in the singular.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.setSignIn(sessionID) { $0["profileIds"] = [engineering.id] }
            fixture.alertChoice = 1
            editor.deleteSignIn(signInID: sessionID)
            try check(fixture.alerts.last?.title == "Remove the sign-in “workspace-sso” and its 1 profile?" && fixture.alerts.last?.buttons.first == "Remove Sign-In and 1 Profile" && fixture.alerts.last?.text.contains("this sign-in and the 1 profile that uses it from") == true && fixture.alerts.last?.text.contains("Sharing of this profile") == true, "one profile reads in the singular")
            fixture.setSignIn(sessionID) { $0["profileIds"] = [engineering.id, production.id].sorted() }
            editor.deleteSignIn(signInID: sessionID)
            try check(fixture.alerts.last?.text.contains("the 2 profiles that use it from") == true, "two profiles read in the plural")
            // Every removal says where the backup is, and can show it when the folder is known.
            editor.deleteSignIn(signInID: emptySessionID); editor.deleteProfile(profileID: engineering.id)
            try check(fixture.alerts.suffix(3).allSatisfy { $0.text.contains("keeps a backup of the previous file in TerminalDB’s private AWS backups") && $0.accessory == nil } && fixture.sent.isEmpty, "removals say where the backup is kept")
            fixture.catalog[AWSProfileEditor.backupDirectoryKey] = "/private/fixture/TerminalDB/aws/backups"
            var revealed: [URL] = []
            editor.revealForTesting = { revealed.append($0) }
            editor.deleteProfile(profileID: engineering.id)
            guard let revealButton = (fixture.alerts.last?.accessory).flatMap({ allSubviews($0).compactMap { $0 as? NSButton }.first }) else { return false }
            revealButton.performClick(nil)
            try check(revealButton.title == "Show Backups in Finder" && revealed.map(\.path) == ["/private/fixture/TerminalDB/aws/backups"], "a known backups folder can be shown in Finder")

            // Another profile of the sign-in already has the chosen account and role.
            fixture = AWSProfileEditorFixture(catalog: base); editor = fixture.editor
            fixture.setSignIn(sessionID) { $0["state"] = "signedOut" }
            editor.editProfile(profileID: engineering.id)
            fixture.type(editor.accountField, "222222222222")
            try check(!editor.sharingWarning.isHidden && editor.sharingWarning.stringValue == "The profile “production” already uses this account and role. You can still save: both profiles will then give the same access." && editor.primary.isEnabled, "a duplicate account and role is named, and saving stays possible")
            try inspect(fixture, "edit-profile-duplicate")
            fixture.type(editor.accountField, "111111111111")
            try check(editor.sharingWarning.isHidden, "the duplicate warning clears with the change")
            editor.close()

            }
            guard failed == 0 else { return false }
            print("AWS profile editor checks passed: \(checks)")
            return true
        } catch {
            let detail = (error as? PeerFailure)?.message ?? "fixtures could not be prepared"
            FileHandle.standardError.write(Data(("AWS profile editor regression failed: " + detail + "\n").utf8))
            return false
        }
    }
}
