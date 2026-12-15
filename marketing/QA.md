# Marketing website QA

Run this pass on the release candidate served from `marketing/`. Keep automated
checks and browser outcomes separate. No real credentials or terminal contents
should appear in screenshots or recorded evidence.

## Automated checks

Run `python3 marketing/test_site.py`. The check validates document and heading
structure, links and section order, local assets and screenshot dimensions,
required product boundaries, generic profile copy, security headers, and
credential patterns. It does not prove visual layout, download availability, or
native functionality.

## Visible browser pass

1. At desktop widths of 1440 and 1024 pixels, open the top of the page. Confirm
   the hero has a clear title and primary download action; the native screenshot
   is readable and does not cover text. Check aligned card padding and headings
   through the workstation, Claude, AWS, usage, tools, privacy, and download areas.
2. At 768, 390, and 320 pixels, inspect the entire page. Confirm navigation wraps
   intentionally, columns stack, profile examples fit, images retain aspect ratio,
   buttons remain usable, and no text or page content creates horizontal scroll.
3. Use every header link, the logo, and footer links. Confirm each internal
   destination appears below the sticky header. Check the three download buttons
   target the same latest stable `TerminalDB-macOS.zip` asset. Follow Release notes
   and GitHub documentation links and verify the release asset is available.
4. Use only the keyboard from a fresh page load. Reveal Skip to content, activate
   it, then navigate links and FAQ summaries. Check visible focus and natural tab
   order. Open and close each FAQ using Enter or Space. No pointer-only control
   should be necessary.
5. Enable reduced motion and reload. Confirm anchor navigation does not animate.
   Disable JavaScript and repeat navigation and FAQ interaction. At 200% zoom,
   confirm text and controls remain accessible without overlapping.
6. Inspect all four native screenshots at full size. Confirm they show the release
   interface and only synthetic data. Alt text should describe the visible app,
   not an obsolete layout or a long transcription of account values.
7. Read every heading, description, FAQ, and metadata summary as a first-time
   visitor. Copy uses the present tense, introduces the native terminal and its
   core tools, and explains current benefits without migration history or
   comparisons to former implementations. A new tab starts on This Mac; another
   workstation is an explicit choice; both pairing approvals and both account-sync approvals are
   clear; LAN works without internet; away access uses the user's VPN. No public
   terminal ports, browser terminals, cloud account requirement, or security
   guarantee should be implied.
8. Read the account edge cases. A reusable Claude account added away from home
   syncs on return to approved Macs. Ordinary local sign-ins need Share Sign-In.
   AWS profiles are detected generically and can be added, edited, and deleted
   in the app, collisions offer aliases, and cached access expires unless
   renewed. Each sign-in has one button, Sign In or Reauthenticate, and an
   estimated time left. Unpairing cannot revoke copies already issued.
9. Confirm download requirements are visible: macOS 13+, Apple Silicon (M1 or later),
   not notarized, GitHub source and checksum verification, and first-launch
   instructions. The download steps explain the one-time manual update from
   0.6.7 or earlier, away from the hero, and retain the stable ZIP URL. Do not
   imply that the app has completed Developer ID notarization.
10. With browser network inspection, reload and expand FAQ disclosures. The page
    should request only its own HTML, CSS, favicon, and four screenshots. It should
    make no analytics, font CDN, script, account, or terminal connection requests.
    External GitHub requests should occur only after following a link.

## Release evidence, November 3, 2026

Automated validation:

- Passed `python3 marketing/test_site.py` after refreshing both native captures,
  matching their 1920 × 1264 dimensions, and fixing the skip destination's focus.
- Static review confirms no scripts, external fonts, analytics, forms, embeds, or
  account endpoints. The production CSP disallows scripts, connection requests,
  frames, and form submission. This is source/header evidence, not a browser
  network-inspector result.

Visible browser and native capture outcomes:

- At 1440 and 1024 pixel desktop widths and 768, 390, and 320 pixel widths, the
  page had no horizontal overflow.
- Workstations, Claude, AWS, and Privacy header links reached their sections
  with a 104 pixel offset below the sticky header.
- All eight FAQ disclosures opened and closed using Enter.
- Skip to content transferred keyboard focus to the main landmark after adding
  its `tabindex="-1"` destination.
- The GitHub security documentation link opened successfully.
- Both product images are current native 0.6.5 screenshots at 1920 × 1264. The
  capture app used a private synthetic shell and three fictional reusable Claude
  accounts. Fictional usage/history show the current interface without a pace
  warning. No real terminal contents, account credentials, or device identities
  were captured. Screenshot URLs are versioned to replace previously cached UI.

Not executed or still pending:

- Public release asset download and availability: pending publication. All three
  download links are statically verified to target the same latest stable
  universal `TerminalDB-macOS.zip` asset.
