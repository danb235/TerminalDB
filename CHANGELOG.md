# Changelog

All notable changes to TerminalDB are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and TerminalDB uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Show when your AWS sign-ins end in the terminal footer, quietly. With more
  than an hour left it shows only the soonest end, such as `AWS · 8h`. In a
  sign-in's last hour it names the sign-in and counts minutes, then minutes
  and seconds in the last ten minutes. The text is highlighted when 30
  minutes or less remain. An ended sign-in reads `AWS · Sign in to` its name,
  and several read `AWS · Sign in · 2`.
- Click **AWS** in the footer for a popover with one row per sign-in, each
  with **Sign In**, **Reauthenticate** or **Cancel**, and **Manage AWS
  Profiles…** to open Accounts. It can be used from the keyboard. Sign-ins
  that need you are listed first, then one in progress, then those in their
  last hour, then the rest by time left.
- Open the same popover with **AWS Sign-Ins…** in the TerminalDB menu, or
  Control Command A.
- Sign in to every AWS sign-in that needs it, one browser sign-in at a time,
  with **Sign In to All** in the popover and in Accounts, or **Sign In to All
  AWS Sign-Ins** in the TerminalDB menu. The sign-ins run in the order the
  popover lists them. **Cancel** on the running sign-in stops the rest.
- Remind you with a notification about 15 minutes before an AWS sign-in on
  this Mac ends, with a button that renews that sign-in. Reminders are on by
  default, macOS asks for notification permission first, and **Remind Me
  Before Sign-Ins End** in the popover turns them off.
- Add an AWS IAM Identity Center sign-in with **Add…**: enter its start URL,
  Region and a name, sign in, then pick accounts and roles from a list loaded
  from AWS. Each one becomes a profile. **Add Profiles…** adds more later.
- Add an AWS console sign-in (`aws login`) with **Add…**. Its profile is
  written only after the browser sign-in succeeds.
- Edit and delete AWS sign-ins and profiles with **Edit Sign-In…**, **Remove
  Sign-In…**, **Edit…** and **Delete Profile…**. Changes are written to
  `~/.aws/config` on this Mac atomically, with a private backup, and keep your
  comments and unknown settings. An edit that stops sharing a profile warns
  you first.
- Say in the **Remove Sign-In…** and **Delete Profile…** confirmations that a
  backup of the previous file is kept in TerminalDB's private AWS backups,
  and open that folder with **Show Backups in Finder** on This Mac. The
  folder's location is never sent to another Mac.
- Tell you in **Edit…** when another profile already uses the account and
  role you chose. You can still save, and both profiles give the same access.
- Check AWS access automatically after each sign-in and about hourly while
  signed in. Checks never share a profile or open a browser.
- Estimate when an AWS console sign-in ends, 12 hours after sign-in by
  default, and set its length with **Session Length**.
- Enter any session length from 15 minutes to 90 days with **Custom…** in
  **Session Length**.

### Changed

- Organize the AWS page of Accounts around sign-ins instead of a flat profile
  list. A sign-in is an IAM Identity Center SSO session with its profiles, or
  one console sign-in profile. Every sign-in has the same header: its name,
  its kind, one line with its state and the time left, and one button:
  **Sign In**, **Reauthenticate**, or **Cancel**.
- Collapse an SSO sign-in's profiles under it. Click the profile count to
  show them; the choice is remembered. A collapsed sign-in still reports
  profiles that need attention.
- Replace **Extend…** with **Reauthenticate**, a visible button on a signed-in
  sign-in. It ends only that SSO session and opens the browser for a full
  sign-in, with no confirmation sheet. Access already issued keeps working
  until it expires.
- Mark estimated end times with "about", because AWS does not report when a
  session ends. A sign-in that TerminalDB first sees already signed in shows
  no end time until your next sign-in.
- Lengthen the estimated session length when a session demonstrably outlives
  it, as well as shortening it when AWS ends a session early. A session that
  ends within 15 minutes teaches nothing, and a single end at under half the
  estimate is treated as a one-off unless it repeats. A length you set is
  never changed.
- Show a sign-in as signed out as soon as its cached token has expired and
  cannot be renewed, without waiting for the next access check.
- Show `AWS · Sign in` in the footer when no AWS sign-in is signed in.
- Sign an SSO sign-in out when its start URL or SSO Region is edited, because
  the old session does not belong to the new portal.
