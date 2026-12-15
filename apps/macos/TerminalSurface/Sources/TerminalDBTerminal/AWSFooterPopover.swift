import AppKit

// The popover that opens above the AWS item in the terminal footer: one row
// per sign-in with its state and one button, then the actions that cover all
// of them. It draws what TDBAWSFooterPresentation decided and reports clicks.
// The status bar owns the popover, feeds new presentations while it is open,
// and sends the operations.
@objc(TDBAWSFooterPopoverController)
public final class TDBAWSFooterPopoverController: NSViewController {
    /// A row button was used: operation, payload to send unchanged, sign-in id.
    @objc public var operationHandler: ((String, NSDictionary, String) -> Void)?
    @objc public var signInAllHandler: (() -> Void)?
    @objc public var manageHandler: (() -> Void)?
    @objc public var remindersHandler: ((Bool) -> Void)?
    @objc public var closeHandler: (() -> Void)?

    static let width: CGFloat = 380
    static let maximumListHeight: CGFloat = 336
    static let maximumProblems = 4

    // Buttons take the keyboard focus whatever the system keyboard navigation
    // setting says, so the popover can always be driven without the mouse.
    final class FocusButton: NSButton {
        weak var owner: TDBAWSFooterPopoverController?
        var key = ""
        override var acceptsFirstResponder: Bool { isEnabled }
        override var canBecomeKeyView: Bool { isEnabled }
        override func keyDown(with event: NSEvent) {
            if owner?.handleKey(code: event.keyCode, shift: event.modifierFlags.contains(.shift)) == true { return }
            super.keyDown(with: event)
        }
        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { owner?.focusedKey = key; scrollToVisible(bounds.insetBy(dx: 0, dy: -12)) }
            return became
        }
    }

    final class RootView: NSView {
        weak var owner: TDBAWSFooterPopoverController?
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {
            if owner?.handleKey(code: event.keyCode, shift: event.modifierFlags.contains(.shift)) == true { return }
            super.keyDown(with: event)
        }
        override func cancelOperation(_ sender: Any?) { owner?.closeHandler?() }
    }

    final class FlippedView: NSView { override var isFlipped: Bool { true } }

    final class Row {
        let view = NSView()
        let name = NSTextField(labelWithString: "")
        let state = NSTextField(labelWithString: "")
        var button: FocusButton?
        var id = ""
        var operation = ""
        var payload: [String: Any] = [:]
    }

    private let header = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let listStack = NSStackView()
    private let footerStack = NSStackView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private var listHeight: NSLayoutConstraint?
    private(set) var rows: [Row] = []
    private(set) var signInAll: FocusButton?
    private(set) var reminders: FocusButton?
    private(set) var manage: FocusButton?
    private var structure: [String] = []
    private var needing: [String] = []
    private var alerted: [String] = []
    var focusedKey = ""

    public override func loadView() {
        let root = RootView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        root.owner = self
        root.identifier = NSUserInterfaceItemIdentifier("aws-footer-popover")
        root.setAccessibilityIdentifier("aws-footer-popover")
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel("AWS sign-ins")

        header.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.lineBreakMode = .byTruncatingTail
        header.identifier = NSUserInterfaceItemIdentifier("aws-footer-scope")

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        list.addSubview(listStack)
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = 8

        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.identifier = NSUserInterfaceItemIdentifier("aws-footer-note")

        let outer = NSStackView(views: [header, scroll, footerStack])
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 10
        outer.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        outer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(outer)
        let height = scroll.heightAnchor.constraint(equalToConstant: 40)
        listHeight = height
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.width),
            outer.leadingAnchor.constraint(equalTo: root.leadingAnchor), outer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            outer.topAnchor.constraint(equalTo: root.topAnchor), outer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.widthAnchor.constraint(equalToConstant: Self.width - 32), height,
            footerStack.widthAnchor.constraint(equalToConstant: Self.width - 32),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            listStack.leadingAnchor.constraint(equalTo: list.leadingAnchor), listStack.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            listStack.topAnchor.constraint(equalTo: list.topAnchor), listStack.bottomAnchor.constraint(equalTo: list.bottomAnchor),
        ])
        view = root
    }

    // MARK: Content

    /// Draws a presentation. `waiting` lists the sign-ins that Sign In to All
    /// has queued and not yet started.
    @objc(applyFooter:scope:local:waiting:remindersEnabled:)
    public func apply(footer: NSDictionary, scope: String, local: Bool, waiting: [String], remindersEnabled: Bool) {
        _ = view
        let value = footer as? [String: Any] ?? [:]
        let entries = value["rows"] as? [[String: Any]] ?? []
        let all = value["signInAllCount"] as? Int ?? 0
        header.stringValue = "AWS sign-ins on " + (scope.isEmpty ? "This Mac" : scope)
        func action(_ entry: [String: Any]) -> [String: Any]? { entry["action"] as? [String: Any] }
        // Which profiles are behind a problem in the footer, a few by name.
        let problems: [[String: String]] = value["problems"] as? [[String: String]] ?? []
        var problemLines: [String] = []
        for problem in problems.prefix(Self.maximumProblems) {
            let name = problem["name"] ?? "", detail = problem["detail"] ?? ""
            problemLines.append(name.isEmpty ? detail : name + " · " + detail)
        }
        if problems.count > Self.maximumProblems { problemLines.append("and \(problems.count - Self.maximumProblems) more") }
        // Rebuild only when the set of controls changes. Otherwise the text is
        // updated in place, so a countdown tick never disturbs a click or the focus.
        let wanted = entries.map { ($0["id"] as? String ?? "") + "|" + ($0["group"] as? String ?? "") + "|" + (action($0)?["title"] as? String ?? "") }
            + ["all:\(local && all >= 2)", "local:\(local)"] + problemLines
        if wanted != structure {
            structure = wanted
            rebuild(entries, local: local, showAll: local && all >= 2, problems: problemLines)
        }
        let busy = entries.contains { $0["phase"] as? String == "signingIn" }
        for (row, entry) in zip(rows, entries) {
            let title = entry["title"] as? String ?? "AWS sign-in"
            let queued = waiting.contains(row.id)
            let unused = entry["group"] as? String == "unused"
            let line = queued ? "Waiting to sign in…" : unused ? "" : entry["state"] as? String ?? ""
            row.name.stringValue = title
            row.name.toolTip = title
            row.state.stringValue = line
            row.state.isHidden = line.isEmpty
            row.state.toolTip = line
            row.state.textColor = entry["attention"] as? Bool == true && !queued ? .systemOrange : .secondaryLabelColor
            row.view.setAccessibilityLabel(line.isEmpty ? title + ", not signed in" : title + ", " + line)
            if let button = row.button, let action = action(entry) {
                row.operation = action["operation"] as? String ?? ""
                row.payload = action["payload"] as? [String: Any] ?? [:]
                button.title = action["title"] as? String ?? ""
                button.isEnabled = action["enabled"] as? Bool == true && !queued
                button.setAccessibilityLabel(action["hint"] as? String ?? button.title)
            }
        }
        if let signInAll {
            signInAll.isEnabled = !busy && waiting.isEmpty
            signInAll.title = busy || !waiting.isEmpty ? "Sign In to All" : "Sign In to All (\(all))"
            signInAll.setAccessibilityLabel("Sign in to all \(all) AWS sign-ins that need it")
        }
        reminders?.state = remindersEnabled ? .on : .off
        note.stringValue = local ? "" : "Sign-ins are renewed on \(scope.isEmpty ? "that Mac" : scope)."
        needing = entries.filter { $0["needsSignIn"] as? Bool == true && action($0)?["enabled"] as? Bool == true }.compactMap { $0["id"] as? String }
        alerted = entries.filter { $0["attention"] as? Bool == true && action($0)?["enabled"] as? Bool == true }.compactMap { $0["id"] as? String }
        resize()
        // A control that went away or was disabled hands the focus on.
        if let window = view.window, viewIfLoadedInWindow {
            let current = window.firstResponder as? FocusButton
            if current == nil || current?.isEnabled == false || current?.window == nil { restoreFocus() }
        }
    }

    private var viewIfLoadedInWindow: Bool { isViewLoaded && view.window != nil }

    private func rebuild(_ entries: [[String: Any]], local: Bool, showAll: Bool, problems: [String]) {
        listStack.arrangedSubviews.forEach { listStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        footerStack.arrangedSubviews.forEach { footerStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        rows = []
        var groupShown = false
        for entry in entries {
            if entry["group"] as? String == "unused", !groupShown {
                groupShown = true
                let label = NSTextField(labelWithString: "Not signed in")
                label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
                label.textColor = .tertiaryLabelColor
                label.identifier = NSUserInterfaceItemIdentifier("aws-footer-group")
                label.setAccessibilityRole(.staticText)
                let holder = NSView()
                holder.translatesAutoresizingMaskIntoConstraints = false
                label.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(label)
                NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: holder.leadingAnchor), label.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -2),
                                             label.topAnchor.constraint(equalTo: holder.topAnchor, constant: rows.isEmpty ? 0 : 10)])
                listStack.addArrangedSubview(holder)
                holder.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
            let row = Row()
            row.id = entry["id"] as? String ?? ""
            row.view.translatesAutoresizingMaskIntoConstraints = false
            row.view.identifier = NSUserInterfaceItemIdentifier("aws-footer-row")
            row.view.setAccessibilityElement(true)
            row.view.setAccessibilityRole(.group)
            row.name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            row.name.lineBreakMode = .byTruncatingMiddle
            row.name.identifier = NSUserInterfaceItemIdentifier("aws-footer-name")
            row.state.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            row.state.lineBreakMode = .byTruncatingTail
            row.state.identifier = NSUserInterfaceItemIdentifier("aws-footer-state")
            let text = NSStackView(views: [row.name, row.state])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 1
            text.translatesAutoresizingMaskIntoConstraints = false
            row.view.addSubview(text)
            for field in [row.name, row.state] {
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            }
            var trailing = row.view.trailingAnchor
            var gap: CGFloat = 0
            if local, entry["action"] is [String: Any] {
                let button = FocusButton(title: "", target: self, action: #selector(rowAction(_:)))
                button.owner = self
                button.key = "row:" + row.id
                button.bezelStyle = .rounded
                button.controlSize = .regular
                button.identifier = NSUserInterfaceItemIdentifier("aws-footer-action")
                button.setAccessibilityIdentifier("aws-footer-action")
                button.translatesAutoresizingMaskIntoConstraints = false
                button.setContentCompressionResistancePriority(.required, for: .horizontal)
                button.setContentHuggingPriority(.required, for: .horizontal)
                row.view.addSubview(button)
                NSLayoutConstraint.activate([button.trailingAnchor.constraint(equalTo: row.view.trailingAnchor, constant: -2),
                                             button.centerYAnchor.constraint(equalTo: row.view.centerYAnchor)])
                row.button = button
                trailing = button.leadingAnchor
                gap = -10
            }
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: row.view.leadingAnchor),
                text.trailingAnchor.constraint(lessThanOrEqualTo: trailing, constant: gap),
                text.centerYAnchor.constraint(equalTo: row.view.centerYAnchor),
                text.topAnchor.constraint(greaterThanOrEqualTo: row.view.topAnchor, constant: 4),
                row.view.heightAnchor.constraint(greaterThanOrEqualToConstant: entry["group"] as? String == "unused" ? 32 : 42),
            ])
            listStack.addArrangedSubview(row.view)
            row.view.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            rows.append(row)
        }

        func button(_ title: String, _ key: String, _ identifier: String, _ action: Selector) -> FocusButton {
            let button = FocusButton(title: title, target: self, action: action)
            button.owner = self
            button.key = key
            button.bezelStyle = .rounded
            button.identifier = NSUserInterfaceItemIdentifier(identifier)
            button.setAccessibilityIdentifier(identifier)
            return button
        }
        signInAll = nil; reminders = nil
        if !problems.isEmpty {
            let heading = NSTextField(labelWithString: "Profiles that need attention")
            heading.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            heading.textColor = .secondaryLabelColor
            heading.identifier = NSUserInterfaceItemIdentifier("aws-footer-problems")
            var views: [NSView] = [heading]
            for text in problems {
                let line = NSTextField(labelWithString: text)
                line.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                line.textColor = text.hasPrefix("and ") ? .secondaryLabelColor : .systemOrange
                line.lineBreakMode = .byTruncatingMiddle
                line.toolTip = text
                line.identifier = NSUserInterfaceItemIdentifier("aws-footer-problem")
                line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                views.append(line)
            }
            let block = NSStackView(views: views)
            block.orientation = .vertical
            block.alignment = .leading
            block.spacing = 2
            block.setAccessibilityElement(true)
            block.setAccessibilityRole(.group)
            block.setAccessibilityLabel("Profiles that need attention: " + problems.joined(separator: ", "))
            footerStack.addArrangedSubview(block)
            block.widthAnchor.constraint(lessThanOrEqualTo: footerStack.widthAnchor).isActive = true
        }
        if showAll {
            let all = button("Sign In to All", "all", "aws-footer-sign-in-all", #selector(signInToAll(_:)))
            signInAll = all
            footerStack.addArrangedSubview(all)
        }
        let line = NSBox()
        line.boxType = .separator
        footerStack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        if local {
            let check = FocusButton(checkboxWithTitle: "Remind Me Before Sign-Ins End", target: self, action: #selector(toggleReminders(_:)))
            check.owner = self
            check.key = "reminders"
            check.identifier = NSUserInterfaceItemIdentifier("aws-footer-reminders")
            check.setAccessibilityIdentifier("aws-footer-reminders")
            check.toolTip = "Shows a notification about \(Int(TDBAWSSignInReminders.leadTime / 60)) minutes before an AWS sign-in on this Mac ends."
            reminders = check
            footerStack.addArrangedSubview(check)
        } else {
            footerStack.addArrangedSubview(note)
        }
        let manage = button("Manage AWS Profiles…", "manage", "aws-footer-manage", #selector(manageProfiles(_:)))
        self.manage = manage
        footerStack.addArrangedSubview(manage)
    }

    private func resize() {
        listStack.layoutSubtreeIfNeeded()
        let wanted = listStack.fittingSize.height
        listHeight?.constant = max(20, min(wanted, Self.maximumListHeight))
        view.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: view.fittingSize.height)
        if preferredContentSize != size { preferredContentSize = size }
    }

    // MARK: Actions

    @objc private func rowAction(_ sender: FocusButton) {
        guard let row = rows.first(where: { $0.button === sender }), !row.operation.isEmpty else { return }
        operationHandler?(row.operation, row.payload as NSDictionary, row.id)
    }

    @objc private func signInToAll(_ sender: Any?) { signInAllHandler?() }
    @objc private func manageProfiles(_ sender: Any?) { manageHandler?() }
    @objc private func toggleReminders(_ sender: NSButton) { remindersHandler?(sender.state == .on) }

    // MARK: Keyboard

    /// Every control that can take the focus, top to bottom.
    var controls: [FocusButton] {
        (rows.compactMap(\.button) + [signInAll, reminders, manage].compactMap { $0 }).filter(\.isEnabled)
    }

    var focused: FocusButton? { controls.first { $0.key == focusedKey } }

    private func focus(_ button: FocusButton?) {
        guard let button else { return }
        focusedKey = button.key
        view.window?.makeFirstResponder(button)
    }

    private func restoreFocus() {
        if let focused { focus(focused) } else { focusFirstNeedingAction() }
    }

    /// Puts the focus on the first sign-in that needs a sign-in, then the
    /// first that is about to end, then the first row. Return then renews it.
    @objc public func focusFirstNeedingAction() {
        let wanted = needing.first ?? alerted.first
        focus(rows.first { $0.id == wanted && $0.button?.isEnabled == true }?.button ?? controls.first)
    }

    /// Puts the focus on one sign-in's button. False when it has none.
    @objc(focusSignIn:) public func focus(signIn: String) -> Bool {
        guard let button = rows.first(where: { $0.id == signIn })?.button, button.isEnabled else { return false }
        focus(button)
        return true
    }

    /// Tab and the arrow keys move between the buttons, Return and Space
    /// press the focused one, and Escape closes. True when the key was used.
    @discardableResult
    func handleKey(code: UInt16, shift: Bool) -> Bool {
        let all = controls
        func move(_ step: Int) -> Bool {
            guard !all.isEmpty else { return true }
            let index = all.firstIndex { $0.key == focusedKey }
            focus(all[index.map { ($0 + step + all.count) % all.count } ?? (step > 0 ? 0 : all.count - 1)])
            return true
        }
        switch code {
        case 48: return move(shift ? -1 : 1)        // Tab
        case 125: return move(1)                    // Down
        case 126: return move(-1)                   // Up
        case 36, 76, 49:                            // Return, Enter, Space
            guard let focused else { return false }
            focused.performClick(nil)
            return true
        case 53:                                    // Escape
            closeHandler?()
            return true
        default: return false
        }
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        restoreFocus()
    }

    // MARK: Review images

    /// Writes a picture of the popover's content for review. Fixture data only.
    func writeSnapshot(named name: String, to directory: String) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: preferredContentSize), styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        let holder = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
        window.contentView = holder
        view.removeFromSuperview()
        view.frame = holder.bounds
        holder.addSubview(view)
        holder.layoutSubtreeIfNeeded()
        defer { view.removeFromSuperview() }
        guard let image = holder.bitmapImageRepForCachingDisplay(in: holder.bounds) else { return }
        holder.cacheDisplay(in: holder.bounds, to: image)
        guard let output = holder.bitmapImageRepForCachingDisplay(in: holder.bounds), let context = NSGraphicsContext(bitmapImageRep: output) else { return }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        NSColor(calibratedWhite: 0.16, alpha: 1).setFill(); holder.bounds.fill()
        image.draw(in: holder.bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? output.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }
}

