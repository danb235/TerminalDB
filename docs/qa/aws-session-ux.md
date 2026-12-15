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
  own **Edit…** and **Delete Profile…**, and each says which name it shares an
  identity with. The collapsed profile count matches the configuration.
- **Sign In to All** appears above the list when two or more sign-ins need a
  sign-in, runs them one at a time, says where it is, moves on after a
  failure or a refused start, and stops when the running sign-in is
  cancelled. A running sign-in has one visible cancel control, in its header.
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
- A problem that signing in cannot fix stays in the footer text.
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
- Sign-ins never used on this Mac come last under **Not signed in**. Many
  sign-ins scroll inside a bounded popover, and long names are shortened in
  the middle and keep their button.
- **Sign In to All (N)** appears for two or more sign-ins that need a
  sign-in. It starts them one at a time with each sign-in's own start
  payload, shows "Waiting to sign in…" on the rest, moves on when the
  previous one is over, and stops when the running sign-in is cancelled.
- A tab on another Mac shows the states with no sign-in buttons, no **Sign In
  to All** and no reminder setting.
- Requests carry the sign-in's own start payload, so they cannot start
  sharing. Malformed input never invents a sign-in.

Reminders (`AWSSignInReminders.swift`):

- One reminder is planned 15 minutes before a signed-in sign-in's expected
  end, worded with "about" for an estimate, with **Reauthenticate** or
  **Sign In** as its button.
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
  account and role list. A failed, cancelled, timed-out, or refused sign-in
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
  name what is removed.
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
11. Leave the popover open with a sign-in in its last ten minutes. Confirm its
    row counts seconds and stands out, and that the buttons stay usable.
12. Click **Sign In** on a row. Confirm the browser opens without opening
    Accounts, the row reads "Signing in…" with **Cancel**, and the other rows'
    buttons are disabled. Click **Cancel** and confirm the row returns.
13. Close the popover. Press Control Command A. Confirm the popover opens
    again. Choose **TerminalDB → AWS Sign-Ins…** and confirm the same.
14. With a signed-out sign-in, open the popover with the shortcut and press
    Return. Confirm the sign-in that needs a sign-in starts. Reopen it and
    confirm Tab and the arrow keys move between buttons and Escape closes it.
15. Choose **Manage AWS Profiles…**. Confirm the popover closes and
    **Accounts → AWS** opens.

Sign In to All:

16. With two or more sign-ins signed out, open the popover. Confirm **Sign In
    to All (2)** with the right count. Choose it.
17. Confirm one browser sign-in opens, and the other row reads "Waiting to
    sign in…". Complete the first and confirm the second starts by itself.
    Complete it and confirm the button is gone and the footer is quiet again.
18. Repeat, and click **Cancel** on the running sign-in. Confirm the waiting
    sign-in is not started and the button is offered again.
19. Open **Accounts → AWS** with two or more sign-ins signed out. Confirm a
    line above the list such as "2 sign-ins need you to sign in." with **Sign
    In to All**. Choose it and confirm the line says which sign-in is in
    progress and how many there are. Confirm the only **Cancel** is on that
    sign-in's header.
20. With exactly one sign-in signed out, confirm neither the popover nor the
    panel offers **Sign In to All**.
21. Open the **TerminalDB** menu. Confirm **Sign In to All AWS Sign-Ins** is
    enabled when a sign-in on this Mac needs a sign-in, and disabled when all
    are signed in or one is in progress. Choose it and confirm the sign-ins
    run in turn.

Reminder notification:

22. Open the popover. Confirm **Remind Me Before Sign-Ins End** is checked on
    a fresh QA app.
23. Sign in to a fixture sign-in. Confirm macOS asks for permission to show
    notifications. Allow it.
24. Set the sign-in to end in a little over 15 minutes. Confirm a
    notification appears about 15 minutes before the end, such as
    "company-sso ends in about 15 minutes", with a **Reauthenticate** button.
    Confirm it appears while TerminalDB is in front too.
25. Click **Reauthenticate** in the notification. Confirm the browser opens
    for that sign-in only.
26. Trigger another reminder and click the notification itself. Confirm
    TerminalDB comes forward with the popover open on that sign-in.
27. Confirm the same session end does not remind twice. Change **Session
    Length** so the end moves later and confirm a new reminder arrives before
    the new end.
28. Start the QA app with a sign-in that has 9 minutes left. Confirm a
    reminder appears at once and names the real time left.
29. Uncheck **Remind Me Before Sign-Ins End** with a reminder pending.
    Confirm no notification arrives. Check it again and confirm reminders
    resume.