- Show **Checking…** on a profile while its access check is queued or
  running, and **Checked after sign-in** under a signed-out sign-in.
- Make AWS profile rows compact. A healthy profile is one line with **Ready**
  at the right, and a profile with something to do takes a second line. A
  profile shared from this Mac carries a small marker.
- List two profile names that use the same account and role as separate rows,
  each with its own **Edit…** and **Delete Profile…**, which act on exactly
  that row's name.
- Show a message under the AWS list only for a failure, something you must
  do, or a sign-in attempt that did not sign in. Progress and success are
  shown on the sign-in itself.
- Place the **Choose Macs** row below the sign-ins and **Other profiles**.
- Line up role names and profile names in two columns when adding profiles,
  and wrap a long profile name so all of it stays visible.
- Write the reason beside **Add…** when the AWS configuration cannot be
  changed, for example when its folder is read-only, instead of only in a
  tooltip.
- Show one **Cancel** for a running sign-in, on that sign-in.
- Title the standalone window **AWS Access on** followed by the Mac's name.
- Move sharing from a row button to each profile's actions menu, as **Share
  with Approved Macs** and **Stop Sharing…**. The Sharing page is unchanged.
  An unshared working profile reads **Ready**.
- Signing in never starts sharing a profile.
- Stop asking for sign-in in the footer for a sign-in that ended more than a
  day ago. It stays listed in the popover.
- Keep sign-in and profile management on the Mac that owns the configuration.
  **Add…**, editing, deleting, **Reauthenticate** and **Session Length** are
  not offered for a remote Mac, and adding, editing and deleting are disabled
  with the reason when `~/.aws/config` is not safely writable.

### Removed

- **Check Access** and the last checked time in the profile menu. Access is
  checked automatically, and the last check time is in the status line's
  tooltip. **Check Access** remains only as a row button for a Mac running an
  older TerminalDB, which does not check by itself.
- The **Share Access** row button. Share from the profile's actions menu.
- **Copy Profile Name**.
- **Sign In Here…** for a profile on this Mac. Use **Sign In** or
  **Reauthenticate** on its sign-in. A remote Mac's sign-in still offers
  **Sign In Here…**.
- **Sign In Without Ending Session**.

### Fixed

- When a new AWS sign-in is saved but signing in cannot start, say so, and
  let **Continue** start the sign-in without saving it again.
- Carry out an AWS profile or sign-in removal that you confirm while another
  AWS change is finishing, instead of asking you to try again.
- Show the AWS SSO session header, with its visible **Sign In** button and end
  time. Since 0.6.12 it never appeared, because the session data was dropped
  before it reached the Accounts pane.
- Support an `~/.aws/config` that is a symbolic link, as dotfile managers
  make. TerminalDB reads the file the link leads to and writes edits beside
  that file, so the link stays a link. Editing is turned off, with the reason,
  when the link leads into a folder that is read-only or not yours alone, or
  to a file that does not exist.
- Recover when a background service fails to start, for example after a macOS
  update, instead of showing **Reconnecting** indefinitely. TerminalDB confirms
  that each service answers, registers a stopped one again, and **Try Now**
  restarts it. Running shells are never stopped.
- Show advice about This Mac's background service, not LAN or VPN checks, when
  a local session cannot connect.

## [0.6.12] - 2026-11-11

### Changed

- Group AWS profiles by SSO session. Each session header shows when the
  sign-in ends, how many profiles it renews, and a visible **Sign In** button.
- Estimate when an AWS SSO session ends from your last sign-in. Set its length
  in the session's actions menu to match your AWS administrator's setting, or
  let TerminalDB measure it automatically.
- Start a new full-length AWS session with **Extend…**, which ends only that
  SSO session and opens the browser for a full sign-in.
- Show each AWS profile's status on one line, with a button only when there is
  something to do. Access checks and other actions move from Details to the
  profile's actions menu, and Sharing opens as its own page with **Back**.

### Fixed

- Show an ended AWS SSO session as **Signed out** with **Sign In**, instead of
  **Check failed** with no way to sign in.

Finish active terminal work before installing. Updating the session host ends
its running shells.

## [0.6.11] - 2026-11-06

### Fixed

- Keep typing responsive when several terminal sessions are open. Claude usage
  history and forecasts update in the background, with one result shared across
  sessions for each account.