@objc(TDBAWSFooterPopoverTests)
public final class TDBAWSFooterPopoverTests: NSObject {
    private struct Failure: Error { let message: String }

    @objc public static func run() -> Bool {
        do {
            let count = try checks()
            print("AWS footer popover checks: \(count) passed")
            return true
        } catch let failure as Failure {
            print("AWS footer popover check failed: \(failure.message)")
        } catch {
            print("AWS footer popover check failed: \(error)")
        }
        return false
    }

    private static func checks() throws -> Int {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else { throw Failure(message: message) }
            count += 1
        }
        let clock = 1_800_000_000.0
        let now = Date(timeIntervalSince1970: clock)
        func signIn(_ name: String, state: String = "signedIn", left: Double? = nil, used: Bool = true, ended: Double? = nil,
                    estimate: Bool = true, restart: Bool = true) -> [String: Any] {
            var value: [String: Any] = ["id": "id-" + name, "kind": "sso", "name": name, "state": state, "endIsEstimate": estimate,
                                        "canRestart": restart, "start": ["ssoSession": name]]
            if used { value["signedInAt"] = clock - 3600 }
            if let left { value["expectedEnd"] = clock + left }
            if let ended { value["endedAt"] = clock + ended }
            return value
        }
        func footer(_ signIns: [[String: Any]], local: Bool = true, at offset: Double = 0) -> NSDictionary {
            TDBAWSFooterPresentation.footer(for: ["state": "ready", "summary": ["title": "AWS · 2 ready", "state": "ready", "detail": "", "attentionCount": 0],
                                                  "catalog": ["signIns": signIns, "signInAttempt": "00000000-0000-4000-8000-000000000001"]] as NSDictionary,
                                            local: local, now: now.addingTimeInterval(offset))
        }
        func popover(_ signIns: [[String: Any]], local: Bool = true, scope: String = "This Mac", waiting: [String] = []) -> TDBAWSFooterPopoverController {
            let controller = TDBAWSFooterPopoverController()
            controller.apply(footer: footer(signIns, local: local), scope: scope, local: local, waiting: waiting, remindersEnabled: true)
            return controller
        }
        func labels(_ root: NSView, _ identifier: String) -> [String] {
            var found: [String] = []
            func walk(_ view: NSView) {
                if view.identifier?.rawValue == identifier, !view.isHidden, let field = view as? NSTextField { found.append(field.stringValue) }
                view.subviews.forEach(walk)
            }
            walk(root)
            return found
        }
        let directory = ProcessInfo.processInfo.environment["TERMINALDB_AWS_FOOTER_SNAPSHOTS"]
        func snapshot(_ controller: TDBAWSFooterPopoverController, _ name: String) {
            if let directory { controller.writeSnapshot(named: name, to: directory) }
        }