30. On a QA app where notification permission was declined, confirm no
    reminder appears, nothing else changes, and macOS does not ask again.

Sign in, reauthenticate, cancel:

31. In **Accounts → AWS**, confirm each sign-in shows its name, a kind line
    ("SSO" with the portal host, or "Console login" with the account and
    principal), a state line such as "Signed in · 3 h 12 min left · until
    about 4:34 PM", and a single **Reauthenticate** button. Confirm the page
    description says access is checked automatically.
32. Set `company-sso` to signed out. Confirm the state line reads "Signed
    out" with the time it ended, in orange, with **Sign In**, and that the
    footer asks for sign-in. Set every sign-in to signed out and confirm the
    footer reads `AWS · Sign in`.
33. Click **Sign In**. Confirm the browser opens, the header reads **Signing
    in…**, and the button becomes **Cancel**. Confirm the other sign-in's
    button is disabled meanwhile.
34. Click **Cancel**. Confirm the header returns to **Signed out** and
    still-valid access is kept.
35. Click **Sign In** again and complete the browser sign-in. Confirm the
    header reads **Signed in** with a new end time, and that its profiles
    move from **Checking…** to **Ready** without any further click.
36. Click **Reauthenticate** on `company-sso`. Confirm no confirmation sheet
    appears, the status line says the current session is ending, and the
    browser opens. Complete it and confirm a new full-length end time.
    Confirm `my-account` stayed signed in throughout.
37. From the footer popover, choose **Reauthenticate** for a signed-in
    sign-in. Confirm the browser opens without opening Accounts.
38. Confirm that no step above caused a profile to show **Shared from This
    Mac**.

Collapse and expand:

39. Confirm the profiles of `company-sso` are hidden behind a profile count
    such as **6 profiles**. Click it. Confirm the profiles appear, each with a
    name, account and role, and one status line.
40. Close and reopen Accounts, then quit and reopen the app. Confirm the
    sign-in is still expanded. Collapse it and confirm that persists too.
41. Make one fixture profile return access denied. With the sign-in
    collapsed, confirm the header shows "1 profile needs attention" in orange.
    Expand it and confirm the profile reads **Access denied** and does not
    offer **Sign In**.
42. Confirm `my-account` has the same header style as `company-sso`, with
    no profile count. With the profiles of `company-sso` shown, confirm a
    healthy profile is one line (name, account and role, **Ready** at the
    right) and the access denied profile is two lines. Narrow the window and
    confirm the account and role shorten before the name, and that a tooltip
    gives the full text. Add a second profile name for an account and role
    that already has one. Confirm both names have their own row and the
    profile count includes both.

Session length:

43. Open the actions menu of `company-sso` and open **Session Length**.
    Confirm **Automatic** is checked and names the 8 hour AWS default.
44. Choose **1 hour**. Confirm the header's end time and the footer countdown
    update, and the status line reads "Session length saved."
45. Choose **Custom…**. Confirm the sheet is prefilled with the current
    length. Enter 10 minutes and confirm **Save** is disabled with "Enter at
    least 15 minutes." Enter 91 days and confirm "Enter at most 90 days."
    Enter 10 hours and choose **Save**. Confirm the end time updates and the
    menu lists the 10 hour length as its own checked item.
46. Choose **Automatic**. Confirm the length returns to the default.
47. Open **Session Length** for `my-account`. Confirm **Automatic** names the
    12 hour default.
48. Use a fixture sign-in that is signed in with no recorded sign-in time.
    Confirm it reads **Signed in** with "End time appears after your next
    sign-in" and shows no countdown in the footer.

Add an SSO sign-in and pick profiles:

49. Click **Add…**. Confirm the sheet offers **AWS IAM Identity Center
    (SSO)** and **AWS console sign-in**. Keep SSO and choose **Continue**.
50. Paste a fixture start URL. Confirm a sign-in name is suggested. Enter a
    name that already exists and confirm the sheet says so and blocks
    **Continue**. Enter a new name and an SSO Region, then choose
    **Continue**.
51. Confirm the sheet reads **Complete the Sign-In** while it waits.
    Complete the browser sign-in. Confirm the sheet then lists the fixture
    accounts and roles loaded from AWS. With a fixture that returns only part
    of the list, confirm the sheet says the list is incomplete and offers
    **Load Again**.
52. Select two roles. Change one suggested profile name. Confirm the button
    reads **Add 2 Profiles**. Choose it.
53. Confirm the new sign-in appears in the list with a count of 2 profiles,
    and that the profiles are checked and become **Ready** on their own.