Finish active terminal work before installing. Updating the session host ends
its running shells.

**Updating from 0.6.7 or earlier:** Quit TerminalDB and replace the app in
Applications using the latest ZIP. This one-time manual update enables
subsequent in-app updates.

## [0.6.10] - 2026-11-05

### Added

- Open Claude and AWS accounts directly from the main window's footer, with a
  shared Accounts pane that keeps the execution Mac visible.
- See AWS profile readiness at a glance and open profile details, access checks,
  and sign-in actions without navigating the application menu.

### Changed

- Keep the terminal visible beside Accounts in wide windows. Use a compact
  overlay in smaller windows, with consistent Claude and AWS navigation.
- Complete AWS browser sign-in on the Mac you are using. Approved sharing
  updates your other Macs while their account lists stay scoped to where the
  current terminal runs.
- Separate AWS credential validity from sign-in lifetime, show reconnection and
  attention states clearly, and keep status updates responsive without running
  credential checks just to draw the footer.

### Fixed

- Keep a required AWS sign-in and its retry action visible after an unsuccessful
  attempt, while preserving still-valid cached access.
- Offer an explicit switch to approved shared AWS access when a native sharing
  source needs recovery, so profile status matches the provider commands use.

## [0.6.9] - 2026-11-04

### Changed

- Show **Ready** for usable AWS profiles and renew selected access in the
  background. Keep expiry information and the optional **Check Access** action
  in each profile's **Details**.
- Clarify AWS sharing, automatic renewal, Claude sign-in renewal, and provider
  network activity on the marketing site.

### Fixed

- Ask for AWS sign-in only when the AWS CLI confirms authentication is needed.
  An expired cached SSO access token alone no longer prompts another browser
  sign-in when the CLI can refresh it silently.
- Distinguish AWS connection, permission, and access-check failures from an
  expired login. Preserve still-valid credentials during recovery and keep
  account sharing explicitly selected.

**Updating from 0.6.7 or earlier:** finish and save active terminal work, quit
TerminalDB, and replace the app in Applications using the latest ZIP. This
one-time manual update enables subsequent in-app updates.

## [0.6.8] - 2026-11-03

### Changed

- Build TerminalDB and its background helpers exclusively for Apple Silicon
  (M1 or later). Release builds retain optimized native code and macOS 13+
  compatibility, with smaller downloads and no Intel or Rosetta components.
- Validate the Apple Silicon architecture of the app and both background
  helpers before installing an update.

### Removed

- Intel Mac support.

**Updating from 0.6.7 or earlier:** download the latest ZIP from the release
page, finish and save active terminal work, quit TerminalDB and replace the app
in Applications. Older in-app updaters require a universal package and cannot
install this Apple Silicon-only update. Settings and paired-device identities
are preserved; subsequent updates use the in-app updater normally.

## [0.6.7] - 2026-11-03

### Changed

- Put Share Access and Use on This Mac directly in AWS profile rows. Add new
  shared profiles in one click when their names are unused; review existing
  profile migrations and name conflicts before changing their settings.
- Show where shared AWS access comes from, when it expires, and whether it is
  ready on this Mac. Offer Sync Now and a local sign-in fallback when needed.

### Fixed

- Renew the shared AWS SSO session from any of its profiles using TerminalDB's
  Sign In action. Show SSO renewal status separately from cached account access,
  keep sign-in available, and update related profiles after browser sign-in.
- Keep received AWS access ready when an original local SSO sign-in is expired,
  missing, or unavailable. Refreshing shared access does not require signing in
  again on the receiving Mac.


## [0.6.5] - 2026-11-03

TerminalDB now runs entirely in native macOS apps. Work across explicitly paired
Macs on your LAN or your existing VPN, without a TerminalDB cloud account.

**Upgrading from 0.5.x:** finish and save active work before installing; sessions
owned by the old app end when it quits. Pair your Macs again in
**Workstations → Add Mac** and approve the requested macOS background, Local
Network and Keychain permissions. Existing cloud enrollment does not establish
native device trust. Execution Macs must remain powered on, awake and logged in.

### Added

- Create terminals and reopen existing sessions on paired Macs from one native
  interface. Save internal addresses for routed VPNs and reconnect after viewing
  laptop sleep or network changes.
