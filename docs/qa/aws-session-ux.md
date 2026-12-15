# AWS sign-ins QA

This plan covers the AWS page of Accounts, which is organized around
sign-ins: an AWS IAM Identity Center (SSO) session that covers several
profiles, or one `aws login` console profile. It also covers the AWS item in
the terminal footer, its sign-ins popover, the reminder notification, the app
menu items, and the sheets that add, edit and delete sign-ins and
profiles. See [shared AWS access](../shared-aws-access.md) for the behavior
being tested.

Use synthetic profiles, sign-ins, and fake AWS responses for recorded UI
scenarios. Use fixture names only, such as the sign-in `company-sso`, the
console profile `my-account`, and account `111111111111`. Never record real
terminal contents, authorization codes, account identifiers, credentials, or
Keychain dialogs. Never point a test at the real `~/.aws` folder. Report
automated and visible results separately.

## Automated plan

The self-tests run without a real AWS account, a real browser sign-in, or the
real AWS configuration. They cover the following behaviors.

Panel (`AWSAccessPanel.swift`, `AWSProfilePresentationTests.swift`):

- Sign-ins lead the list. An SSO sign-in's profiles start collapsed behind a
  profile count. Expanding shows them, and the choice persists per sign-in. A
  console sign-in is one row with no disclosure. Received profiles are listed
  under **Other profiles**.
- Each sign-in shows exactly one button. Signed out, unknown, and a passed
  estimate offer **Sign In**. Signed in offers **Reauthenticate**. A running
  browser sign-in offers **Cancel**. Only one browser sign-in runs at a time.
- **Sign In** sends the sign-in's own start request without a restart.
  **Reauthenticate** restarts the session with no confirmation when the
  session can restart, and is a plain sign-in otherwise (console sign-ins and
  sessions that cannot restart).
- SSO and console sign-ins share one header style: the name, a kind line
  ("SSO" and the portal host, or "Console login" and the account and
  principal), and a one-line state. A signed-in state line shows the time
  left and "until about" a time. It turns orange under 30 minutes. A sign-in with no known end shows **Signed in**
  and still offers **Reauthenticate**. The estimated end explains itself in
  its tooltip and points to **Session Length**.
- A collapsed header reports "1 profile needs attention" or a count for
  denied and failed profiles. A signed-out header does not also count its
  profiles. A healthy collapsed header shows no notice.
- Grouped rows never repeat the sign-in prompt. A signed-out profile shows
  **Access until** its issued access ends, or says it is signed out.
- Profile rows are compact. A healthy profile is one line with its status
  whole at the right, and a profile with a message or a button is two lines.
  The account and role give way before the name, and shortened text stays in
  tooltips. A profile shared from this Mac carries a small marker at the right
  of its first line.
- Two profile names for one account and role are separate rows, each with its
  own **Edit…** and **Delete Profile…** that carry that row's name, and each
  says which name it shares an identity with. The collapsed profile count
  matches the configuration.
- The line under the list shows the service's message only when the service
  flags it as needing attention, or when a tracked sign-in attempt ended
  without signing in (including a reauthentication that did not renew the
  session). Another sign-in being signed out is not a reason, and the wording
  of the message does not decide. Progress and success leave the line empty.
- The **Choose Macs** row comes after the sign-ins and **Other profiles**,
  once, and never between **Sign In to All** and the list.
- **Sign In to All** appears above the list when two or more sign-ins need a
  sign-in, runs them one at a time, says where it is, moves on after a
  failure or a refused start, and stops when the running sign-in is
  canceled. A running sign-in has one visible cancel control, in its header.
- There is one **Sign In to All** run for this Mac. A run started from the
  footer popover or the app menu shows the same progress line on the page,
  the page sends nothing the starter already sent, **Cancel** on the page
  ends a run someone else started, and closing the page ends only a run the
  page started. A sign-in waiting for its turn reads "Waiting to sign in…"
  with no button, and the one just asked for reads "Starting sign-in…". The
  order is the popover's. A sign-in never used on this Mac is left out.
- **Edit…**, **Delete Profile…**, **Edit Sign-In…** and **Remove Sign-In…**
  are disabled during a browser sign-in, with the tooltip "Available when
  the sign-in in progress finishes or is canceled."
- An empty list whose configuration cannot be used says so at the top
  ("TerminalDB cannot use the AWS configuration on This Mac", then the
  reason) in place of the invitation, and not a second time beside **Add…**.
- Button widths come from their titles. With text drawn about 8 percent
  wider, and far wider, no button title is cut in the Accounts pane of a 960
  by 632 window or in the standalone window at 600 and 640 points.
- The note about estimated times is pinned under the list and stays whole
  when the list overflows, down to the smallest window.
- When the configuration cannot be changed, the reason is written beside
  **Add…**, not only in a tooltip. A writable configuration shows no notice.
- Rows have no Share button and no Details button. An unshared healthy
  profile reads **Ready**, and so does a healthy shared one, whose tooltip
  says it renews. A profile reads **Checking…** while its check is
  queued or running, and **Checked after sign-in** under a signed-out sign-in.
  The last check time is a tooltip on the status line. The page description
  says "Access is checked automatically." without scrolling.
- **Check Access**, **Copy Profile Name**, **Sign In Without Ending
  Session**, and a local **Sign In Here…** do not appear in any menu.
- A profile's menu shares with **Share with Approved Macs** and stops with
  **Stop Sharing…** after a confirmation. Signing in from a row, a header, or
  the flat fallback list never starts sharing.
- The automatic item of **Session Length** reads "Automatic: 8 hours (AWS
  default)".
- **Session Length** lists **Automatic**, the presets, a custom length that
  matches no preset as its own checked item, and **Custom…**. The custom
  sheet is prefilled with the current length in its simplest unit, validates
  as you type, and blocks **Save** for a length outside 15 minutes to 90 days.
- **Add…** sits in the footer of the Profiles page and in the empty state.
  It is disabled, with the reason, when the configuration is not writable.
  Sign-in and sharing do not need a writable configuration.