        // Two healthy sign-ins.
        let healthy = [signIn("company-sso", left: 8 * 3600), signIn("console-admin", left: 11 * 3600, estimate: false, restart: false)]
        var controller = popover(healthy)
        var operations: [(String, [String: Any], String)] = []
        var allRequests = 0, manageRequests = 0, closes = 0
        var reminderChanges: [Bool] = []
        func wire(_ controller: TDBAWSFooterPopoverController) {
            controller.operationHandler = { operations.append(($0, $1 as? [String: Any] ?? [:], $2)) }
            controller.signInAllHandler = { allRequests += 1 }
            controller.manageHandler = { manageRequests += 1 }
            controller.remindersHandler = { reminderChanges.append($0) }
            controller.closeHandler = { closes += 1 }
        }
        wire(controller)
        try check(labels(controller.view, "aws-footer-scope") == ["AWS sign-ins on This Mac"], "the popover names the Mac")
        try check(controller.rows.map(\.name.stringValue) == ["company-sso", "console-admin"], "one row for each sign-in")
        try check(controller.rows[0].state.stringValue.hasPrefix("8 h left · until about ") && controller.rows[1].state.stringValue.hasPrefix("11 h left · until ") &&
                  !controller.rows[1].state.stringValue.contains("about"), "one state line for each row")
        try check(controller.rows.map { $0.button?.title ?? "" } == ["Reauthenticate", "Reauthenticate"] && controller.rows.allSatisfy { $0.button?.isEnabled == true }, "each row has one button")
        try check(controller.signInAll == nil && controller.manage?.title == "Manage AWS Profiles…" && controller.reminders?.title == "Remind Me Before Sign-Ins End" &&
                  controller.reminders?.state == .on, "the footer area")
        try check(controller.rows[0].button?.accessibilityLabel() == "Reauthenticate company-sso" &&
                  controller.rows[0].view.accessibilityLabel()?.hasPrefix("company-sso, 8 h left") == true, "rows and buttons are labelled for VoiceOver")
        try check(controller.preferredContentSize.width == TDBAWSFooterPopoverController.width && controller.preferredContentSize.height > 120 &&
                  controller.preferredContentSize.height < 260, "the popover is sized to its content")
        controller.rows[0].button?.performClick(nil)
        try check(operations.count == 1 && operations[0].0 == "aws.signIn.start" && operations[0].1["ssoSession"] as? String == "company-sso" &&
                  operations[0].1["restart"] as? Bool == true && operations[0].2 == "id-company-sso", "Reauthenticate restarts that sign-in")
        controller.rows[1].button?.performClick(nil)
        try check(operations.count == 2 && operations[1].1["restart"] == nil && operations[1].2 == "id-console-admin", "a sign-in that cannot restart is started plainly")
        controller.manage?.performClick(nil)
        controller.reminders?.performClick(nil)
        try check(manageRequests == 1 && reminderChanges == [false], "the footer controls report")
        snapshot(controller, "signed-in")

