# AWS sign-ins QA

This plan covers the AWS page of Accounts, which is organized around
sign-ins: an AWS IAM Identity Center (SSO) session that covers several
profiles, or one `aws login` console profile. It also covers the AWS item in
the terminal footer and the sheets that add, edit and delete sign-ins and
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
- Rows have no Share button and no Details button. An unshared healthy
  profile reads **Ready**. A profile reads **Checking…** while its check is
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

Footer (`AWSFooterPresentationTests.swift`, `ClaudeStatusBar.m`):

- Countdown wording in minutes, then minutes and seconds in the last ten
  minutes. The attention color turns on at 30 minutes.
- One sign-in shows its countdown alone. Two show both, soonest first. Three
  or more show the soonest and a count. The title shortens in steps for a
  narrow footer and never truncates.
- A passed estimate reads "Session may have ended". An ended sign-in asks for
  sign-in and outranks a countdown. A sign-in that was never signed in, or
  that ended more than a day ago, does not displace a live countdown.
- A problem that signing in cannot fix stays in the footer text.
- The countdown stays in place while status is briefly marked stale.
- With sign-ins, a click opens a menu with a state row and **Sign In** or
  **Reauthenticate** per sign-in, then **Manage AWS Profiles…**. While a
  browser sign-in runs, only **Cancel Sign-In** is offered for it and other
  sign-in actions are disabled. Without sign-ins, a click opens Accounts.
- A tab on another Mac shows the states with no sign-in actions.
- Menu requests carry the sign-in's own start payload, so they cannot start
  sharing. Malformed input never invents a sign-in.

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
configuration and a fake AWS CLI, through the normal footer, buttons, menus
and sheets. The starting fixture has one SSO sign-in, `company-sso`, with
several profiles in account `111111111111`, and one console sign-in,
`my-account`. Both start signed in.

Footer countdown and menu:

1. Look at the **AWS** item in the terminal footer. Confirm it names both
   sign-ins with a countdown each, soonest first.
2. Narrow the window. Confirm the text shortens to the soonest sign-in and is
   never cut off.
3. Set a fixture sign-in to end in under 30 minutes. Confirm the footer text
   changes to the attention color. Let it pass under 10 minutes and confirm it
   counts minutes and seconds, once a second.
4. Click **AWS**. Confirm the menu lists each sign-in with its state and
   **Reauthenticate**, and ends with **Manage AWS Profiles…**.
5. Choose **Manage AWS Profiles…**. Confirm **Accounts → AWS** opens.
6. Add a third fixture sign-in. Confirm the footer shows the soonest sign-in
   and a count of the others.
7. Set a fixture sign-in to have ended more than a day ago. Confirm the footer
   text no longer asks for sign-in to it, and that the menu still lists it as
   **Not signed in** with **Sign In**.

Sign in, reauthenticate, cancel:

8. In **Accounts → AWS**, confirm each sign-in shows its name, a kind line
   ("SSO" with the portal host, or "Console login" with the account and
   principal), a state line such as "Signed in · 3 h 12 min left · until
   about 4:34 PM", and a single **Reauthenticate** button. Confirm the page
   description says access is checked automatically.
9. Set `company-sso` to signed out. Confirm the state line reads "Signed
   out" with the time it ended, in orange, with **Sign In**, and that the
   footer asks for sign-in. Set every sign-in to signed out and confirm the
   footer reads `AWS · Sign in`.
10. Click **Sign In**. Confirm the browser opens, the header reads **Signing
    in…**, and the button becomes **Cancel**. Confirm the other sign-in's
    button is disabled meanwhile.
11. Click **Cancel**. Confirm the header returns to **Signed out** and
    still-valid access is kept.
12. Click **Sign In** again and complete the browser sign-in. Confirm the
    header reads **Signed in** with a new end time, and that its profiles
    move from **Checking…** to **Ready** without any further click.
13. Click **Reauthenticate** on `company-sso`. Confirm no confirmation sheet
    appears, the status line says the current session is ending, and the
    browser opens. Complete it and confirm a new full-length end time.
    Confirm `my-account` stayed signed in throughout.
14. From the footer menu, choose **Sign In** or **Reauthenticate** for a
    sign-in. Confirm the browser opens without opening Accounts.
15. Confirm that no step above caused a profile to show **Shared from This
    Mac**.

Collapse and expand:

16. Confirm the profiles of `company-sso` are hidden behind a profile count
    such as **6 profiles**. Click it. Confirm the profiles appear, each with a
    name, account and role, and one status line.
17. Close and reopen Accounts, then quit and reopen the app. Confirm the
    sign-in is still expanded. Collapse it and confirm that persists too.
18. Make one fixture profile return access denied. With the sign-in
    collapsed, confirm the header shows "1 profile needs attention" in orange.
    Expand it and confirm the profile reads **Access denied** and does not
    offer **Sign In**.
19. Confirm `my-account` has the same header style as `company-sso`, with
    no profile count.

Session length:

20. Open the actions menu of `company-sso` and open **Session Length**.
    Confirm **Automatic** is checked and names the 8 hour AWS default.
21. Choose **1 hour**. Confirm the header's end time and the footer countdown
    update, and the status line reads "Session length saved."
22. Choose **Custom…**. Confirm the sheet is prefilled with the current
    length. Enter 10 minutes and confirm **Save** is disabled with "Enter at
    least 15 minutes." Enter 91 days and confirm "Enter at most 90 days."
    Enter 10 hours and choose **Save**. Confirm the end time updates and the
    menu lists the 10 hour length as its own checked item.