- Keep terminal sessions running when their tabs or the app close. Multiple Macs
  can view one session; **Take Control** transfers typing and terminal sizing,
  while **End Session** explicitly stops the shell and its work. Sessions do not
  survive execution-Mac logout, reboot or session-host failure.
- Share reusable Claude Code sign-ins for model requests across explicitly
  approved Macs, then choose an account for each terminal tab. Offline additions,
  renewals and removals synchronize when the Macs reconnect. Ordinary local
  Claude logins remain independent; an existing login needs a one-time reusable
  sign-in to share it.
- Share selected AWS SSO and console-login profiles using expiring access.
  Detect supported profiles from each Mac's `~/.aws/config`, sign in with the
  official AWS CLI, or share a current sign-in. Receiving Macs use an explicit
  one-time profile mapping.

### Changed

- New tabs, new windows and private sessions start on **This Mac** immediately.
  Choose another workstation explicitly; splits inherit their parent pane's Mac.
- Run commands, Claude, assistant inspections, approved patches, history,
  monitors, playbooks and project tools on the session's workstation. Keep
  appearance and keyboard preferences local. Saved workspaces remember Mac and
  session references; unavailable sessions restore as reconnectable views.
  Files remain on their hosting Mac; automatic file synchronization is not added.
- Give the terminal more space with a compact command bar, contextual control
  and recovery actions, and clear workstation labels. Use one searchable
  **Macs & Sessions** picker for new terminals and existing work.
- Switch Claude accounts from a compact menu and return directly to typing after
  the workstation confirms the change. A running command keeps its account;
  selecting another account can open a new tab on the same Mac.
- Use compact, aligned account rows, responsive tool panels, and automatically
  saved Claude and AWS sharing settings. Keep detailed usage, renewal and
  connection information available on demand.
- Recognize AWS profiles by their provider, account and role identity rather
  than their name. Preserve local aliases, distinguish same-named profiles that
  access different identities, and require approval before replacing a profile
  mapping. A managed receiving profile uses TerminalDB's **Sign In** action for
  renewal; choosing another local name preserves its original AWS login command.

### Fixed

- Keep zsh command history in the user's configured history file rather than
  temporary per-window configuration. Respect custom `HISTFILE` settings.
- Keep terminal input responsive during output and account-usage refreshes.
  Preserve ordered input, large pastes and terminal snapshots through temporary
  buffer pressure and reconnects without unnecessarily dropping the connection.
- Give the visible app and background helpers separate macOS identities so
  launching, quitting and recovery target the correct process after an upgrade.
- Clear stale discovery rows and fingerprints when pairing expires or restarts.
  Show only ready candidates, preserve device selection, separate test discovery
  from normal Macs, and offer **Open Terminal** when pairing finishes.
- Explain unavailable accounts and failed account changes. Preserve the original
  workstation when a busy session needs another account tab, and keep focus,
  selection and scroll position stable during background updates.
- Keep input-review and recovery messages visible while typing is blocked;
  provide explicit recovery for ended or unavailable sessions and prevent old
  pairing responses or approval state from carrying into a new attempt.

### Removed

- The browser terminal application, TerminalDB cloud-account and enrollment
  flows, and AWS-backed terminal relay. Terminal connectivity uses direct LAN or
  VPN routes; public terminal endpoints, router port forwarding and workstation
  relaying are not supported. The marketing/download site, updater, release
  automation and existing Claude integrations remain available.

### Security

- Require complete device-fingerprint comparison and approval on both Macs.
  Connections use mutually authenticated TLS with pinned device identities;
  device names and discovery advertisements do not establish trust.
- Keep Claude and AWS sharing independently off until explicitly enabled on both
  Macs. Approved Macs can forward received accounts and profiles through their
  other explicitly approved sharing connections. Store reusable Claude sign-ins
  and temporary AWS access in device-only Keychain items. AWS refresh tokens and
  console-login device keys stay with their owning CLI; ordinary rotating Claude
  credentials are not copied.
- Fence session changes with the current controller generation. Uncertain input
  remains blocked until the user reviews the terminal and is never automatically
  replayed. Recovery reattaches to the original execution Mac.
- Disabling sharing or removing a pairing stops future transfers; it cannot erase
  offline copies or credentials already held by running processes. AWS access
  retains its provider expiry. Revoke access with the provider when immediate
  termination is required. Claude.ai connectors still need their normal local
  sign-in.