- OS reduced-motion setting, JavaScript-disabled browsing, 200% browser zoom,
  and browser network inspection were not executed. Static CSS includes reduced
  motion handling, and the page has no JavaScript dependency, but those checks
  must not be reported as visible passes.
- Native application functionality and physical Mac/VPN scenarios are covered
  separately; this website pass does not substitute for those tests.

## Present-tense product copy review

Plan: read the introduction, privacy section, account FAQs, and page metadata as
someone encountering TerminalDB for the first time. Check that the native
terminal and its core tools lead the page, current capabilities use the present
tense, and device/account approval, VPN, expiry, and installation boundaries
remain clear. Inspect desktop and phone layouts and use the normal navigation
and revised FAQ controls.

Automated outcome:

- `python3 marketing/test_site.py` passes after updating the existing account
  boundary assertion to match the present-day account-free product description.

Visible browser outcomes:

- The introduction identifies the native terminal, command history, project
  tools, and Claude assistance. The privacy section explains direct paired-Mac
  connections over LAN or VPN. Both read without migration context.
- At 1440, 390, and 320 pixel widths, the page has no horizontal overflow. The
  hero and privacy copy wrap within their columns; Privacy navigation clears
  the sticky header.
- Both revised account FAQs open through their normal summary controls and
  display the present-tense reconnect and token-sharing explanations.
- Independent editorial review finds no past/future product narrative or
  migration framing; the security and provider boundaries remain intact.

This pass covers website copy and layout. Native application behavior and the
broader accessibility/network-inspector scenarios are unchanged and are not
claimed as newly executed here.

## Product accuracy review, November 4, 2026

Plan: compare every public claim with the current workstation, Claude account,
and AWS sharing implementation. Review changed text at desktop and phone
widths, follow AWS navigation, and open both revised FAQ disclosures through
their normal controls. Keep this pass limited to marketing copy; the installed
native release and running terminal sessions do not need replacement.

Automated outcome:

- `python3 marketing/test_site.py` and `git diff --check` pass. The existing
  credential-boundary assertion now covers temporary AWS credentials, including
  supported console-login credentials as well as SSO role credentials.

Visible browser outcomes:

- The live page matches the repository before editing. The terminal remains
  the primary product message; requirements state Apple Silicon and macOS 13+.
- In the local preview at desktop width and 390 pixels, the revised AWS section
  wraps within its columns and the AWS navigation reaches the intended section.
- The AWS and Claude sharing FAQs open through their normal disclosure controls.
  AWS describes the current Sync Now and Sign In Here actions and distinguishes
  an offline source Mac from connectivity to AWS. Claude explains restarting
  after renewal. Sharing approval and provider expiry boundaries remain clear.
- Independent source review confirms that renewing an SSO session applies to all
  local profiles using that session; publication remains limited to selected
  profiles. The privacy note includes AWS provider activity.

Native functionality, physical networking, browser network inspection, and the
broader accessibility matrix are not newly tested by this copy-only pass.

## Ready and automatic renewal copy

For 0.6.9, review AWS copy against the Ready-first native interface. Expiry and
Check Access belong in Details, renewal is automatic, and a check does not
promise eight more hours. Required sign-in follows AWS authentication failure;
sharing remains selected and source-offline use still ends at actual expiry.

- Static site validation passes with the updated copy and Ready illustration.
- Local browser review at desktop and 390-pixel widths confirms the AWS copy
  and illustration fit. AWS navigation and the updated source-offline FAQ work
  through their normal controls.
- Native interface and live provider outcomes are recorded separately in the
  AWS Ready QA pass; website review does not substitute for them.

## Sign-in copy

Review AWS copy against the sign-in interface. Sign In, Reauthenticate and
the estimated end time are on each sign-in. Access is checked automatically,
so the site must not mention Check Access, Details, or a Sign In Here action
for a local profile. Sharing is chosen per profile from its actions menu, and
signing in never starts sharing. A received profile offers Sign In on This
Mac only when its shared access is not usable.

- Static site validation (`python3 marketing/test_site.py`) passes with the
  updated copy and illustration.
- The AWS illustration shows a sign-in with its Sign In button on the sign-in
  itself, its profiles indented under it without buttons, and a received
  profile below. Its visual review is part of the pending browser review.
- Local browser review at desktop and 390-pixel widths, including the AWS
  section and the source-offline FAQ through their normal controls: pending.

The sections above record reviews of earlier builds. They name the Sign In
Here, Check Access and Details controls of those builds.

## Accuracy audit and native AWS captures, December 15, 2026

Plan: check every sentence of the page against the app sources at the release
candidate, replace the AWS illustration with native captures, recapture the
hero and Claude Accounts from the same build, and run the visible plan above
in a browser at desktop and phone widths.