        // Keyboard: Tab and arrows move, Return presses, Escape closes.
        controller.focusFirstNeedingAction()
        try check(controller.focusedKey == "row:id-company-sso", "with nothing pressing the first row has the focus")
        try check(controller.handleKey(code: 48, shift: false) && controller.focusedKey == "row:id-console-admin", "Tab moves down")
        try check(controller.handleKey(code: 125, shift: false) && controller.focusedKey == "reminders", "Down moves on to the footer")
        try check(controller.handleKey(code: 125, shift: false) && controller.focusedKey == "manage", "Down reaches the last control")
        try check(controller.handleKey(code: 48, shift: false) && controller.focusedKey == "row:id-company-sso", "Tab wraps to the top")
        try check(controller.handleKey(code: 48, shift: true) && controller.focusedKey == "manage", "Shift Tab wraps to the bottom")
        try check(controller.handleKey(code: 126, shift: false) && controller.handleKey(code: 126, shift: false) && controller.focusedKey == "row:id-console-admin", "Up moves back")
        try check(controller.handleKey(code: 36, shift: false) && operations.count == 3 && operations[2].2 == "id-console-admin", "Return presses the focused button")
        try check(controller.handleKey(code: 76, shift: false) && operations.count == 4, "Enter presses the focused button")
        try check(controller.handleKey(code: 53, shift: false) && closes == 1, "Escape closes")
        try check(!controller.handleKey(code: 0, shift: false), "other keys are left alone")
        try check(controller.focus(signIn: "id-company-sso") && controller.focusedKey == "row:id-company-sso" && !controller.focus(signIn: "missing"), "a sign-in can be focused by id")