54. Open the new sign-in's actions menu and choose **Add Profiles…**. Confirm
    the two roles already added are marked with their profile names. Add one
    more.
55. Repeat **Add…** for another SSO sign-in and choose **Not Now** at the
    list. Confirm the sign-in is kept with no profiles.

Add a console sign-in:

56. Click **Add…**, select **AWS console sign-in**, and choose **Continue**.
    Enter a profile name and Region, then choose **Sign In**.
57. Cancel the browser sign-in. Confirm no profile was added to the list or
    the fixture configuration.
58. Repeat and complete the browser sign-in. Confirm the profile appears as
    its own sign-in row, signed in, with an estimated end time.

Edit:

59. Choose **Edit Sign-In…** for an SSO sign-in. Rename it and choose
    **Save**. Confirm the header shows the new name and its profiles are still
    attached.
60. Share one of its profiles first (step 65), then choose **Edit Sign-In…**
    and change the SSO Region. Confirm the sheet warns that saving stops
    sharing that profile. Cancel and confirm nothing changed. Repeat and
    save. Confirm the sign-in then reads signed out and the profile is no
    longer shared.
61. Choose **Edit…** for an SSO profile. Change its Region and choose
    **Save**. Change its role for a shared profile and confirm the warning
    before saving.
62. Choose **Edit…** for the console sign-in's profile. Confirm only the
    profile name and Region can be changed.

Delete:

63. Choose **Delete Profile…** for one profile. Confirm the sheet names the
    profile, then confirm. The profile leaves the list and other profiles are
    unchanged.
64. Choose **Remove Sign-In…** for an SSO sign-in with profiles. Confirm the
    sheet lists the profiles that will be removed. Cancel once and confirm
    nothing changed, then confirm and check that the sign-in and its profiles
    are gone. Inspect the fixture configuration: comments and unrelated
    sections are intact, and a backup of the previous file exists in the QA
    app's private data.

Sharing from the menu:

65. Open a signed-in profile's actions menu and choose **Share with Approved
    Macs**. Confirm the row reads **Ready** with a small **Shared from This
    Mac** marker at the right of its first line.
66. Open the same menu and choose **Stop Sharing…**. Confirm the confirmation
    sheet, then confirm the row returns to **Ready**.
67. Confirm no profile row has a share button, and that no menu contains
    **Check Access**, **Copy Profile Name**, or **Sign In Without Ending
    Session**.
68. Choose **Sharing…**. Confirm the Sharing page opens, then use the
    **Profiles** back button to return.

Remote Mac restrictions:

69. Open a tab on a paired QA Mac and open **Accounts → AWS** from that tab.
    Confirm its sign-ins show their state and time left, with no **Add…**,
    **Reauthenticate**, **Session Length**, edit, or delete.
70. Set a sign-in on the remote Mac to signed out. Confirm its header offers
    **Sign In Here…**, and that choosing it runs the browser sign-in on the
    Mac you are using.
71. Click **AWS** in that tab's footer. Confirm the popover shows the remote
    Mac's sign-in states with no sign-in buttons, no **Sign In to All** and
    no reminder setting, and says sign-ins are renewed on that Mac.
72. Without control of the remote session, confirm profile menus offer no
    changes. Take control and confirm only the remote sharing and mapping
    actions appear.

73. If a QA Mac with an older TerminalDB is available, open a tab on it and
    open **Accounts → AWS**. Confirm a flat profile list with no sign-in
    headers. Confirm an unchecked row offers **Check Access** when you have
    control, and says to update TerminalDB on that Mac when you do not.

Configuration that is not writable:

74. Quit the QA app, make the fixture AWS configuration folder read-only, and
    reopen. Confirm **Add…** is disabled and the reason is written in orange
    beside it, saying the AWS configuration folder is read-only. Confirm the
    edit and delete menu items are disabled with the same reason in their
    tooltips.
75. Confirm **Sign In**, **Reauthenticate**, **Session Length**, and sharing
    from the menu still work.
76. Restore the folder. Move the fixture configuration file into another
    folder of your own and leave a symbolic link in its place. Confirm
    **Add…** is enabled. Add a profile, then confirm the link is still a link
    and the file it leads to holds the new profile.
77. Point the link at a file that does not exist. Confirm **Add…** is
    disabled and the reason says the link leads to a missing file. Restore the
    fixture and confirm **Add…** is enabled again.

Cleanup:

78. Confirm the current app, paired-device trust, real AWS configuration,
    and approved sharing remain intact. Remove temporary QA apps and helpers.

## Outcomes

Pending.