- A sign-in that TerminalDB cannot edit offers only **Add Profiles…**.
- A remote execution Mac shows sign-in state and time left with no **Add…**,
  **Reauthenticate**, **Session Length**, or management items, even when it
  advertises management and the viewer has control. A signed-out remote
  sign-in offers **Sign In Here…**, and a signed-in one offers no button. A
  view-only remote Mac offers no remote actions.
- An execution Mac that publishes no sign-ins (an older TerminalDB) keeps the
  flat profile list with direct **Sign In** and no **Add…**. An unchecked row
  there offers **Check Access** when the viewer may change that Mac, and
  otherwise says to update TerminalDB on that Mac.
- Long sign-in, profile and role names truncate at the smallest window size
  without overlapping, and the full text stays in tooltips.
- A stale or disconnected status disables sign-in, **Add…** and the editor's
  requests.
- Row, header, disclosure and action column geometry at the supported widths,
  in the window and embedded in Accounts.

Footer (`AWSFooterPresentationTests.swift`, `AWSFooterPopover.swift`,
`ClaudeStatusBar.m`):

- The footer is quiet with more than an hour left: the soonest end in whole
  hours, with no names (`AWS · 8h`). In a sign-in's last hour it names the
  sign-in and counts minutes, then minutes and seconds in the last ten
  minutes. The attention color turns on at 30 minutes.
- A second sign-in in its last hour is counted with "+1". An ended sign-in
  reads `AWS · Sign in to` its name, a passed estimate reads its name and
  "may have ended", and two or more that need a sign-in read
  `AWS · Sign in · 2`. Nothing signed in and nothing ended recently reads
  `AWS · Sign in` without attention.
- The status bar draws the richest title that fits. A long name is shortened
  in its middle, then left out, and the text never truncates.
- A sign-in that was never signed in, or that ended more than a day ago, does
  not displace a live countdown.
- One rule (`AWSSignInNeed.needsSignIn`) decides which sign-ins need a
  sign-in: signed in on this Mac before and now signed out, unknown, or past
  the expected end. A never-used sign-in is not counted, and one in progress
  is not counted. One that ended more than a day ago counts but does not
  raise the title by itself. Once the title asks, its number is the full
  count, the same number **Sign In to All** and the Accounts page show.
- The title's priority is: sign-in needed, a sign-in in its last ten minutes,
  a profile problem, a sign-in in its last hour, then the quiet time left. A
  profile problem keeps the time of a sign-in in its last hour when it fits
  (`AWS · Access denied · 42m`).
- With a profile problem the popover shows **Profiles that need attention**
  below its rows: up to four lines of profile name and detail, then "and N
  more". Without a named profile it repeats what the footer says.
- The countdown stays in place while status is briefly marked stale.
- With sign-ins, a click opens a popover above the item with one row per
  sign-in (name, state line, and **Sign In**, **Reauthenticate** or
  **Cancel**), then **Remind Me Before Sign-Ins End** and **Manage AWS
  Profiles…**. While a browser sign-in runs, its row offers **Cancel** and
  the other rows' buttons are disabled. Without sign-ins, a click opens
  Accounts.
- Popover rows update in place while it is open, so a countdown tick never
  disturbs a click or the focus. Rows count seconds in the last ten minutes
  and stand out when they end soon.
- The popover is driven from the keyboard: Tab and the arrow keys move,
  Return and Space press, Escape closes. The focus starts on the first
  sign-in that needs a sign-in. Rows and buttons are labelled for VoiceOver.
- Rows are ordered by need: sign-ins that are signed out, ended or unknown
  first, then one in progress, then those in their last hour soonest first,
  then the other signed-in ones by time left. Equal rows are ordered by name.
- Sign-ins never used on this Mac come last under **Not signed in**, or
  first without the heading when there are no others. Many sign-ins scroll
  inside a bounded popover, and long names are shortened in the middle and
  keep their button.
- **Sign In to All (N)** appears for two or more sign-ins that need a
  sign-in. It starts them one at a time with each sign-in's own start
  payload, in the order shown, shows "Waiting to sign in…" on the rest,
  moves on when the previous one is over, and stops when the running sign-in
  is canceled.
- A tab on another Mac shows the states with no sign-in buttons, no **Sign In
  to All** and no reminder setting.
- Requests carry the sign-in's own start payload, so they cannot start
  sharing. Malformed input never invents a sign-in.

Reminders (`AWSSignInReminders.swift`):

- One reminder is planned 15 minutes before a signed-in sign-in's expected
  end, worded with "about" for an estimate. Its button reads as the popover
  row does at that moment, which is **Reauthenticate**, for SSO and console
  sign-ins. A pending reminder is replaced when its title or button would
  read differently.
- Nothing is rescheduled when nothing changes. A changed expected end moves
  the reminder. A delivered reminder is not repeated for the same session
  end, including when the estimate is refined by a few minutes.
- A sign-in first seen inside the 15 minutes reminds at once with the real
  time left, and not at all with less than 2 minutes left. A passed or
  unknown end gets no reminder.
- Signing out, removing the sign-in, and turning reminders off cancel. A gap
  in status does not.

Sheets (`AWSProfileEditorTests.swift`):

- Pasted portal addresses are normalized, a sign-in name and Region are
  suggested from the address, and names, Regions, account IDs and role names
  are validated with a sentence that says what to fix.
- No sheet opens without permission to change or without a writable
  configuration.
- Adding an SSO sign-in saves it, waits for the browser, and moves on to the
  account and role list. A failed, canceled, timed-out, or refused sign-in
  returns to the form with everything typed. A sign-in that fails at once
  reports the reason within seconds. A cancel that the service refuses offers
  **Try to Cancel Again** and **Stop Waiting**. A sign-in that is already signed
  in skips the browser.
- Adding a console sign-in waits for the browser, and a retry after a failure
  signs in to the same profile.
- The account and role list handles loading, an empty list, sign-in required,
  a failure, and a list that loaded only in part. Already added roles are
  marked.
- Editing a sign-in and an SSO profile, renaming with the list unavailable,
  and choosing between two local names for one account and role.
- An edit that stops sharing says so before **Save**. Delete confirmations
  name what is removed and say that a backup is kept in TerminalDB's private
  AWS backups. They offer **Show Backups in Finder** when the backups folder
  is known.