        // A countdown tick updates the text in place and keeps the buttons.
        let firstButton = controller.rows[0].button
        controller.apply(footer: footer(healthy, at: 3600), scope: "This Mac", local: true, waiting: [], remindersEnabled: false)
        try check(controller.rows[0].button === firstButton && controller.rows[0].state.stringValue.hasPrefix("7 h left") &&
                  controller.focusedKey == "row:id-company-sso" && controller.reminders?.state == .off, "a tick keeps the controls and the focus")

        // Ending soon: the state line draws attention, seconds in the last ten minutes.
        let ending = [signIn("company-sso", left: 20 * 60), signIn("console-admin", left: 581, estimate: false, restart: false), signIn("data-sso", left: 6 * 3600)]
        controller = popover(ending); wire(controller)
        try check(controller.rows.map(\.name.stringValue) == ["console-admin", "company-sso", "data-sso"], "the sign-in that ends soonest leads, and the healthy one is last")
        try check(controller.rows[1].state.stringValue.hasPrefix("20 min left · until about ") && controller.rows[1].state.textColor == .systemOrange &&
                  controller.rows[0].state.stringValue.hasPrefix("9:41 left · until ") && controller.rows[2].state.textColor == .secondaryLabelColor, "rows that end soon stand out")
        controller.focusFirstNeedingAction()
        try check(controller.focusedKey == "row:id-console-admin", "the sign-in that ends soonest gets the focus")
        snapshot(controller, "ending-soon")