## [0.5.6] - 2026-09-25

### Fixed

- In-app updates now validate both supported Mac architectures without a
  failing `lipo` verification command. When a terminal command is running,
  the update waits for the user to finish it instead of attempting to quit.

## [0.5.5] - 2026-09-25

### Changed

- TerminalDB opens directly to a usable terminal. Claude subscriptions are
  optional and can be added later from the Claude menu. Adding a subscription
  leaves sign-in as an explicit action.

### Fixed

- Sign In now opens Claude Code's subscription browser flow when supported by
  the installed CLI. Older CLI versions use visible terminal setup prompts.
  TerminalDB picks the newest CLI when multiple copies are installed.
- Adding or signing in to a subscription while a command is running opens a
  separate tab, preserving the current session and its account. Account cards
  show each subscription's sign-in and usage status.

## [0.5.4] - 2026-09-25

### Fixed

- Adding a Claude subscription account now starts the sign-in flow with older
  Claude Code installations, including versions that reject the former login
  command before opening a browser. TerminalDB also waits for the account
  dialog to close before sending the command, so its first character is not
  lost.

## [0.5.3] - 2026-09-12

### Added

- A Paste control in the remote terminal, and support for the browser's own
  paste shortcut and gesture. Pasting had no handler at all, so nothing
  reached the terminal. Multi-line text is delivered as text to a program
  that asked for bracketed paste, rather than as a run of commands.

### Fixed

- Viewing a session from the web app no longer shrinks the terminal on the
  Mac. A controller's screen size now applies only while that desktop window
  is hidden, minimised, covered or the screen is locked. Returning to the
  window restores its own size even if the controller never disconnected
  cleanly.
- A controller no longer stays unusable waiting for the Mac to redraw at its
  screen size. It shows the terminal at the size the Mac is using and keeps
  accepting input.

## [0.5.2] - 2026-09-08

### Added

- A live end-to-end check that drives the Remote web app against a real
  desktop TerminalDB on the same Mac, covering pairing, tab creation, terminal
  input, tab selection and tab closing. Run it with
  `npm run live:desktop -w @terminaldb/test-harness`.
- Remote tabs now show which tab the Mac itself has in front, separately from
  the tab the browser is viewing.

### Changed

- The browser no longer offers to close the last tab of a desktop window,
  because closing it would quit TerminalDB on that Mac. The Mac refuses the
  request as well.
- Busy tabs and Claude state now reach a browser as soon as they change
  instead of waiting for the next periodic refresh, so a tab running a
  command reports itself busy in about a second rather than up to five.
- A tab command the Mac declines now reports that one failure instead of
  putting the whole connection into a state that blocked typing until the
  next health exchange.

### Fixed

- Shell processes are now collected when their tab closes. Every closed tab
  used to leave a defunct process behind for as long as the application kept
  running.
- A tab whose shell exits on its own now closes instead of leaving a dead
  terminal, and stops waking the application on a closed descriptor.
- TerminalDB launched from a TerminalDB tab no longer layers one window's
  shell configuration on another's, which had stopped the tab title,
  directory and command hooks from reporting anything in that case.
- The Mac agent waits long enough for an idle browser's next health check
  before dropping it, so a quiet browser tab keeps receiving terminal output.
- The background tab self-check no longer depends on shell startup timing or
  on the working directory's name, and reports its two title checks
  separately.

## [0.5.1] - 2026-09-06

### Added

- A CloudWatch alarm on sustained WebSocket client errors for the remote relay,
  so a client that keeps sending to an expired peer is reported instead of
  silently generating rejected traffic.

### Fixed

- The Mac remote agent now drops controllers that have stopped sending for
  three minutes and reconciles against the server's trusted list. Previously
  it kept relaying terminal output, inventory, and health pongs to browsers
  whose server records had expired, producing hundreds of thousands of
  rejected relay messages per day.
- The marketing site and README download links now resolve to the latest
  GitHub release instead of the pinned v0.1.0 prerelease.

## [0.5.0] - 2026-08-31

### Added

- A pinned SwiftTerm terminal engine with mature ANSI/VT rendering,
  alternate-screen support, native scrollback and selection, and reliable
  resizing for interactive applications such as Claude Code.
- A collapsible command bar that returns its full height to the terminal while
  keeping account and usage status visible. It can be toggled from the title
  bar, the View menu, or with Command-Shift-B, and stays consistent across
  tabs and splits.