- In the account and role list, role names and profile names are two fixed
  columns, and a long profile name wraps so the whole value is visible.
- **Edit…** for a profile says when another profile of the sign-in already
  uses the chosen account and role, and still allows **Save**.
- A sign-in that was saved but could not start says so, and **Continue** then
  retries only the sign-in without saving again.
- Edit and delete requests that name a profile act on exactly that name
  without a chooser, and report a name that is no longer configured without
  changing anything. A confirmed removal is always sent, and only an error
  reply is reported.
- A start request built by a sheet can never begin sharing.

Configuration (`AWSProfileConfigurationTests.swift`):

- Each edit leaves comments, unknown settings, line endings, ordering and
  unrelated sections exactly as written. Deleting what was added returns the
  file to its original bytes.
- The previous file is kept privately before each edit, and only the most
  recent backups are kept.
- A new console-login profile reaches the file only after sign-in.
- Renaming a sign-in takes its profiles and its token cache along. Pointing
  it at another portal does not carry the old token over.
- `[default]` and `[profile default]`, indented settings, a missing final
  newline, and a missing configuration file are handled.
- A configuration file that is a symbolic link is read and edited through the
  link, and the link stays a link. A read-only folder, a link into a folder
  that is read-only or not the user's alone, and a link to a missing file are
  reported and never written. An edit that would leave an unreadable file is
  refused whole.
- The profile limit holds for additions.

Service and status (`SharedAWSService.swift`, `SharedAWSDirectory.swift`,
`AWSStatusTests.swift`):

- The sign-in list, including the fields the panel and footer use, survives
  the status cache that every window reads through. This is the regression
  test for the session header that never appeared in 0.6.12.
- Session length defaults to 8 hours for SSO and 12 hours for a console
  sign-in. A session that AWS ends early shortens the length to a measured
  value. An end within 15 minutes teaches nothing, and one end at under half
  the estimate is a one-off unless the next session repeats it. A session that
  outlives its estimate lengthens it in 15 minute steps. A chosen length from 15 minutes to 90 days is accepted and never
  replaced, and **Automatic** resets it.
- Restarting ends only the selected SSO session and keeps issued role
  credentials.
- A sign-in whose token has expired and cannot be renewed shows as signed out
  from its cache file alone, without waiting for a check. Pointing a signed-in
  sign-in at another Region or portal signs it out.
- Access is checked after a sign-in and again when a check is an hour old. A
  fresh result is not repeated, a signed-out sign-in is never checked, and a
  check never shares a profile.
- Account and role listing is paginated and bounded, retries throttling within
  a bound, returns a partial list as incomplete, and maps failures to
  sign-in required, no connection, or failed. An expired access token is
  renewed with the refresh grant first.
- Configuration edits and account listing are refused for a paired Mac before
  the service sees the request.

## Visible plan

Perform these steps by hand in an isolated QA app with a fixture AWS
configuration and a fake AWS CLI, through the normal footer, popover,
buttons, menus, shortcut and sheets. The starting fixture has one SSO sign-in, `company-sso`, with
several profiles in account `111111111111`, and one console sign-in,
`my-account`. Both start signed in.

Quiet footer:

1. With both sign-ins more than an hour from their end, look at the **AWS**
   item in the terminal footer. Confirm it shows only the soonest end in whole
   hours, such as `AWS · 8h`, with no names and no attention color.
2. Set `company-sso` to end in 45 minutes. Confirm the footer names it and
   counts minutes, such as `AWS · company-sso 45m`.
3. Set it to end in under 30 minutes. Confirm the footer text changes to the
   attention color. Let it pass under 10 minutes and confirm it counts
   minutes and seconds, once a second.
4. Put `my-account` in its last hour too. Confirm the footer adds "+1".
5. Narrow the window, and use a fixture sign-in with a long name. Confirm the
   name is shortened in its middle, then left out, and the text is never cut
   off.
6. Set `company-sso` to signed out. Confirm `AWS · Sign in to company-sso`.
   Set `my-account` to signed out as well and confirm `AWS · Sign in · 2`.
7. Set a fixture sign-in to have ended more than a day ago, with the other
   signed in. Confirm the footer text no longer asks for sign-in to it.
8. Use a fixture in which no sign-in was ever signed in. Confirm the footer
   reads `AWS · Sign in` without the attention color.

Footer popover:

9. Click **AWS**. Confirm a popover opens above the item, headed "AWS
   sign-ins on This Mac", with one row per sign-in showing its name, its
   state and time left, and one button.
10. Confirm signed-in rows offer **Reauthenticate** and signed-out rows offer
    **Sign In**. Confirm a sign-in never used on this Mac is listed last,
    under **Not signed in**.
11. With one sign-in signed out, one in its last hour, and two signed in
    with different time left, confirm the order: the signed-out one first,
    then the one in its last hour, then the other two with less time left
    first. Sign out a second one and confirm the two signed-out rows are in
    name order. Start a browser sign-in on one and confirm its row sits below
    the signed-out row and above the signed-in rows.
12. Leave the popover open with a sign-in in its last ten minutes. Confirm its
    row counts seconds and stands out, and that the buttons stay usable.
13. Click **Sign In** on a row. Confirm the browser opens without opening
    Accounts, the row reads "Signing in…" with **Cancel**, and the other rows'
    buttons are disabled. Click **Cancel** and confirm the row returns.
14. Close the popover. Press Control Command A. Confirm the popover opens
    again. Choose **TerminalDB → AWS Sign-Ins…** and confirm the same.
15. With a signed-out sign-in, open the popover with the shortcut and press
    Return. Confirm the sign-in that needs a sign-in starts. Reopen it and
    confirm Tab and the arrow keys move between buttons and Escape closes it.
16. Choose **Manage AWS Profiles…**. Confirm the popover closes and
    **Accounts → AWS** opens.

Sign In to All:

17. With two or more sign-ins signed out, open the popover. Confirm **Sign In
    to All (2)** with the right count. Choose it.
18. Confirm one browser sign-in opens, and the other row reads "Waiting to
    sign in…". Confirm the sign-in that started is the first row that needed
    a sign-in. Complete the first and confirm the second starts by itself.
    Complete it and confirm the button is gone and the footer is quiet again.
