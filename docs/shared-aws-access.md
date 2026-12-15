# Shared AWS access

TerminalDB organizes AWS access around **sign-ins**. A sign-in is the thing
you authenticate to in a browser. There are two kinds:

- An **AWS IAM Identity Center (SSO) sign-in**: one SSO session that covers
  every profile using it. Signing in once renews all of them.
- An **AWS console sign-in**: one profile that signs in with `aws login`.

Each sign-in shows its state, the time left, and one button. Profiles are the
names you pass to `--profile`. They sit under the sign-in that renews them.

## The footer

The **AWS** item in the window's footer tells you about the sign-ins on the
current tab's execution Mac. It stays quiet while nothing needs you:

- With more than an hour left on every sign-in it shows only the soonest
  end, in whole hours and with no names, for example `AWS · 8h`.
- In a sign-in's last hour it names that sign-in and counts minutes, for
  example `AWS · company-sso 42m`. If another sign-in is also in its last
  hour, a count follows: `AWS · company-sso 42m · +1`.
- In the last ten minutes it counts minutes and seconds, for example
  `AWS · company-sso 9:41`.
- With 30 minutes or less left it changes to the footer's attention color.
- When a sign-in has ended it reads `AWS · Sign in to company-sso`. When an
  estimated end time has passed it reads `AWS · company-sso may have ended`.
  When two or more sign-ins need you it reads `AWS · Sign in · 2`.
- When a profile has a problem that signing in cannot fix, it names the
  problem, for example `AWS · Access denied`. If a sign-in is in its last
  hour, its time follows when there is room: `AWS · Access denied · 42m`.
- When no sign-in is signed in and none ended recently it reads
  `AWS · Sign in`, without the attention color.
- When the footer is short of room, a long name is shortened in its middle,
  and then the name is left out (`AWS · 42m`, `AWS · Sign in`).

When more than one of these applies, the footer shows the most pressing one,
in this order:

1. A sign-in that needs a sign-in.
2. A sign-in in its last ten minutes.
3. A profile problem.
4. A sign-in in its last hour.
5. The quiet time left.

While a browser sign-in is running, the footer reads `AWS · Signing in…`.

One rule decides which sign-ins need a sign-in, and the footer, the popover,
**Sign In to All**, the app menu and **Accounts → AWS** all use it, so their
counts agree. A sign-in needs a sign-in when it was signed in on this Mac
before and is not signed in now: it is signed out, its state is unknown, or
its expected end has passed. Two cases are treated differently:

- A sign-in that was never signed in on this Mac is not counted. It is only
  an offer, listed in the popover under **Not signed in**.
- A sign-in that ended more than a day ago still counts, and **Sign In to
  All** includes it. It does not make the footer ask for a sign-in by itself,
  because you are probably not using it now. Once the footer asks because of
  another sign-in, its number is the full count.

Click **AWS** to open the sign-ins popover above it. You can also choose
**TerminalDB → AWS Sign-Ins…** or press Control Command A. The popover has:

- One row per sign-in, with its name, its state (for example "8 h left ·
  until about 4:34 PM" or "Signed out · ended 2:10 PM"), and one button:
  **Sign In**, **Reauthenticate**, or **Cancel** while its browser sign-in is
  running. Rows update while the popover is open, and count seconds in the
  last ten minutes.
- **Sign In to All (2)**, with the count, when two or more sign-ins need a
  sign-in. See [Sign In to All](#sign-in-to-all).
- **Remind Me Before Sign-Ins End**. See [Reminders](#reminders).
- **Manage AWS Profiles…**, which opens **Accounts → AWS**.

The rows are ordered by what needs you, not by the order in your
configuration:

1. Sign-ins that need a sign-in: signed out, ended, or with an unknown state.
2. A sign-in whose browser sign-in is in progress.
3. Sign-ins in their last hour, the one that ends soonest first.
4. The other signed-in sign-ins, the one with the least time left first. A
   sign-in with no known end time comes after those with one.
5. Sign-ins that were never signed in on this Mac, under **Not signed in**.
   When no other sign-in exists, they are listed at the top without that
   heading.

Rows that are equal in this order are sorted by name.

When the popover opens, the keyboard focus is on the first sign-in that needs
a sign-in, which is the first row, so pressing Return starts it. When none
needs a sign-in, the focus is on the first sign-in that is about to end. Tab
and the arrow keys move between the buttons, Return and Space press the
focused one, and Escape closes the popover.

For a tab that runs on another Mac the popover shows the states only. It has
no sign-in buttons, no **Sign In to All** and no reminder setting, and it says
that sign-ins are renewed on that Mac. When the Mac has no sign-ins yet,
clicking **AWS** opens **Accounts → AWS** directly.

When the footer shows a profile problem, the popover has a block below its
rows headed **Profiles that need attention**. It lists up to four profiles by
name with what is wrong, for example "analytics · AWS access denied", and
then "and 2 more" when there are more. Open **Accounts → AWS** to see them
all.

### Sign In to All

When several sign-ins need you, one action signs in to each of them in turn.
Only one browser sign-in runs at a time, and the next starts when the
previous one is over, whether it succeeded or failed. The sign-ins run in
the order the popover lists them. **Cancel** on the running sign-in stops the
rest. A sign-in that was never signed in on this Mac is not part of a run.

You can start it in three places:

- In the popover, choose **Sign In to All (2)**.
- In **Accounts → AWS**, a line above the list reads, for example, "3
  sign-ins need you to sign in." with a **Sign In to All** button.
- In the app menu, choose **TerminalDB → Sign In to All AWS Sign-Ins**. It is
  available when at least one sign-in on this Mac needs a sign-in and none is
  running.

There is one run for this Mac, wherever you start it, and every place shows
the same progress:

- A sign-in that is waiting for its turn reads "Waiting to sign in…", in
  the popover and on its header in **Accounts → AWS**. It shows no button
  while it waits.
- The sign-in whose turn has come reads "Starting sign-in…" on its header
  until its browser sign-in shows as running.
- The line above the list in **Accounts → AWS** says which sign-in is in
  progress, for example "Signing in to company-sso (2 of 3). Cancel on that
  sign-in stops the rest." It appears also when you started the run from the
  popover or the app menu.

The popover and the panel offer the button when two or more sign-ins need a
sign-in. With one, use its own **Sign In** button.

### Reminders

TerminalDB shows a macOS notification about 15 minutes before a sign-in on
this Mac is expected to end, for example "company-sso ends in about 15
minutes".

- The notification has one button, **Reauthenticate**, which renews exactly
  that sign-in. It reads the same as the sign-in's button in the popover,
  for SSO and console sign-ins alike. Clicking the notification itself brings
  TerminalDB forward and opens the popover on that sign-in.
- Reminders are on by default. macOS asks for permission to show
  notifications the first time there is a reminder to schedule. If you
  decline, TerminalDB shows no reminders and does not ask again.
- Turn reminders off or on with **Remind Me Before Sign-Ins End** in the
  popover. Turning them off withdraws reminders that were already scheduled.
- Each session end reminds once. If the expected end moves, for example
  because you change **Session Length**, the reminder moves with it.
- A sign-in first seen with less than 15 minutes left reminds at once, with
  the real time left. With less than 2 minutes left there is no reminder.
- Sign-ins on another Mac are not reminded here.

Reconnecting and out-of-date status are shown explicitly. They never silently
fall back to the viewing Mac's profiles. Drawing the footer and opening
Accounts use cached, nonsecret status. They do not call AWS or read the
Keychain.

**Claude** in the footer opens the same Accounts pane for the tab's Claude
account. **TerminalDB → Accounts** is also available.

The pane names its execution Mac. Each workstation keeps its own AWS profile
mappings. Viewing profiles never selects `AWS_PROFILE` or changes a command's
profile. New tabs continue to open on This Mac.

## Setup

1. On the Mac where you sign in to AWS, open **Accounts → AWS**. TerminalDB
   detects supported SSO and console-login profiles in `~/.aws/config`. If
   there are none, choose **Add…** (see
   [Adding, editing and deleting](#adding-editing-and-deleting)).
2. Choose **Sign In** on a sign-in when AWS requires authentication. One
   completed browser sign-in renews the session for all its local profiles.
   Signing in never starts sharing a profile.
3. To use a profile on another Mac, pair the Macs. Open **Sharing…** in
   **Accounts → AWS** on each Mac and enable AWS sharing with the other paired
   Mac. AWS sharing is separate from Claude sharing and is off by default.
4. On the Mac with the profile, open the profile's actions menu and choose
   **Share with Approved Macs**. Only profiles you share this way are
   published.
5. On the receiving Mac, the shared profile appears in **Accounts → AWS**.
   Choose **Use on This Mac** once. An unused profile name imports
   immediately. If the name is occupied, review the proposed alias or
   explicitly confirm replacing the matching local profile. Unrelated profiles
   are preserved.
6. Use the configured name in normal AWS commands or an SDK's profile
   selection. **Ready** means the access is usable without signing in again
   here. **From** followed by a Mac's name identifies the Mac providing shared
   access.

## Sign-ins

Every sign-in has a header in the same style, with three lines and one
visible button:

- Its name, for example `company-sso`.
- What kind of sign-in it is. An SSO sign-in reads "SSO" followed by its
  portal host. A console sign-in reads "Console login" followed by its account
  and principal.
- Its state, with the time on the same line.

| State line | Button |
| --- | --- |
| **Signed in · 3 h 12 min left · until about 4:34 PM** | **Reauthenticate** |
| **Signed in** (no end time is known yet) | **Reauthenticate** |
| **Signed out · ended 2:10 PM** | **Sign In** |
| **Session may have ended · expected about 4:34 PM** | **Sign In** |
| **Sign-in status unknown** | **Sign In** |
| **Signing in… · finish in your browser** | **Cancel** |

Hold the pointer over the state line for the full explanation, including why
an end time is approximate.

The state turns orange when the sign-in needs you, and when less than 30
minutes remain. Only one browser sign-in runs at a time. When two or more
sign-ins need you, **Sign In to All** appears above the list (see
[Sign In to All](#sign-in-to-all)).

**Sign In** opens your browser. The official AWS CLI owns the browser
authentication.

**Reauthenticate** starts a new full-length session without waiting for the
current one to end. For an SSO sign-in defined as a named `sso-session`, it
ends only that SSO session, not other sessions on the Mac, and then opens the
browser for a full sign-in. There is no confirmation sheet. Access already
issued keeps working until it expires. For a console sign-in, and for an SSO
sign-in defined by a start URL without a session name, **Reauthenticate**
signs in again in the browser without ending anything first.

**Cancel** stops a browser sign-in in progress. A canceled sign-in does not
discard still-valid access.

An SSO sign-in's profiles are collapsed under its header. Click the profile
count (for example **6 profiles**) to show or hide them. TerminalDB remembers
the choice for each sign-in. While the profiles are hidden, the header still
reports problems in orange, for example "1 profile needs attention". A console
sign-in has the same header and no profile count. A second profile name for
the same console login is listed under it.

Profiles that do not belong to a sign-in on this Mac, such as profiles
received from another Mac, are listed under **Other profiles**.

### When a sign-in ends

AWS does not report when a session ends. TerminalDB times each sign-in from
your last sign-in and an expected session length, so end times are estimates
and are shown with "about". A note under the list says so: "Times marked
“about” are measured from your last sign-in."

- The default length is AWS's standard 8 hours for an SSO sign-in and 12
  hours for a console sign-in.
- Open the sign-in's actions menu and choose **Session Length** to set it.
  The first item names the automatic length, for example "Automatic: 8 hours
  (AWS default)".
  Choose **Automatic**, a preset from 1 hour to 90 days, or **Custom…** to
  enter any length from 15 minutes to 90 days as a number of minutes, hours
  or days. Match the length your AWS administrator set.
- With **Automatic**, TerminalDB corrects the estimate from what it observes.
  If AWS ends a session earlier than expected, TerminalDB shortens the length
  to what it observed, in 15 minute steps. An end within 15 minutes of
  signing in is a revocation or a failure, not a session length, and teaches
  nothing. An end at under half the current estimate is treated as a one-off
  unless the next session ends that early too.
  If a session demonstrably outlives the estimate (AWS still renews its
  access after the estimated end), TerminalDB lengthens it in 15 minute
  steps. The menu marks a corrected length as measured.
- A length you set yourself is never changed.
- A sign-in that TerminalDB first sees already signed in has no known start
  time. It shows **Signed in** with no end time until your next sign-in.
- When a session has ended and you sign in again in a terminal
  (`aws sso login` or `aws login`), TerminalDB notices and times the new
  session from when the AWS CLI wrote its cache. For a console sign-in that
  can be later than the sign-in itself.

Signing in again without ending the session does not move its end time,
because AWS keeps the original end. Use **Reauthenticate** when you want a
new full-length SSO session. Once the estimated end has passed, a sign-in
you complete in TerminalDB is timed from then, and it does not count as the
earlier session having outlived its estimate.

## Profiles

Expand a sign-in to see its profiles. Rows are compact. A healthy profile is
one line: the profile name, its account and role, and its status at the right.
A profile with something to tell you or something to do takes a second line
for the message, with its button beside it. Hold the pointer over any part of
a row to read it in full when it is shortened.

Where access comes from is named only when it is not simply this Mac's own
profile. A profile this Mac shares carries a small **Shared from This Mac**
marker at the right of its first line. A received profile reads **From**
followed by the providing Mac's name, next to its account and role.

Every profile name in your configuration has its own row, including two names
that use the same account and role. Their status and sharing are the same,
because they are the same access, and each name's tooltip names the other.
**Edit…** and **Delete Profile…** act on exactly the name of the row you
chose, without asking which name you mean.

Under the list, the panel shows a message only when there is something the
sign-in headers do not already say: a failure, something you must do, or a
sign-in attempt that ended without signing in. For example, "AWS sign-in did
not finish. Try Sign In again." Progress and success are not repeated there,
because the sign-in's own header shows them. A reauthentication that left the
earlier session in place also counts as an attempt that did not sign in.

Common status lines:

- **Ready**: the access works. For a profile this Mac shares, or one received
  from another Mac, the tooltip says how it is kept renewed.
- **Checking…**: a check is queued or running.
- **Checked after sign-in**: the sign-in is signed out and this profile has
  not been checked. TerminalDB checks it once you sign in.
- **Access until 6:10 PM**: the sign-in needs you, and this is how long the
  access already issued lasts.
- **Signed out · sign in above to renew**: the sign-in needs you and no
  issued access remains.
- **Access denied · AWS refused this account or role**.
- **Couldn't check access · TerminalDB will try again**.
- **Can't reach AWS · waiting for internet**.
- **Waiting for shared access**: a received profile has no usable access
  yet.

Hold the pointer over a status line to see more guidance and when access was
last checked.

A row shows a button only when there is work to do: **Use on This Mac**,
**Sync Now**, **Review…**, or **Use Shared Access…**. Sign-in belongs to the
sign-in's header, so grouped rows have no sign-in button. Rows have no share
button.

A profile's actions menu contains, when they apply:

- **Share with Approved Macs**: share this profile's access.
- **Stop Sharing…**: stop sharing it, after a confirmation. The
  confirmation says that this stops sharing the access from This Mac and
  removes the profile names TerminalDB added for it, that their original
  settings are restored when safe, and that other AWS profiles stay
  unchanged. Temporary credentials already copied to other Macs remain valid
  until AWS expires or revokes them.
- **Sign In on This Mac…**: for a received profile whose shared access is
  not usable.
- **Use Another Profile Name…**: add another local name for received access.
- **Remove from This Mac…**: remove a received profile.
- **Edit…** and **Delete Profile…**: see
  [Adding, editing and deleting](#adding-editing-and-deleting).

### Access checks

TerminalDB checks access by itself. There is no button to press. The line at
the top of the page says "Access is checked automatically.", and the tooltips
on a sign-in's state line and on a profile's status line say the same.

- After each sign-in completes, including one made in a terminal, it checks
  every configured profile of that sign-in once.
- While the sign-in stays signed in, it checks each profile again about once
  an hour. A check that could not reach AWS is retried after 5 minutes.
- A signed-out sign-in is never checked, because only a browser sign-in can
  change the answer.
- Checks use the existing sign-in. They never start a browser sign-in, share a
  profile, or change the configuration. A sign-in you start always takes
  priority over a running check.

## Sharing

Sharing is a choice per profile and per Mac.

- Share or stop sharing a profile from its actions menu (**Share with
  Approved Macs**, **Stop Sharing…**).
- Choose which paired Macs take part on the **Sharing** page. Open it with
  **Sharing…** at the bottom of **Accounts → AWS**, and use the **Profiles**
  back button at its top to return. Approval is required on both Macs.
- When you share a profile before choosing any Mac, a row below the sign-ins
  and **Other profiles** reads "Choose which Macs receive the profiles you
  share." with a **Choose Macs** button, which opens the **Sharing** page.

Signing in, reauthenticating, and access checks never start sharing a
profile. Profiles that are already shared renew their access after a browser
sign-in to their session.

Each workstation keeps its own profile mappings. A new name does not require a
second confirmation form. A same-name migration preserves the original profile
in a private backup before installing the managed mapping; a separate alias
keeps the existing profile and its original AWS login command available.

Received profiles synchronize automatically with reachable, approved sources.
Any approved Mac can provide renewed access. A received profile needs no
sign-in on the receiving Mac. **Sign In on This Mac…** appears in its actions
menu only when its shared access is not usable.

Removing a managed mapping restores its original configuration when it has not
been edited independently. Stopping sharing prevents additional publication
from this Mac. These actions do not run the global `aws sso logout` command or
sign unrelated profiles out.

## Adding, editing and deleting

TerminalDB can manage sign-ins and profiles in `~/.aws/config` for you.
Profiles you already have in your AWS CLI configuration appear without any
setup.

### Add an SSO sign-in

1. Choose **Add…** at the bottom of **Accounts → AWS**, select **AWS IAM
   Identity Center (SSO)**, and choose **Continue**.
2. Enter the **Start URL** of your AWS access portal (for example
   `https://your-company.awsapps.com/start`), the **SSO Region** where your
   organization set up IAM Identity Center, and a **Sign-in name** such as
   `company-sso`. TerminalDB suggests a name from the URL.
3. Choose **Continue**. TerminalDB saves the sign-in and opens your browser.
   The sheet reads **Complete the Sign-In** while it waits. Complete the
   sign-in in your browser. If AWS refuses the sign-in at once, the sheet says
   why within a few seconds and returns to the form with what you typed.
   **Cancel** stops the sign-in. If the sign-in could not be canceled, the
   sheet offers **Try to Cancel Again** and **Stop Waiting**. If the sign-in
   was saved but signing in could not start, the sheet says that the sign-in
   is saved and why signing in did not start. **Continue** then only starts
   the sign-in. It does not save the sign-in a second time.
4. TerminalDB loads the accounts and roles you can use from AWS and lists
   them. Select the ones you want. Each selected role becomes a profile, with
   a suggested name you can change. Under each account, the roles are in one
   column and the profile names in a second, so every name starts at the same
   left edge. A long profile name wraps onto more lines, so the whole name
   stays visible. A long role name is shortened in its middle, with the full
   name in its tooltip. For a long list, use the filter, **Select All** and
   **Select None**. Optionally set a default Region for the added profiles.
5. Choose **Add Profiles**. Choose **Not Now** to keep the sign-in and add
   profiles later.

To add more profiles to an existing SSO sign-in, choose **Add Profiles…** in
its actions menu. Roles you already added are marked with their profile name.
If AWS did not return every account or role, the sheet says the list is
incomplete, still offers what did load, and offers **Load Again**.

### Add a console sign-in

1. Choose **Add…**, select **AWS console sign-in**, and choose **Continue**.
2. Enter a **Profile name** (for example `my-account`) and a **Region**.
3. Choose **Sign In** and complete the sign-in in your browser. TerminalDB
   never sees your password.

The profile is added to your configuration only after the browser sign-in
succeeds. If you cancel, nothing is added.

### Edit and delete

- **Edit Sign-In…** (sign-in actions menu) changes an SSO sign-in's name,
  start URL and SSO Region. Renaming keeps its profiles attached and keeps
  it signed in. Changing the start URL or the SSO Region signs the sign-in
  out, because the old session does not belong to the new portal. Sign in
  again afterward.
- **Remove Sign-In…** removes an SSO sign-in together with the profiles that
  use it. The confirmation lists those profiles and says that a backup of the
  previous file is kept.
- **Edit…** (profile actions menu) changes a profile's name and Region. For
  an SSO profile it also changes the account and role, chosen from a list when
  you are signed in or typed. A console sign-in profile takes its account from
  the sign-in, so only its name and Region can be edited. A profile that uses
  access received from another Mac is edited on the Mac that shares it. When
  you choose an account and role that another profile of the same sign-in
  already uses, the sheet tells you which profile that is. You can still
  save, and both profiles then give the same access.
- **Delete Profile…** removes one profile after a confirmation. Other
  profiles and the sign-in are not changed.

**Edit…** and **Delete Profile…** on a row act on that row's profile name,
also when a second name uses the same account and role. If that name is no
longer in the configuration, TerminalDB says so and changes nothing.

The confirmations for **Remove Sign-In…** and **Delete Profile…** say that
TerminalDB keeps a backup of the previous file in its private AWS backups. On
This Mac they also offer **Show Backups in Finder**, which opens that folder.
A removal you confirm while TerminalDB is busy with another AWS change is
carried out when that change is done. You are told only if it fails.

Some edits stop sharing, and the sheet warns you before you save:

- Changing a sign-in's start URL or SSO Region stops sharing its shared
  profiles, because a different portal means different accounts.
- Changing a shared profile's account or role stops sharing that profile.
- Deleting a shared profile, or removing its sign-in, stops sharing it.

Credentials already copied to other Macs or tools stay valid until AWS
expires them.

### What these changes do to your configuration

- They change `~/.aws/config` on this Mac only.
- Each change is written atomically, so the file is never left half written.
- A `~/.aws/config` that is a symbolic link, as dotfile managers make, is
  supported. TerminalDB replaces the file the link leads to, in that file's
  own folder, so the link stays a link.
- A private backup of the previous file is kept before each change.
  TerminalDB keeps the backups of the most recent 20 edits. **Show Backups
  in Finder** in a removal confirmation opens the folder. Its location is
  used only by this Mac's own windows and is never sent to another Mac.
- Comments, unknown settings and unrelated sections are preserved exactly.
- Changes are not made while a browser sign-in is in progress. See
  [When these controls are unavailable](#when-these-controls-are-unavailable).

### When these controls are unavailable

- **For another Mac.** When Accounts shows a remote execution Mac, there is no
  **Add…**, **Reauthenticate**, **Session Length**, edit or delete. Manage
  sign-ins and profiles on that Mac itself. See
  [Remote tabs](#remote-tabs).
- **When the configuration is not safely writable.** **Add…** and the edit
  and delete items are disabled. The reason is written in orange beside
  **Add…**, for example "The AWS configuration folder is read-only, so
  TerminalDB cannot save changes to it.", and in the items' tooltips. This
  happens in these cases: the folder of `~/.aws/config` is read-only or not a regular folder,
  the file is a link into a folder that is read-only or that other users can
  change, or the file is a link to a file that does not exist. Signing in,
  session length and sharing keep working.
- **During a browser sign-in.** **Edit…**, **Delete Profile…**, **Edit
  Sign-In…** and **Remove Sign-In…** are disabled while any browser sign-in
  is running. Their tooltip reads "Available when the sign-in in progress
  finishes or is canceled."
- **When the configuration cannot be used and no profiles are listed.** The
  empty page says so at its top, in place of the invitation to add a
  sign-in. It is headed "TerminalDB cannot use the AWS configuration on This
  Mac", gives the reason, and ends "Profiles appear here, and Add becomes
  available, once that is resolved."
- **When a sign-in is defined in a way TerminalDB does not change.** Its menu
  offers **Add Profiles…** only. Edit it in the configuration file.

## Ready and automatic renewal

Working profiles show **Ready**. TerminalDB renews shared access in the
background through the official AWS CLI and sends updates to approved Macs.
Routine use requires no manual renewal. The source Mac must remain awake,
logged in, and able to reach AWS; receiving Macs need LAN or VPN connectivity
to a source when fresh credentials are needed.

An expired cached SSO access token does not by itself require another browser
sign-in: the AWS CLI can refresh it silently. TerminalDB asks for **Sign In**
when the CLI confirms authentication is needed. Connection, permission, and
other access-check failures have their own status and do not ask for sign-in.
When an SSO session has ended, TerminalDB first confirms that AWS is
reachable, then shows the sign-in as **Signed out** with **Sign In** instead
of reporting a failed check. Existing credentials remain usable until their
actual expiry, subject to AWS revocation.

A credential's expiry is not the session's end. While the sign-in is signed
in, profile rows show **Ready**. When it needs you, each row shows **Access
until** the time its already issued access expires. The end time on the
sign-in's header is TerminalDB's estimate, described in
[When a sign-in ends](#when-a-sign-in-ends).

A receiving Mac shows **Ready** and the Mac providing its shared access. Its
original local SSO cache does not determine whether that shared access works,
including when a managed mapping replaces an original native SSO profile.

If the execution Mac originally shared a native profile, received credentials
alone do not change the provider its AWS commands use. When that native login
needs recovery and usable access arrives from an approved Mac, choose **Use
Shared Access…** and confirm the settings change. TerminalDB keeps a private
backup, uses the received provider for that profile, and stops renewing its old
local source. The app does not perform this migration silently or label the
native provider Ready merely because a received copy exists.

Renewing SSO authentication does not enable sharing for every account or role.
Only profiles explicitly selected for sharing are published. Already-enabled
profiles in the same SSO session renew their access after browser sign-in.

## Remote tabs

When the current tab runs on another Mac, **Accounts → AWS** shows that Mac's
sign-ins and profiles, and names the Mac.

- You can see each sign-in's state and time left.
- When a sign-in on that Mac needs you, its header shows **Sign In Here…**.
  The official browser flow then runs on the Mac you are using. Temporary
  access reaches the other Mac only through approved AWS sharing. Sharing
  stays a separate choice on both Macs, and the sign-in does not grant another
  device permission.
- Changing profiles on the remote Mac (**Use on** that Mac, **Share with
  Approved Macs**, **Stop Sharing…**, **Use Another Profile Name…**,
  **Remove from** that Mac) requires being the current terminal controller.
  Choose **Take Control** first.
- Adding, editing and deleting sign-ins and profiles, **Reauthenticate**,
  **Session Length**, credential export, and choosing sharing Macs are never
  available for a remote Mac.

An execution Mac running an older TerminalDB does not report sign-ins and
does not check access by itself. Its profiles are then shown as a flat list,
with **Sign In** on the rows that need it. A row that has not been checked
reads **Not checked** and offers **Check Access** when you are allowed to
change that Mac. Otherwise it reads "Not checked · update TerminalDB on"
followed by that Mac's name. Update TerminalDB there to get sign-ins and
automatic checks.

## Offline use and expiry

Each receiving Mac keeps device-only Keychain copies of temporary credentials.
It can use them while the source is offline, until AWS expires them. A signed-in
Mac refreshes selected profiles and sends updated access to approved peers.
An offline sign-in synchronizes automatically when LAN or VPN returns.

If no reachable Mac can renew access, sign in on This Mac or reconnect a
signed-in Mac. TerminalDB never extends expiry or returns expired access.
Disabling sync or unpairing stops future transfers; it cannot immediately
invalidate copies already held by other Macs or processes. Revoke access in
AWS when immediate termination is required.

## Security and compatibility

TerminalDB uses AWS's documented `credential_process` interface. CLI/SDK
consumers receive temporary credentials and AWS's expiration. Existing
environment credentials and tool-specific provider precedence still apply.
There is no shell wrapper, global credential environment, static-key sync,
or copying of the entire `.aws` directory.

AWS SSO access and refresh tokens, client registrations and console-login
device keys are never sent to another Mac, and they are never synced, logged
or shown. TerminalDB's background service sends an SSO token to AWS itself in
two cases only, both described below: to list your accounts and roles, and to
renew an expired access token. Only selected SSO/console-login profiles are
exported. Profile
names alone are not identity: provider, account and role/principal bind the
shared record. Imported metadata cannot install arbitrary commands, endpoints,
plugins or executable paths; executable paths are chosen locally.

Secrets are bounded in memory during private mutual-TLS transfers. Persistent
catalogs contain metadata and source revisions; temporary credentials are
device-only Keychain items, excluded from iCloud Keychain. Sensitive actions
use private local IPC and installed-code identity checks. Remote terminal
requests cannot export AWS credentials.

Install a current AWS CLI v2 from AWS or Homebrew on a Mac where you sign in.
Receiving CLI/SDK consumers must support `credential_process`; AWS command-line
use also requires the AWS CLI as usual. On a receiving Mac, **Sign In on This
Mac…** in a managed profile's actions menu runs a local browser sign-in when
its shared access is not usable. TerminalDB provides this action because AWS
resolves SSO before process credentials. Original sign-in settings are kept
locally for it. Newer `aws login` device-bound material never syncs.

Profile detection supports named and legacy SSO plus AWS browser-login profiles.
Static keys, assume-role chains, arbitrary external credential processes, and web
identity profiles are not exported. Standard, user-owned `~/.aws/config` files
are supported. A `~/.aws/config` that is a symbolic link, as dotfile managers
make, is read as the file it leads to, the way AWS CLI reads it. That file must
be your own regular file, not writable by anyone else and without a second hard
link. It is opened by its resolved path and checked after opening. Edits
replace that file atomically in its own folder, so the link stays a link, and
only when that folder is yours alone and writable. A `~/.aws` folder that is
itself a link, and other unsafe configurations, require manual review.

Adding, editing and deleting sign-ins and profiles happens only on the Mac
that owns `~/.aws/config`; a paired Mac cannot request it. Each edit takes the
configuration lock, keeps a private copy of the previous file, changes only the
named sections and replaces the file atomically. Comments, unknown settings and
other sections are left exactly as written. A new console-login profile is
added only after its browser sign-in succeeded.

To list the accounts and roles of an IAM Identity Center sign-in, TerminalDB's
background service calls the IAM Identity Center portal API directly
(ListAccounts and ListAccountRoles) over HTTPS. It authenticates with the SSO
access token that the AWS CLI cached when you signed in. That token is read
inside the background service, placed in the request to AWS, and used for
nothing else. It never leaves the background service for any other
destination: it is not logged, returned to a window, sent to another Mac, or
passed in process arguments. The host is derived from the sign-in's validated
Region, redirects are refused, and the pages, entries, response sizes and
total time are bounded. When AWS throttles or fails the roles of one account,
the accounts and roles that did load are still offered, and that account is
marked as incomplete. Retries are few, wait longer each time, and follow the
wait AWS asks for, within a bound.

When that cached access token has expired, TerminalDB renews it the way the
AWS CLI does. It sends one CreateToken request with the refresh grant to
AWS's IAM Identity Center OIDC endpoint for the sign-in's validated Region,
using the refresh token and client registration that the AWS CLI cached. The
refresh token and client secret go only into that one request to AWS.
TerminalDB writes the renewed token back to the AWS CLI's own cache file,
privately and atomically, with everything else in the file kept. If the AWS
CLI changed the file in the meantime, TerminalDB writes nothing and keeps the
CLI's token. The sheet asks for a browser sign-in only when AWS refuses the
refresh, or when the cache holds no usable refresh token or client
registration.

A sign-in whose cached token has expired and cannot be renewed (no refresh
token, or an expired client registration) is shown as signed out as soon as
that is true, from the cache file alone and without asking AWS.

After a sign-in completes, and about hourly while it stays signed in,
TerminalDB checks each of its configured profiles (after 5 minutes when a
check could not reach AWS or could not finish). These checks never share a profile or change the configuration,
and a signed-out sign-in is never checked. They always leave room for a
sign-in you start, which takes the place of a running automatic check if it
has to.

`[default]` and `[profile default]` name the same profile. As AWS CLI does,
TerminalDB uses the one written later in the file, edits or deletes exactly
that section, and leaves the other alone. Settings indented alike are read and
edited in place with their indentation.

References: [portal ListAccounts](https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_ListAccounts.html),
[portal ListAccountRoles](https://docs.aws.amazon.com/singlesignon/latest/PortalAPIReference/API_ListAccountRoles.html),
[console sign-in for the AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html),
[sign-in session management](https://docs.aws.amazon.com/signin/latest/userguide/oauth-sign-in-session-management.html),
[sign-in duration for an IAM user](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_users_signin-duration.html),
[external process credentials](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sourcing-external.html),
[credential export](https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html),
[IAM Identity Center token scope](https://docs.aws.amazon.com/singlesignon/latest/OIDCAPIReference/Welcome.html),
[OIDC CreateToken](https://docs.aws.amazon.com/singlesignon/latest/OIDCAPIReference/API_CreateToken.html),
[AWS CLI token refresh](https://github.com/aws/aws-cli/blob/v2/awscli/botocore/tokens.py),
[AWS CLI configuration parsing](https://github.com/aws/aws-cli/blob/v2/awscli/botocore/configloader.py),
[AWS CLI configuration writing](https://github.com/aws/aws-cli/blob/v2/awscli/customizations/configure/writer.py),
and [AWS session semantics](https://docs.aws.amazon.com/singlesignon/latest/userguide/authconcept.html).