23. Choose **Automatic**. Confirm the length returns to the default.
24. Open **Session Length** for `my-account`. Confirm **Automatic** names the
    12 hour default.
25. Use a fixture sign-in that is signed in with no recorded sign-in time.
    Confirm it reads **Signed in** with "End time appears after your next
    sign-in" and shows no countdown in the footer.

Add an SSO sign-in and pick profiles:

26. Click **Add…**. Confirm the sheet offers **AWS IAM Identity Center
    (SSO)** and **AWS console sign-in**. Keep SSO and choose **Continue**.
27. Paste a fixture start URL. Confirm a sign-in name is suggested. Enter a
    name that already exists and confirm the sheet says so and blocks
    **Continue**. Enter a new name and an SSO Region, then choose
    **Continue**.
28. Confirm the sheet reads **Complete the Sign-In** while it waits.
    Complete the browser sign-in. Confirm the sheet then lists the fixture
    accounts and roles loaded from AWS. With a fixture that returns only part
    of the list, confirm the sheet says the list is incomplete and offers
    **Load Again**.
29. Select two roles. Change one suggested profile name. Confirm the button
    reads **Add 2 Profiles**. Choose it.
30. Confirm the new sign-in appears in the list with a count of 2 profiles,
    and that the profiles are checked and become **Ready** on their own.
31. Open the new sign-in's actions menu and choose **Add Profiles…**. Confirm
    the two roles already added are marked with their profile names. Add one
    more.
32. Repeat **Add…** for another SSO sign-in and choose **Not Now** at the
    list. Confirm the sign-in is kept with no profiles.

Add a console sign-in:

33. Click **Add…**, select **AWS console sign-in**, and choose **Continue**.
    Enter a profile name and Region, then choose **Sign In**.
34. Cancel the browser sign-in. Confirm no profile was added to the list or
    the fixture configuration.
35. Repeat and complete the browser sign-in. Confirm the profile appears as
    its own sign-in row, signed in, with an estimated end time.

Edit:

36. Choose **Edit Sign-In…** for an SSO sign-in. Rename it and choose
    **Save**. Confirm the header shows the new name and its profiles are still
    attached.
37. Share one of its profiles first (step 42), then choose **Edit Sign-In…**
    and change the SSO Region. Confirm the sheet warns that saving stops
    sharing that profile. Cancel and confirm nothing changed. Repeat and
    save. Confirm the sign-in then reads signed out and the profile is no
    longer shared.
38. Choose **Edit…** for an SSO profile. Change its Region and choose
    **Save**. Change its role for a shared profile and confirm the warning
    before saving.
39. Choose **Edit…** for the console sign-in's profile. Confirm only the
    profile name and Region can be changed.

Delete:

40. Choose **Delete Profile…** for one profile. Confirm the sheet names the
    profile, then confirm. The profile leaves the list and other profiles are
    unchanged.
41. Choose **Remove Sign-In…** for an SSO sign-in with profiles. Confirm the
    sheet lists the profiles that will be removed. Cancel once and confirm
    nothing changed, then confirm and check that the sign-in and its profiles
    are gone. Inspect the fixture configuration: comments and unrelated
    sections are intact, and a backup of the previous file exists in the QA
    app's private data.

Sharing from the menu:

42. Open a signed-in profile's actions menu and choose **Share with Approved
    Macs**. Confirm the row reads **Shared from This Mac** and **Ready ·
    Renews automatically**.
43. Open the same menu and choose **Stop Sharing…**. Confirm the confirmation
    sheet, then confirm the row returns to **Ready**.
44. Confirm no profile row has a share button, and that no menu contains
    **Check Access**, **Copy Profile Name**, or **Sign In Without Ending
    Session**.
45. Choose **Sharing…**. Confirm the Sharing page opens, then use the
    **Profiles** back button to return.

Remote Mac restrictions:

46. Open a tab on a paired QA Mac and open **Accounts → AWS** from that tab.
    Confirm its sign-ins show their state and time left, with no **Add…**,
    **Reauthenticate**, **Session Length**, edit, or delete.
47. Set a sign-in on the remote Mac to signed out. Confirm its header offers
    **Sign In Here…**, and that choosing it runs the browser sign-in on the
    Mac you are using.
48. Click **AWS** in that tab's footer. Confirm the menu shows the remote
    Mac's sign-in states with no sign-in actions.
49. Without control of the remote session, confirm profile menus offer no
    changes. Take control and confirm only the remote sharing and mapping
    actions appear.

50. If a QA Mac with an older TerminalDB is available, open a tab on it and
    open **Accounts → AWS**. Confirm a flat profile list with no sign-in
    headers. Confirm an unchecked row offers **Check Access** when you have
    control, and says to update TerminalDB on that Mac when you do not.

Configuration that is not writable:

51. Quit the QA app, make the fixture AWS configuration folder read-only, and
    reopen. Confirm **Add…** is disabled and its tooltip gives the reason.
    Confirm the edit and delete menu items are disabled with the same reason.
52. Confirm **Sign In**, **Reauthenticate**, **Session Length**, and sharing
    from the menu still work.
53. Restore the folder. Move the fixture configuration file into another
    folder of your own and leave a symbolic link in its place. Confirm
    **Add…** is enabled. Add a profile, then confirm the link is still a link
    and the file it leads to holds the new profile.
54. Point the link at a file that does not exist. Confirm **Add…** is
    disabled and the reason says the link leads to a missing file. Restore the
    fixture and confirm **Add…** is enabled again.

Cleanup:

55. Confirm the current app, paired-device trust, real AWS configuration,
    and approved sharing remain intact. Remove temporary QA apps and helpers.

## Outcomes

Pending.