19. Repeat, and click **Cancel** on the running sign-in. Confirm the waiting
    sign-in is not started and the button is offered again.
20. Open **Accounts → AWS** with two or more sign-ins signed out. Confirm a
    line above the list such as "2 sign-ins need you to sign in." with **Sign
    In to All**. Choose it and confirm the line says which sign-in is in
    progress and how many there are. Confirm the only **Cancel** is on that
    sign-in's header.
21. With exactly one sign-in signed out, confirm neither the popover nor the
    panel offers **Sign In to All**.
22. Open the **TerminalDB** menu. Confirm **Sign In to All AWS Sign-Ins** is
    enabled when a sign-in on this Mac needs a sign-in, and disabled when all
    are signed in or one is in progress. Choose it and confirm the sign-ins
    run in turn.

Reminder notification:

23. Open the popover. Confirm **Remind Me Before Sign-Ins End** is checked on
    a fresh QA app.
24. Sign in to a fixture sign-in. Confirm macOS asks for permission to show
    notifications. Allow it.
25. Set the sign-in to end in a little over 15 minutes. Confirm a
    notification appears about 15 minutes before the end, such as
    "company-sso ends in about 15 minutes", with a **Reauthenticate** button.
    Repeat for the console sign-in `my-account` and confirm its button also
    reads **Reauthenticate**.
    Confirm it appears while TerminalDB is in front too.
26. Click **Reauthenticate** in the notification. Confirm the browser opens
    for that sign-in only.
27. Trigger another reminder and click the notification itself. Confirm
    TerminalDB comes forward with the popover open on that sign-in.
28. Confirm the same session end does not remind twice. Change **Session
    Length** so the end moves later and confirm a new reminder arrives before
    the new end.
29. Start the QA app with a sign-in that has 9 minutes left. Confirm a
    reminder appears at once and names the real time left.
30. Uncheck **Remind Me Before Sign-Ins End** with a reminder pending.
    Confirm no notification arrives. Check it again and confirm reminders
    resume.
31. On a QA app where notification permission was declined, confirm no
    reminder appears, nothing else changes, and macOS does not ask again.

Sign in, reauthenticate, cancel:

32. In **Accounts → AWS**, confirm each sign-in shows its name, a kind line
    ("SSO" with the portal host, or "Console login" with the account and
    principal), a state line such as "Signed in · 3 h 12 min left · until
    about 4:34 PM", and a single **Reauthenticate** button. Confirm the page
    description says access is checked automatically.
33. Set `company-sso` to signed out. Confirm the state line reads "Signed
    out" with the time it ended, in orange, with **Sign In**, and that the
    footer asks for sign-in. Set every sign-in to signed out and confirm the
    footer reads `AWS · Sign in`.
34. Click **Sign In**. Confirm the browser opens, the header reads **Signing
    in…**, and the button becomes **Cancel**. Confirm the other sign-in's
    button is disabled meanwhile.
35. Click **Cancel**. Confirm the header returns to **Signed out** and
    still-valid access is kept.
36. Click **Sign In** again and complete the browser sign-in. Confirm the
    header reads **Signed in** with a new end time, and that its profiles
    move from **Checking…** to **Ready** without any further click.
37. Click **Reauthenticate** on `company-sso`. Confirm no confirmation sheet
    appears, the header reads **Signing in…**, and the browser opens. Confirm
    no message appears under the list while it runs. Complete it and confirm
    a new full-length end time and still no message under the list. Confirm
    `my-account` stayed signed in throughout.
38. Click **Sign In** on a signed-out sign-in and let the fixture sign-in
    fail. Confirm a message under the list such as "AWS sign-in did not
    finish. Try Sign In again." With every sign-in signed in and healthy,
    confirm there is no message under the list.
39. From the footer popover, choose **Reauthenticate** for a signed-in
    sign-in. Confirm the browser opens without opening Accounts.
40. Confirm that no step above caused a profile to show **Shared from This
    Mac**.

Collapse and expand:

41. Confirm the profiles of `company-sso` are hidden behind a profile count
    such as **6 profiles**. Click it. Confirm the profiles appear, each with a
    name, account and role, and one status line.
42. Close and reopen Accounts, then quit and reopen the app. Confirm the
    sign-in is still expanded. Collapse it and confirm that persists too.
43. Make one fixture profile return access denied. With the sign-in
    collapsed, confirm the header shows "1 profile needs attention" in orange.
    Expand it and confirm the profile reads **Access denied** and does not
    offer **Sign In**.
44. Confirm `my-account` has the same header style as `company-sso`, with
    no profile count. With the profiles of `company-sso` shown, confirm a
    healthy profile is one line (name, account and role, **Ready** at the
    right) and the access denied profile is two lines. Narrow the window and
    confirm the account and role shorten before the name, and that a tooltip
    gives the full text. Add a second profile name for an account and role
    that already has one. Confirm both names have their own row and the
    profile count includes both.

Session length:

45. Open the actions menu of `company-sso` and open **Session Length**.
    Confirm the checked item reads "Automatic: 8 hours (AWS default)".
46. Choose **1 hour**. Confirm the header's end time and the footer countdown
    update, and no message appears under the list.
47. Choose **Custom…**. Confirm the sheet is prefilled with the current
    length. Enter 10 minutes and confirm **Save** is disabled with "Enter at
    least 15 minutes." Enter 91 days and confirm "Enter at most 90 days."
    Enter 10 hours and choose **Save**. Confirm the end time updates and the
    menu lists the 10 hour length as its own checked item.
48. Choose **Automatic**. Confirm the length returns to the default.
49. Open **Session Length** for `my-account`. Confirm **Automatic** names the
    12 hour default.
50. Use a fixture sign-in that is signed in with no recorded sign-in time.
    Confirm it reads **Signed in** with "End time appears after your next
    sign-in" and shows no countdown in the footer.

Add an SSO sign-in and pick profiles:

51. Click **Add…**. Confirm the sheet offers **AWS IAM Identity Center
    (SSO)** and **AWS console sign-in**. Keep SSO and choose **Continue**.