        // Ended: Sign In buttons, Sign In to All for two or more, focus on the first.
        let ended = [signIn("data-sso", left: 6 * 3600), signIn("company-sso", state: "signedOut", ended: -600), signIn("console-admin", left: -30, restart: false)]
        controller = popover(ended); wire(controller)
        try check(controller.rows.map(\.name.stringValue) == ["company-sso", "console-admin", "data-sso"], "sign-ins that need a sign-in are listed above the healthy one")
        try check(controller.rows.map { $0.button?.title ?? "" } == ["Sign In", "Sign In", "Reauthenticate"], "ended rows offer Sign In")
        try check(controller.rows[0].state.stringValue.hasPrefix("Signed out · ended ") && controller.rows[1].state.stringValue.hasPrefix("May have ended · about "), "ended state lines")
        try check(controller.signInAll?.title == "Sign In to All (2)" && controller.signInAll?.isEnabled == true, "Sign In to All appears for two")
        controller.focusFirstNeedingAction()
        try check(controller.focusedKey == "row:id-company-sso", "the first sign-in that needs a sign-in has the focus")
        try check(controller.handleKey(code: 36, shift: false) && operations.last?.2 == "id-company-sso" && operations.last?.1["restart"] == nil, "Return signs in to it")
        controller.signInAll?.performClick(nil)
        try check(allRequests == 1, "Sign In to All reports")
        try check(controller.controls.map(\.key) == ["row:id-company-sso", "row:id-console-admin", "row:id-data-sso", "all", "reminders", "manage"], "the keyboard order follows the layout")
        snapshot(controller, "ended")
        try check(popover([ended[0], ended[1]]).signInAll == nil, "one sign-in to renew needs no Sign In to All")