### Changed

- SwiftTerm now owns the terminal screen completely. Command status, History,
  Ask AI, rerun, and details remain in TerminalDB's separate command bar and
  local history instead of being inserted into the terminal buffer.
- The remote app now recovers cached account sessions and device inventory
  without flashing stale intermediate screens, and deployment boot failures
  show a recoverable TerminalDB error state instead of a blank page.

### Fixed

- Copying a live terminal selection remains stable, targets the active
  terminal, and no longer jumps or disappears during terminal refreshes.
  Dragging files into Claude Code now inserts their paths into the active
  prompt.
- Terminal prompts have comfortable top and left padding without changing PTY
  geometry or breaking full-screen terminal applications.
- Claude subscription status keeps independently available 5-hour and 7-day
  usage windows visible, rather than hiding one allowance when the other is
  absent or stale.
- A failed Claude subscription sign-in can be restarted immediately instead
  of leaving the account stuck behind a stale “command already running” state.
- Safari login, password, and authenticator-code fields use readable native
  autofill styling and expose the correct one-time-code semantics.
- The release workflow classifies normal version tags as stable releases so
  the built-in updater can follow the newest production release consistently.

## [0.4.0] - 2026-08-24

### Added

- Mac-approved, email-free TerminalDB accounts with username/password sign-in,
  mandatory authenticator-app TOTP, and secure access to sessions across every
  enrolled Mac. One-time guest links remain available without an account.
- A unified Devices & Sessions home in the remote web app that lists every Mac,
  window, and terminal tab together, retains offline Macs with last-seen state,
  and keeps account management in a separate focused view.
- A Claude Accounts & Usage dashboard for every configured subscription with
  5-hour, 7-day, and Fable allowances, reset times, refresh progress, burn rate,
  available pace, and warnings when current usage is likely to hit a limit.
- Branded TerminalDB marketing, sign-in, signup, password, and authenticator
  experiences on `terminaldb.app`, `app.terminaldb.app`, and
  `auth.terminaldb.app`.
- Lossless long-paste handling with a clear confirmation before large terminal
  input is sent.

- Account setup and security actions now start in TerminalDB's in-window
  Remote Control panel. Connecting another Mac uses a signed, short-lived Mac
  bootstrap and Cognito sign-in; users no longer copy enrollment codes between
  the web app and desktop app.
- The signed-in web dashboard now keeps every enrolled Mac visible with an
  online, connecting, or offline state and a last-seen time. Account login and
  device inventory continue to work when every Mac is offline.
- Enrolled Macs reconnect their account session automatically when TerminalDB
  starts, so multiple Macs can become remotely available without creating new
  links or manually reopening Remote Control.
- A disposable live Cognito QA exercise covers mandatory TOTP enrollment,
  password-only rejection, invalid and valid authenticator codes, returning
  sign-in, and cleanup without printing credentials or TOTP secrets.

### Changed

- Remote sessions now open from a stable device-and-session list instead of
  flashing through intermediate dashboards or automatically jumping into a
  terminal. Account password changes, logout, and deletion remain easy to find
  without crowding the primary terminal workflow.
- Claude subscription selection in both the Mac and remote app uses stable
  account lists. Background usage refreshes update rows in place and expose
  progress instead of moving subscription cards around.
- Command History now opens inside the active terminal window and presents one
  search field, one scope filter, and three clear next steps: run again, paste
  to edit, or save as a Playbook. AI, bookmarks, export, and deletion remain
  available under a secondary More menu.
- Runbooks are now called Playbooks throughout the interface. Saving a command
  creates a sensibly named Playbook immediately and opens its in-window view,
  instead of interrupting the workflow with a separate naming dialog.
- Cognito's sign-in, account-creation, password, and authenticator-app screens
  now use TerminalDB's Graphite Ledger palette, application mark, focus states,
  and semantic success, warning, and error colors.
- Cognito remains the sole password and MFA authority. Password changes and
  account deletion require a fresh password-plus-TOTP sign-in, passwords go
  directly from the browser to Cognito, and TerminalDB globally revokes account
  browsers and controllers after either security-sensitive action.
- The signed-in web app is now deliberately limited to terminal access and
  essential account-safety actions. New Mac connections and account-management
  entry points live in the desktop Remote Control panel.