52. Paste a fixture start URL. Confirm a sign-in name is suggested. Enter a
    name that already exists and confirm the sheet says so and blocks
    **Continue**. Enter a new name and an SSO Region, then choose
    **Continue**.
53. Confirm the sheet reads **Complete the Sign-In** while it waits.
    Complete the browser sign-in. Confirm the sheet then lists the fixture
    accounts and roles loaded from AWS. With a fixture that returns only part
    of the list, confirm the sheet says the list is incomplete and offers
    **Load Again**.
54. Use a fixture where signing in cannot start after the sign-in is saved.
    Confirm the sheet says the sign-in is saved but signing in could not
    start. Choose **Continue** and confirm the sign-in starts and no second
    sign-in with that name appears.
55. Select two roles. Change one suggested profile name. Confirm the button
    reads **Add 2 Profiles**. Confirm the role names and the profile names
    form two columns, with every name field at the same left edge. Type a
    long profile name and confirm it wraps onto more lines and stays fully
    visible, while typing and after clicking elsewhere. Choose **Add 2
    Profiles**.
56. Confirm the new sign-in appears in the list with a count of 2 profiles,
    and that the profiles are checked and become **Ready** on their own.
57. Open the new sign-in's actions menu and choose **Add Profiles…**. Confirm
    the two roles already added are marked with their profile names. Add one
    more.
58. Repeat **Add…** for another SSO sign-in and choose **Not Now** at the
    list. Confirm the sign-in is kept with no profiles.

Add a console sign-in:

59. Click **Add…**, select **AWS console sign-in**, and choose **Continue**.
    Enter a profile name and Region, then choose **Sign In**.
60. Cancel the browser sign-in. Confirm no profile was added to the list or
    the fixture configuration.
61. Repeat and complete the browser sign-in. Confirm the profile appears as
    its own sign-in row, signed in, with an estimated end time.

Edit:

62. Choose **Edit Sign-In…** for an SSO sign-in. Rename it and choose
    **Save**. Confirm the header shows the new name and its profiles are still
    attached.
63. Share one of its profiles first (step 72), then choose **Edit Sign-In…**
    and change the SSO Region. Confirm the sheet warns that saving stops
    sharing that profile. Cancel and confirm nothing changed. Repeat and
    save. Confirm the sign-in then reads signed out and the profile is no
    longer shared.
64. Choose **Edit…** for an SSO profile. Change its Region and choose
    **Save**. Change its role for a shared profile and confirm the warning
    before saving.
65. Choose **Edit…** for an SSO profile and pick the account and role that
    another profile of the same sign-in uses. Confirm the sheet names that
    profile and says you can still save. Save, and confirm both names are
    listed as separate rows.
66. On one of those two rows choose **Edit…**. Confirm the sheet opens for
    that row's name without asking which name to change.
67. Choose **Edit…** for the console sign-in's profile. Confirm only the
    profile name and Region can be changed.

Delete:

68. Choose **Delete Profile…** for one profile. Confirm the sheet names the
    profile and says a backup of the previous file is kept in TerminalDB's
    private AWS backups. Choose **Show Backups in Finder** and confirm Finder
    shows the QA app's backups folder. Then confirm the deletion. The profile
    leaves the list and other profiles are unchanged.
69. On a row whose account and role a second profile name also uses, choose
    **Delete Profile…**. Confirm the sheet names that row's profile and does
    not ask which one to delete. Confirm, and check that only that name is
    gone.
70. Start a browser sign-in and leave it open. Open a profile's actions menu
    and a sign-in's actions menu. Confirm **Edit…**, **Delete Profile…**,
    **Edit Sign-In…** and **Remove Sign-In…** are disabled, with the tooltip
    "Available when the sign-in in progress finishes or is canceled." Cancel
    the sign-in and confirm the items are enabled again.
71. Choose **Remove Sign-In…** for an SSO sign-in with profiles. Confirm the
    sheet lists the profiles that will be removed, mentions the backup, and
    offers **Show Backups in Finder**. Cancel once and confirm
    nothing changed, then confirm and check that the sign-in and its profiles
    are gone. Inspect the fixture configuration: comments and unrelated
    sections are intact, and a backup of the previous file exists in the QA
    app's private data.

Sharing from the menu:

72. Open a signed-in profile's actions menu and choose **Share with Approved
    Macs**. Confirm the row reads **Ready** with a small **Shared from This
    Mac** marker at the right of its first line.
73. Open the same menu and choose **Stop Sharing…**. Confirm the confirmation
    says it removes the profile names TerminalDB added and restores their
    original settings when safe, in plain words. Then confirm the row returns
    to **Ready**.
74. Confirm no profile row has a share button, and that no menu contains
    **Check Access**, **Copy Profile Name**, or **Sign In Without Ending
    Session**.
75. Share a profile on a QA app that has no Macs chosen for sharing. Confirm
    a row reading "Choose which Macs receive the profiles you share." with
    **Choose Macs** appears once, below the sign-ins and **Other profiles**.
    With two sign-ins signed out, confirm nothing stands between the **Sign
    In to All** line and the first sign-in. Choose **Choose Macs** and
    confirm the Sharing page opens.
76. Choose **Sharing…**. Confirm the Sharing page opens, then use the
    **Profiles** back button to return.

Remote Mac restrictions:

77. Open a tab on a paired QA Mac and open **Accounts → AWS** from that tab.
    Confirm its sign-ins show their state and time left, with no **Add…**,
    **Reauthenticate**, **Session Length**, edit, or delete.
78. Set a sign-in on the remote Mac to signed out. Confirm its header offers
    **Sign In Here…**, and that choosing it runs the browser sign-in on the
    Mac you are using.
79. Click **AWS** in that tab's footer. Confirm the popover shows the remote
    Mac's sign-in states with no sign-in buttons, no **Sign In to All** and
    no reminder setting, and says sign-ins are renewed on that Mac.
80. Without control of the remote session, confirm profile menus offer no
    changes. Take control and confirm only the remote sharing and mapping
    actions appear.

81. If a QA Mac with an older TerminalDB is available, open a tab on it and
    open **Accounts → AWS**. Confirm a flat profile list with no sign-in
    headers. Confirm an unchecked row offers **Check Access** when you have
    control, and says to update TerminalDB on that Mac when you do not.