        // Signing in, with the rest of a Sign In to All run waiting.
        var signing = ended
        signing[1]["state"] = "signingIn"
        controller = popover(signing, waiting: ["id-console-admin"]); wire(controller)
        try check(controller.rows[1].state.stringValue == "Signing in…" && controller.rows[1].button?.title == "Cancel" && controller.rows[1].button?.isEnabled == true, "the running sign-in can be cancelled")
        try check(controller.rows.map(\.name.stringValue) == ["console-admin", "company-sso", "data-sso"], "a sign-in still to do leads the one in progress")
        try check(controller.rows[0].state.stringValue == "Waiting to sign in…" && controller.rows[0].button?.isEnabled == false && controller.rows[2].button?.isEnabled == false, "the others wait")
        controller.rows[1].button?.performClick(nil)
        try check(operations.last?.0 == "aws.signIn.cancel" && operations.last?.1["signInAttempt"] as? String == "00000000-0000-4000-8000-000000000001", "Cancel names the running attempt")
        try check(controller.controls.map(\.key) == ["row:id-company-sso", "reminders", "manage"], "disabled buttons are skipped by the keyboard")
        controller.focusFirstNeedingAction()
        try check(controller.focusedKey == "row:id-company-sso", "Cancel has the focus while signing in")
        snapshot(controller, "signing-in")
        // The same controller follows the state when the sign-in finishes.
        signing[1] = signIn("company-sso", left: 8 * 3600)
        controller.apply(footer: footer(signing), scope: "This Mac", local: true, waiting: [], remindersEnabled: true)
        try check(controller.rows.map(\.name.stringValue) == ["console-admin", "data-sso", "company-sso"] && controller.rows[2].button?.title == "Reauthenticate" &&
                  controller.rows[2].state.stringValue.hasPrefix("8 h left") && controller.signInAll == nil &&
                  controller.rows[0].button?.isEnabled == true, "the popover follows a finished sign-in, which moves below the others")

        // Sign-ins never used on this Mac come last, under a quiet heading.
        let mixed = [signIn("unused-sso", state: "signedOut", used: false), signIn("company-sso", left: 8 * 3600), signIn("spare-sso", state: "signedOut", used: false)]
        controller = popover(mixed)
        try check(controller.rows.map(\.name.stringValue) == ["company-sso", "spare-sso", "unused-sso"] && labels(controller.view, "aws-footer-group") == ["Not signed in"], "unused sign-ins are grouped after the others")
        try check(controller.rows[1].state.isHidden && controller.rows[1].button?.title == "Sign In" && controller.signInAll == nil &&
                  controller.rows[1].view.accessibilityLabel() == "spare-sso, not signed in", "unused rows are quiet")
        controller = popover([mixed[0], mixed[2]])
        try check(labels(controller.view, "aws-footer-group").isEmpty && controller.rows[0].state.stringValue == "Not signed in" && controller.signInAll == nil &&
                  controller.rows.allSatisfy { $0.button?.title == "Sign In" }, "with nothing signed in the rows are listed plainly, and unused sign-ins are not offered together")
        snapshot(controller, "not-signed-in")