- Every account now requires password plus authenticator-app TOTP. Email, SMS,
  passkeys, and backup codes are not offered as authentication or recovery
  alternatives. Signup warns users to keep a second secure authenticator copy
  because losing every copy requires operator-assisted recovery.

### Fixed

- Copying terminal selections no longer includes invisible fixed-width screen
  padding, so copied output matches the visible text instead of containing
  hundreds of trailing spaces per line.
- Terminal paste is no longer truncated, including multi-paragraph goal text;
  Shift-Enter inserts a newline in Claude Code, and Control-C or Claude exit
  returns cleanly to a usable shell instead of leaving the app stuck or
  crashing.
- Claude Code scrollback can be reviewed with normal trackpad and mouse
  scrolling. Resizing no longer duplicates alternate-screen content, and
  periodic terminal updates no longer make the viewport jump or redraw.
- Remote Claude sessions now survive alternate-screen transitions and report
  accurate ready, running, disconnected, and closed states.
- Claude allowance data refreshes automatically for every authenticated
  subscription, preserves real account profiles during QA, shows Fable usage,
  and avoids presenting stale snapshots as current data.
- In-window panels now scroll to their final controls, show neutral dismiss
  icons, remove the unused private-notes surface, and avoid separate utility
  windows for command details, history, Playbooks, and Remote Control.
- Account enrollment and returning password-plus-TOTP sign-in now remain on
  `app.terminaldb.app`. The centered enrollment screen shows the QR code beside
  an always-visible, selectable setup key with a copy action, while incomplete
  legacy accounts are directed back to Mac-approved setup instead of Cognito's
  fixed, scrolling MFA page.
- Account creation now brings the macOS Keychain approval forward when a
  moved or updated local build needs permission to reuse the Mac's existing
  non-exportable identity. The native window explains the approval instead of
  appearing to hang, and cancellation returns actionable guidance rather than
  a raw OSStatus error.
- Deleting an account from the web now causes enrolled Macs to discard the
  revoked account binding on their next live reconnect, return to one-time-link
  mode, and stop retrying a permanently deleted principal.

### Security

- Cognito remains the authentication authority while TerminalDB keeps terminal
  content and Claude credentials end-to-end encrypted between the browser and
  Mac. Account ownership is rechecked at every HTTP, ticket, WebSocket, key,
  and relay boundary.
- Account creation requires a short-lived, single-use grant approved by an
  enrolled Mac. Password changes and account deletion require fresh
  password-plus-TOTP authentication and revoke existing browser and controller
  sessions.

## [0.3.0] - 2026-08-08

### Added

- Mac-approved, email-free TerminalDB account creation from the native Remote
  view or an already-open one-time web terminal. Users choose a username and
  password, complete required TOTP or a user-verified passkey, and the waiting
  Mac connects automatically.
- A signed-in web session hub that discovers and opens every active terminal
  session owned by the account without exchanging secure links.
- Account logout and exact-confirmation account deletion in the web app, plus
  Touch ID or Mac-password protected password changes and account deletion in
  the desktop app.
- A reusable QA plan and automated coverage for Mac approval, Cognito signup,
  tenant isolation, credential revocation, account cleanup, and the existing
  anonymous-link workflow.

### Changed

- Cognito accounts are username-only and no longer require, collect, verify, or
  send email or SMS. Account recovery is administrator-only; enrolled Macs can
  change passwords or delete the account without becoming an MFA bypass.
- Account signup uses a TerminalDB form that sends the password directly to
  Cognito. TerminalDB's backend and Mac never receive the account password.
- Account enrollment upgrades the Mac's existing non-exportable Keychain
  identity, while account-owned Macs retain the same optional one-time guest
  links for temporary access.
- Required MFA supports TOTP and user-verified passkeys in Cognito's
  multi-factor WebAuthn mode, with Plus threat protection enabled.

### Fixed

- Account approval messages now pass through the encrypted relay allowlist in
  both directions, and the approved signup form no longer inherits the
  preceding “Waiting for Mac” disabled state.
- Existing guest-enrolled Macs can be atomically attached to an account without
  a DynamoDB reserved-word failure.
- The universal release build links LocalAuthentication for the new Touch ID
  protected account actions.
- Browsers now discard revoked local account credentials and return to a clear
  sign-in state immediately after native account management changes access.