Configuration that is not writable:

82. Quit the QA app, make the fixture AWS configuration folder read-only, and
    reopen. Confirm **Add…** is disabled and the reason is written in orange
    beside it, saying the AWS configuration folder is read-only. Confirm the
    edit and delete menu items are disabled with the same reason in their
    tooltips.
83. Confirm **Sign In**, **Reauthenticate**, **Session Length**, and sharing
    from the menu still work.
84. Restore the folder. Move the fixture configuration file into another
    folder of your own and leave a symbolic link in its place. Confirm
    **Add…** is enabled. Add a profile, then confirm the link is still a link
    and the file it leads to holds the new profile.
85. Point the link at a file that does not exist. Confirm **Add…** is
    disabled and the reason says the link leads to a missing file. Restore the
    fixture and confirm **Add…** is enabled again.

Cleanup:

86. Confirm the current app, paired-device trust, real AWS configuration,
    and approved sharing remain intact. Remove temporary QA apps and helpers.

Added after the recorded pass (steps 87 to 95 have no recorded outcome yet):

87. With one sign-in that ended two days ago and one signed out now, confirm
    the same count everywhere: the footer reads `AWS · Sign in · 2`, the
    popover offers **Sign In to All (2)**, **Accounts → AWS** reads "2
    sign-ins need you to sign in.", and the app menu command signs in to
    both.
88. With only the sign-in that ended two days ago needing a sign-in, and
    another signed in, confirm the footer shows the other's time left and
    does not ask. Confirm the popover still lists the old one first with
    **Sign In**.
89. Add a sign-in that was never signed in on this Mac. Confirm it is not
    counted in the footer, the popover count or the Accounts line, and that
    a **Sign In to All** run does not start it.
90. Give one profile denied access while its sign-in has more than an hour
    left. Confirm the footer reads `AWS · Access denied`. Put the sign-in in
    its last hour and confirm `AWS · Access denied · 42m` with the right
    time. Let it pass under ten minutes and confirm the footer shows the
    sign-in's countdown instead. Sign another sign-in out and confirm the
    footer asks for that sign-in.
91. With the denied profile, open the popover. Confirm a block below the
    rows headed **Profiles that need attention** that names the profile and
    what is wrong. With more than four such profiles, confirm four lines and
    "and N more".
92. Open **Accounts → AWS** with two sign-ins signed out. Start **Sign In to
    All** from the footer popover, and again from the app menu. Confirm the
    page shows the progress line each time, the waiting sign-in's header
    reads "Waiting to sign in…" with no button, and the header of the one
    whose turn has come reads "Starting sign-in…" until it reads "Signing
    in…". Click **Cancel** on the page and confirm the run stops.
93. Let a sign-in's estimated end pass while its fixture session is still
    valid, so it reads "Session may have ended". Sign in. Confirm the header
    then shows a full session length from now, and that **Session Length**
    still shows the length it had before.
94. Use a fixture AWS configuration that TerminalDB cannot use and that lists
    no profiles. Confirm the page is headed "TerminalDB cannot use the AWS
    configuration on This Mac", gives the reason, and ends "Profiles appear
    here, and Add becomes available, once that is resolved." Confirm the
    reason is not repeated beside **Add…**.
95. Cancel a browser sign-in from the page and from an **Add…** sheet.
    Confirm every message spells "canceled" with one l. Confirm no button
    title on the page is cut off at the smallest window size.

## Outcomes

Visible pass of 2026-12-15, on one Mac, with an isolated QA app (private home,
private state folder, fixture AWS configuration, fake AWS CLI, private shell
startup folder). Every control was driven through Accessibility presses aimed
at the QA app, and every result was read from a capture of the QA app's own
windows. No keystrokes, pointer movement or global clicks were used. The first
part ran on build 6d699e7. The rest ran on build 46d4b76 in QA background
mode, where the app never came forward.

Background mode itself: the frontmost app did not change at launch or when
the Accounts pane, a sheet, the popover, a menu or an alert opened.
Accessibility still reached the app menu, and the popover stayed open while
the app was inactive. One limit: the once a second countdown advanced in jumps
of up to 17 seconds, most likely because macOS throttles timers of an app
whose windows are all hidden, so the tick rate could not be judged.