Automated outcome:

- `python3 marketing/test_site.py` passes. It now expects four screenshots with
  their real dimensions, the shared cache version, the profile management and
  one-button renewal copy, and no removed control names or illustration styles.

Copy outcomes (each checked against a string or behavior in the app sources):

- AWS: the section now says profiles can be added, edited, and deleted in the
  app, that the status bar shows the time left and opens the sign-ins, and
  that Sign In to All, the reminder, and Session Length exist. The former
  "live countdown" wording is gone because the status bar item is quiet.
- The app has no "Usage & Settings" control; the page now says to click Usage
  in the status bar and open Details. The API key is described where it is
  set, in AI Chat Settings.
- Pairing uses the app's own path, TerminalDB → Workstations → Add Mac. The
  saved address is called the LAN address, as in the Connection sheet.
- Claude approval is called sharing, as in the app, and Share Sign-In is
  reached through Details. Switching accounts needs an idle tab.
- First launch: the Open Anyway button appears only after one blocked launch,
  so the step now says to open the app once first.
- A restored workspace tab reconnects only while its session still exists; an
  ended session offers a new terminal. The page no longer promises a
  reconnectable placeholder in every case.

Native capture outcomes:

- All four images come from one run of the release candidate in its isolated
  QA mode with a private home, a fixture AWS configuration, and stand-in `aws`
  and `claude` executables. No real account, host, path, or terminal content
  is in frame, and the window capture contains no pointer.
- The AWS fixture has two sign-ins. One is signed in with about eight hours
  left. The other was signed in earlier in the run and has ended, so the
  popover lists it first with Sign In and the status bar names it. The hero
  and Claude captures are taken while both are healthy, so their status bar
  shows the quiet time left.
- The status bar detail has an alpha channel. Any area outside the window and
  popover is fully transparent, and it contains no opaque white pixels. On the
  page it sits on the figure's dark background at 1440 and 390 pixels.
- Compared with the 0.6.5 captures: Accounts now opens beside the terminal
  with Claude and AWS pages instead of covering it, and the status bar shows
  an AWS item with the time left.
- Final recapture: at the default window size the Claude page shows all three
  accounts with their usage lines, and Refresh Usage, Add Claude Account… and
  Sharing… whole on one pinned line. The AWS page shows no success sentence at
  the bottom, and the caption about times marked "about" is whole. The window
  was not enlarged.
- The capture instance ran in the app's background QA mode. It never came
  forward: the frontmost app was the same before and after the run, and the
  status bar popover stayed open for its capture while the app was inactive.
  The inactive window look in the captures is expected.
- Last recapture on the build that sizes buttons from their titles: three
  images changed (slightly wider action buttons and new end times) and the
  hero image came out byte-identical. The run again stayed in the background.
  Every control name the page quotes was checked against that build's strings
  and none had changed, so the copy is unchanged.
- The run does not write to the installed app's preferences. The expanded
  sign-ins preference in the installed app's domain read the same before and
  after the run, with the sign-in left expanded at quit.

Visible browser outcomes (local preview, Chrome through Playwright):

- 1440, 1024, 768, 390, and 320 pixel widths: no horizontal overflow. No
  clipped text at 1440 pixels or in the 390 pixel screenshots. The AWS section shows the status bar detail beside the copy
  and the Accounts capture full width at desktop sizes; both stack at 768
  pixels and below.
- All five images load and keep their aspect ratio (1920 × 1264 and
  1000 × 680).
- Header links and the logo land their sections 104 pixels from the top,
  below the 75 pixel sticky header.
- FAQ: all eight disclosures opened from the keyboard in tab order,
  alternating Enter and Space, with a visible focus outline. Enter closed the
  last one again.
- Reduced motion (emulated `prefers-reduced-motion: reduce`): the AWS header
  link placed its section at once, with scroll behavior `auto` and no
  transitions on links, buttons, or summaries.
- 200% zoom, checked as its layout equivalent (a 720 pixel wide viewport for a
  1440 pixel window): no horizontal overflow, no overlapping controls, and
  every button and summary at least 38 pixels tall. The browser's own zoom
  control was not used.
- JavaScript disabled: not applicable. The page has no scripts and its
  content security policy forbids them, so there is nothing to disable.
- The page requested only its HTML, stylesheet, favicon, and four screenshots.
  It has no scripts or forms.
- The three download links are identical and the URL redirects to the
  latest release asset. The GitHub source, issues, license, release, AWS
  sharing, and security model links each return a page.

Not executed or still pending:

- The public site still serves the previous page until this change deploys.
- Screenshot URLs use `?v=0.7.0`, the release these captures were taken for.