        // One ended two days ago and one signed out now: both count.
        var old = signIn("old-sso", state: "signedOut", ended: -2 * 86400)
        old["signedInAt"] = clock - 3 * 86400
        controller = popover([signIn("data-sso", left: 6 * 3600), old, signIn("company-sso", state: "signedOut", ended: -60)])
        try check(controller.rows.map(\.name.stringValue) == ["company-sso", "old-sso", "data-sso"] && controller.signInAll?.title == "Sign In to All (2)", "a sign-in that ended two days ago is counted by Sign In to All")
        try check(controller.rows[0].state.textColor == .systemOrange && controller.rows[1].state.textColor == .secondaryLabelColor &&
                  controller.rows[1].state.stringValue.hasPrefix("Signed out · ended ") && controller.rows[1].button?.title == "Sign In", "the old one is listed quietly")
        snapshot(controller, "ended-long-ago")

        // A profile problem is named below the rows.
        func withProblems(_ count: Int) -> NSDictionary {
            var value = footer(healthy) as? [String: Any] ?? [:]
            let all: [[String: String]] = (1...6).map { ["name": "analytics-\($0)", "detail": "AWS access denied"] }
            value["problems"] = Array(all.prefix(count))
            return value as NSDictionary
        }
        controller = TDBAWSFooterPopoverController()
        controller.apply(footer: withProblems(2), scope: "This Mac", local: true, waiting: [], remindersEnabled: true)
        try check(labels(controller.view, "aws-footer-problems") == ["Profiles that need attention"] &&
                  labels(controller.view, "aws-footer-problem") == ["analytics-1 · AWS access denied", "analytics-2 · AWS access denied"], "the popover names the profiles with a problem")
        snapshot(controller, "profile-problem")
        controller.apply(footer: withProblems(6), scope: "This Mac", local: true, waiting: [], remindersEnabled: true)
        try check(labels(controller.view, "aws-footer-problem").count == 5 && labels(controller.view, "aws-footer-problem").last == "and 2 more", "a long list of problems is bounded")
        controller.apply(footer: withProblems(0), scope: "This Mac", local: true, waiting: [], remindersEnabled: true)
        try check(labels(controller.view, "aws-footer-problems").isEmpty && labels(controller.view, "aws-footer-problem").isEmpty, "the list goes away with the problem")
        var unnamed = footer(healthy) as? [String: Any] ?? [:]
        unnamed["problems"] = [["name": "", "detail": "Access denied"]]
        controller.apply(footer: unnamed as NSDictionary, scope: "This Mac", local: true, waiting: [], remindersEnabled: true)
        try check(labels(controller.view, "aws-footer-problem") == ["Access denied"], "a problem without a profile name is still said")

        // Many sign-ins scroll inside a bounded popover.
        var many = (1...14).map { signIn("team-\($0)-sso", left: Double($0) * 3600) }
        many.append(signIn("unused-sso", state: "signedOut", used: false))
        controller = popover(many)
        try check(controller.rows.count == 15 && controller.preferredContentSize.height < 520, "many sign-ins stay inside a bounded popover")
        snapshot(controller, "many-sign-ins")

        // Long names are shortened in the middle and keep their button.
        let long = [signIn("a-remarkably-long-sso-session-name-for-the-platform-engineering-organisation", left: 3 * 3600),
                    signIn("another-very-long-console-profile-name-used-by-finance-and-operations", state: "signedOut", ended: -60)]
        controller = popover(long)
        controller.view.layoutSubtreeIfNeeded()
        try check(controller.rows.allSatisfy { row in
            guard let button = row.button else { return false }
            return button.frame.width >= button.fittingSize.width - 1 && row.name.frame.maxX <= button.frame.minX && row.name.toolTip == row.name.stringValue
        }, "a long name never pushes the button out")
        try check(controller.preferredContentSize.width == TDBAWSFooterPopoverController.width, "a long name does not widen the popover")
        snapshot(controller, "long-names")

        // A tab on another Mac: state only.
        controller = popover(ended, local: false, scope: "Office Mac"); wire(controller)
        try check(labels(controller.view, "aws-footer-scope") == ["AWS sign-ins on Office Mac"] && controller.rows.count == 3 && controller.rows.allSatisfy { $0.button == nil } &&
                  controller.signInAll == nil && controller.reminders == nil, "a remote Mac has no sign-in buttons")
        try check(labels(controller.view, "aws-footer-note") == ["Sign-ins are renewed on Office Mac."] && controller.controls.map(\.key) == ["manage"], "a remote Mac explains itself")
        controller.focusFirstNeedingAction()
        try check(controller.focusedKey == "manage" && controller.handleKey(code: 36, shift: false) && manageRequests == 2, "Return opens the profiles on a remote Mac")
        snapshot(controller, "remote")
        return count
    }
}