| Steps | Scenario | Build | Outcome |
| --- | --- | --- | --- |
| 1, 2, 4 | Footer in whole hours, then name and minutes, then "+1" | 6d699e7 | PASS |
| 3 | Attention color under 30 minutes, minutes and seconds under 10 | 46d4b76 | PASS for color and format. Tick once a second NOT RUN: throttled in background mode |
| 5 | Long name shortened in its middle at the minimum width, never cut | 6d699e7 | PASS |
| 6 | "Sign in to company-sso", then "Sign in · 2" | 6d699e7 | PASS |
| 7 | A sign-in that ended two days ago is not asked for in the footer | 46d4b76 | PASS with defect 4 |
| 8 | Never signed in: "AWS · Sign in" without the attention color | 6d699e7 | PASS |
| 9, 10 | Popover heading, rows, buttons, "Not signed in" group last | both | PASS |
| 11 | Row order: signed out, signing in, last hour, then by time left | 6d699e7 | PASS |
| 12 | Last ten minutes: row counts seconds and stands out, buttons usable | 46d4b76 | PASS for format, color and buttons. Tick rate NOT RUN, as step 3 |
| 13 | Sign In from a row, Cancel, other rows disabled, Accounts stays shut | 6d699e7 | PASS |
| 14 | "AWS Sign-Ins…" in the app menu opens the popover. The item carries Control Command A | 46d4b76 | PASS by menu press. Pressing the keys NOT RUN: no synthetic keystrokes |
| 15 | Return, Tab, arrows and Escape in the popover | | NOT RUN: no synthetic keystrokes |
| 16 | Manage AWS Profiles… closes the popover and opens Accounts, AWS | both | PASS |
| 17 to 19 | Sign In to All (2) from the popover, waiting row, cancel | 6d699e7 | PASS |
| 20 | Sign In to All from the panel: count line, progress line, one Cancel | 6d699e7 | PASS |
| 21 | One sign-in signed out: no Sign In to All | 6d699e7 | PASS |
| 22 | Sign In to All AWS Sign-Ins in the app menu, enabled and disabled states | both | PASS with defect 1 |
| 23 | Reminder checkbox checked on a fresh QA app | 6d699e7 | PASS |
| 24, 26, 27, 31 | Permission prompt, notification buttons, declined permission | | NOT RUN: no system permission may be granted or asked for, and the notification area belongs to the person at the Mac |
| 25, 28, 29, 30 | Reminders through the fixture log: scheduled 15 minutes before the end, rescheduled when the length changes, sent at once when the app starts with about 10 minutes left, all cancelled when the checkbox is off, back when it is on | both | PASS in the log, with defect 5. Whether a real macOS notification appeared could not be observed |
| 32 | Sign-in rows: name, kind line, state line, one button | both | PASS |
| 33 | Signed out in orange with Sign In, footer asks | both | PASS with a note: after the fixture token was removed the line read "Signed out" with no end time. After an estimated end passed it read "Session may have ended · expected about 9:24 AM", which is clear |
| 34 to 36 | Sign In, single Cancel, complete, profiles become Ready | 6d699e7 | PASS |
| 37 | Reauthenticate without a confirmation, no message under the list | 46d4b76 | PASS. On 6d699e7 a status line flashed for under a second. It did not on 46d4b76 |
| 38 | Failed sign-in shows "AWS sign-in did not finish. Try Sign In again." Healthy plus signed out shows nothing | 46d4b76 | PASS |
| 39 | Reauthenticate from the popover without opening Accounts | both | PASS |
| 40 | No step shared a profile by itself | both | PASS |
| 41 | Profile count, expand, one line per healthy profile | both | PASS |
| 42 | Expanded state kept across closing and reopening Accounts | 46d4b76 | PASS. Across quitting NOT RUN: a QA app keeps its preferences per process, so they are gone at the next start by design |
| 43 | "1 profile needs attention" when collapsed, "Access denied · AWS refused this account or role" when expanded, no Sign In for it | 46d4b76 | PASS. The check took over a minute to notice |
| 44 | Same header style for the console sign-in, two lines for a profile with a problem, twin names in separate rows and counted | both | PASS |
| 45 to 48 | Session Length menu, 1 hour, Custom with both limits, Automatic | 6d699e7 | PASS with defect 7. "Session length saved." was not shown, which matches the quieter status line and not the wording of step 46 |
| 49 | Automatic for the console sign-in names 12 hours | | NOT RUN: not looked at |
| 50 | Signed in with no recorded time: "Signed in", no countdown in footer or popover | 46d4b76 | PASS with a note: the sentence "End time appears after your next sign-in" was not visible in the row |
| 51 to 53 | Add an SSO sign-in end to end. Continue was accepted at the first press | 6d699e7 | PASS. Incomplete list and Load Again NOT RUN: no fixture for a partial list |
| 54 | Saved, but signing in could not start, then Continue with no second sign-in | 6d699e7 | PASS |
| 55, 56 | Two roles, two aligned columns, a long name wraps and stays whole with and without focus, Add 2 Profiles, Ready without a click | 6d699e7 | PASS |
| 57 | Add Profiles… marks roles already added with "Added as" and the name | both | PASS |
| 58 | Not Now keeps the sign-in with no profiles | 6d699e7 | PASS |
| 59 to 61 | Console sign-in: cancel adds nothing, completing adds the row | 6d699e7 | PASS with defect 8 |
| 62 | Rename keeps the profiles | 6d699e7 | PASS |
| 63 | Region edit: sign-in reads signed out, and after signing in the countdown is shown | 6d699e7 | PASS. The sharing warning in this sheet NOT RUN on 46d4b76: a combo box does not accept text through Accessibility without focus |
| 64 | Role change of a shared profile warns before saving | 6d699e7 | PASS. Region change of a profile NOT RUN, same reason |
| 65, 66 | Second name for an account and role: the sheet names the other profile, both rows stay, Edit opens for the row's own name | 6d699e7 | PASS |
| 67 | Console profile: only name and Region | 6d699e7 | PASS |
| 68 | Delete Profile… names the profile, says where the backup goes, offers Show Backups in Finder | both | PASS. Pressing Show Backups in Finder NOT RUN: it would bring Finder forward on a Mac in use. The backups folder gained one file per change |
| 69 | Delete on a twin row removes only that name | 6d699e7 | PASS |
| 70 | Delete while another change runs | 46d4b76 | NOT RUN as written. Deleting during a browser sign-in is refused with "Complete or cancel the AWS sign-in in your browser before changing profiles." |
| 71 | Remove Sign-In… lists the profiles, mentions the backup, correct wording for 0, 1 and 2 profiles, cancel changes nothing, confirm removes all, comments intact | 6d699e7 | PASS |
| 72, 73 | Share from the menu, marker on the first line, Stop Sharing… | both | PASS with defect 2 |
| 74 | No share button on rows, no retired menu items | both | PASS |
| 75 | "Choose which Macs receive the profiles you share." once, below the sign-ins, and Choose Macs opens Sharing | 6d699e7 | PASS |
| 76 | Sharing… and the Profiles back button | 6d699e7 | PASS |
| 77 to 81 | Remote Mac | | NOT RUN: one Mac |
| 82 | Read-only folder: Add… disabled, the reason in orange beside it, edit and delete items disabled | 46d4b76 | PASS. Tooltips of the disabled menu items could not be read through Accessibility |
| 83 | Sign In, Reauthenticate, Session Length and sharing still work | 46d4b76 | PASS |
| 84 | Configuration behind a symbolic link: Add… enabled, link kept, new profile in the target | 46d4b76 | PASS |
| 85 | Link to a missing file: Add… disabled with the reason, then recovery | 46d4b76 | PASS |
| 86 | Cleanup | | PASS: no QA process left, the installed app and its helpers untouched, the three AWS preference keys of the installed app unchanged |
| | Claude page: Refresh Usage, Add Claude Account… and Sharing… on one line at 960 by 632 and at the minimum size | 46d4b76 | PASS. A list of three accounts NOT RUN: the fixture has no Claude accounts |
| | Caption "Times marked “about” are measured from your last sign-in." pinned and whole at both sizes | 46d4b76 | PASS |