- Web and native account creation now negotiate explicit Mac-agent support.
  Older builds explain the required update instead of offering an action the
  running agent cannot acknowledge.

### Security

- Signup requires a random 20-minute Mac grant backed by a P-256 proof. Only a
  hash is stored, the Cognito pre-signup trigger consumes it once, and direct
  unapproved signup is rejected.
- Account ownership comes exclusively from verified Cognito access-token
  subjects and is rechecked across HTTP, ticket, WebSocket, key lookup, and
  ciphertext relay boundaries. Live two-tenant QA confirmed isolated session
  discovery and non-enumerating cross-tenant rejection.
- Password changes reject pre-change API tokens, revoke account controllers,
  disconnect their sockets, invalidate Cognito sessions, and preserve the
  existing required MFA factors.
- Account deletion tombstones the tenant first, disconnects remote sockets,
  removes controllers, sessions, enrollments, and Mac ownership records, then
  globally signs out and deletes the Cognito user.

## [0.2.0] - 2026-08-08

### Added

- TerminalDB Remote, with a mobile-first web app for securely viewing and
  controlling native terminal and Claude sessions from phones, tablets, and
  desktop browsers.
- Single-use guest links and QR pairing for temporary remote access without an
  account, including controller management and revocation from the Mac.
- Optional Cognito accounts with self-service signup, email verification,
  recovery, required TOTP, and automatic discovery of active sessions from
  every enrolled Mac.
- A multi-tenant, self-hostable AWS CDK stack with private web origins,
  CloudFront, API Gateway, Lambda, DynamoDB, Cognito, WAF, alarms, budgets, and
  deployment and operations guidance.
- Native remote bridge and agent processes with reconnect, snapshot resync,
  Claude account switching, usage refresh, and encrypted controller messaging.

### Changed

- Remote terminal input now renders optimistically and reconciles ordered
  acknowledgements, making typing feel immediate while preserving exact PTY
  input order.
- Account enrollment is additive: account-owned Macs can still create the same
  session-scoped guest links for convenient one-off access.
- The project is organized as a macOS, web, infrastructure, protocol, design
  system, and test-harness monorepo with dedicated CI coverage.

### Fixed

- Remote reconnects now retain unsent drafts, resolve uncertain deliveries,
  rotate sockets without interrupting active sessions, and avoid replaying
  terminal commands after lost acknowledgements.
- Public site and documentation links now resolve to the stable macOS download,
  and release retries work consistently on hosted runners.

### Security

- Terminal and Claude content is end-to-end encrypted between the browser and
  Mac; AWS relays ciphertext and never receives private controller keys,
  terminal plaintext, account credentials, or pairing secrets.
- Account tenancy is derived exclusively from verified Cognito subjects and is
  rechecked across controller registration, ticket issuance, WebSocket
  connection, key lookup, and both relay directions.
- Controllers use non-exportable P-256 keys, signed requests, short-lived
  single-use tickets, replay protection, Keychain-backed Mac identity, and a
  permission-restricted local socket.
- Pairing secrets remain in URL fragments, are removed after redemption, and
  are stored server-side only as salted hashes with expiry and atomic
  consumption.
- Production deployments require a custom domain, verified SES sender,
  Cognito threat protection, required MFA, tenant-state deletion protection,
  private origins, request limits, and explicit resource-retention policies.

## [0.1.0] - 2026-07-25

### Added

- A native macOS terminal with shell integration and structured command records.
- Searchable local command history with automatic secret redaction and private sessions.
- A collapsible Claude assistant that shares explicit terminal, directory, and command context.
- AI chat powered by either a Claude subscription or an Anthropic API key.
- Multiple Claude subscription accounts with per tab selection and live usage windows.
- Permission aware command execution with paste, run once, and session approvals.
- Failure explanation, command reruns, bookmarks, runbooks, and command details.
- Project tools for file search, Git state, diffs, tests, monitored commands, and workspaces.
- A native TerminalDB application icon and a theme aware terminal interface.
- Universal support for Apple Silicon and Intel Macs running macOS 13 or later.
- An in app updater that verifies release checksums, archive paths, architectures, bundle identity, version, code signature, and signing certificate.
- A standalone marketing site with real product screenshots and independent Cloudflare Pages CI.
- Contributor, security, build, test, architecture, threat model, and roadmap documentation.