Fixed since the earlier pass: Continue after adding an SSO sign-in, the
countdown after a Region edit, twin profile names, the footer count of further
sign-ins, the read-only reason, the single Cancel, the singular and plural
wording, the alignment and wrapping in Add Profiles, the backup wording.

Defects and open points:

1. Sign In to All started from the popover or the app menu shows no progress
   line in Accounts. With Accounts open, choose TerminalDB, Sign In to All AWS
   Sign-Ins with two sign-ins signed out. The first reads "Signing in…", the
   second reads "Signed out" with a disabled Sign In and nothing says it is
   waiting. Started from the panel's own button, the line "Signing in to
   company-sso (1 of 2). Cancel on that sign-in stops the rest." appears.
   Seen on both builds.
2. Sharing a profile a second time fails its check. Share with Approved Macs,
   Stop Sharing…, wait for Ready, Share with Approved Macs again: the row
   reads "Couldn’t check access · TerminalDB will try again", the footer reads
   "AWS · Needs attention", and it stays so across a restart. Five of five
   tries on both builds, on three profiles. The first share of a profile always
   reached Ready. A fixture cause is not ruled out, since the fake CLI returns
   the same credentials every time.
3. A sign-in after "Session may have ended" does not restart the clock. With
   an estimated end just passed and the fixture session still valid, Sign In
   from the popover completed, and the row then read "Signed in · 15 min
   left". The length had been changed to "8 hours 15 min (measured)" against
   the old start time. A second Reauthenticate gave the full 8 h 15 min.
   Build 46d4b76.
4. The count of sign-ins that need you differs by place. With one sign-in
   that ended two days ago and one signed out now, Accounts said "2 sign-ins
   need you to sign in." with Sign In to All, while the footer counted one, the
   popover offered no Sign In to All, and the menu command signed in to one.
5. The reminder's button does not always match the app. For the console
   sign-in the popover and Accounts say Reauthenticate, the reminder says "Sign
   In". An SSO sign-in that had no profiles when it was scheduled kept "Sign
   In" after profiles were added.
6. On 6d699e7 the popover kept an empty band at its bottom after its rows
   became fewer. Not seen on 46d4b76.
7. The Automatic item reads "Automatic (8 hours (AWS default))" with nested
   parentheses when it is checked, and "Automatic (AWS default 8 hours)" when a
   custom length is set.
8. Spelling differs: the status line says "AWS sign-in cancelled.", the setup
   sheet says "Sign-in canceled."
9. A QA app leaves one preferences file per run, named for its process, in
   the real preferences folder of the person's account, not in its private
   home.
10. After the "Action unavailable" banner is dismissed, an empty band stays
    above the terminal prompt until the window is resized.

### Recheck on 7427f1c

Short visible recheck of 2026-12-15 on build 7427f1c, in QA background mode
only, with the same isolated fixtures. The fake AWS CLI now issues new keys
at every call. The QA app was never frontmost. The frontmost app changed once
during the run, to an app that was not the QA app.

| Steps | Scenario | Outcome |
| --- | --- | --- |
| 87 | One sign-in ended two days ago and one needing a sign-in now: footer `AWS · Sign in · 2`, popover **Sign In to All (2)**, Accounts "2 sign-ins need you to sign in.", and the menu command signed in to both | PASS, in both forms: the second one signed out, and the second one at "Session may have ended" |
| 88 | Only the old one needs a sign-in: the footer does not ask, the popover lists it first with **Sign In** | PASS |
| 89 | Sign-ins never used on this Mac are not counted in the footer, the popover or Accounts | PASS. A Sign In to All run with a never used sign-in present NOT RUN |
| 90 | `AWS · Access denied` with more than an hour left, `AWS · Access denied · 38m` in the last hour, the sign-in's countdown under ten minutes | PASS. The last part, another sign-in signed out, showed `AWS · Sign in · 2` as expected. The denied state was only picked up after a restart of the QA app, not within two minutes while it ran |
| 91 | Popover block **Profiles that need attention** naming the profile and what to do | PASS. More than four such profiles NOT RUN |
| 92 | Progress on the Accounts page when Sign In to All starts from the popover, from the app menu and from the page: "Signing in to company-sso (1 of 2). Cancel on that sign-in stops the rest.", "Waiting to sign in…" with no button, "Starting sign-in…" and then "Signing in…" | PASS from all three. Cancel during the run NOT RUN in this recheck. "Updating AWS status on This Mac… Showing last-known details." showed for about a second at the end of each run |
| 93 | Sign In from "Session may have ended": "Signed in · 8 h left", Session Length still "Automatic: 8 hours (AWS default)" | PASS |
| 94 | Unusable configuration with no profiles: heading "TerminalDB cannot use the AWS configuration on This Mac", the reason, the closing sentence, and no second copy beside **Add…** | PASS. An older "AWS sign-in canceled." line was still shown at the bottom of that page |
| 95 | "canceled" with one l on the page and in the Add sheet. No button title cut at the smallest window size | PASS |

Against the earlier open points:

1. Fixed. See step 92.
2. Not a defect of the app. With the corrected fake CLI, share, Stop
   Sharing…, Ready, share again reached "Shared from This Mac, Ready" three
   times in a row.
3. Fixed. See step 93.
4. Fixed. See step 87.
5. Fixed for the console sign-in: the reminder log now reads Reauthenticate
   for `company-sso` and for `my-account`. The case of a sign-in scheduled
   before it had profiles was not rechecked.
7. Fixed. The item reads "Automatic: 8 hours (AWS default)" and "Automatic:
   12 hours (AWS default)".
8. Fixed. See step 95.
9. Fixed. After the QA app quit, the real preferences folder held no
   `com.terminaldb.qa.<pid>.plist`.

Also confirmed: **Edit…**, **Delete Profile…**, **Edit Sign-In…** and
**Remove Sign-In…** are disabled while a browser sign-in runs. **Add
Profiles…** stays enabled then.
