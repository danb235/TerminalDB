# TerminalDB marketing site

This folder is the complete static marketing site. Website changes are isolated
from native app builds and releases. The page needs no JavaScript, framework,
external font, analytics, account bridge, or terminal connectivity endpoint.
Native HTML disclosures provide the FAQ interaction; all navigation and download
links work without scripts.

## Preview and validation

```sh
cd marketing
python3 -m http.server 4173
```

Open `http://127.0.0.1:4173`. From the repository root, run:

```sh
python3 marketing/test_site.py
```

The checks cover semantic structure, keyboard entry points, anchor destinations,
local assets, actual PNG dimensions, stable download links, product boundaries,
privacy headers, accidental credentials, and user-specific data. They supplement
the [visible website QA plan](QA.md); they do not replace a browser pass.

## Product copy

Write for a first-time visitor in the present tense. Lead with the native
terminal, command history, project tools, and Claude assistance. Describe what
people can do today; omit migration history, former implementations, release
announcements, and comparisons to unfamiliar alternatives.

Workstation connections are direct over a LAN or an existing VPN. Pairing
is bilateral, and Claude and AWS sharing each require separate bilateral
approval. Keep the distinction between ordinary local Claude sign-ins and shared
reusable sign-ins. AWS shares selected temporary credentials, never a promise of
access after expiry or a copy of all AWS login/refresh state. Profile names are
generic examples; identity and conflict handling must work for anyone's profiles.

Quote a control only by the name the app shows, without its trailing ellipsis:
Add Mac, Share Sign-In, Take Control, End Session, Use on This Mac, Sign In on
This Mac, Reauthenticate, Sign In to All, Session Length. Check each name
against the app sources before publishing. AWS end times are estimates, so say
"time left" or "estimated", never an exact expiry.

New tabs start locally. Execution stays on the selected workstation, which must
remain awake and logged in. Session continuity does not survive session-host
failure, logout, or reboot. Do not claim universal connectivity, provider
endorsement, automatic file synchronization, or absolute security.

All download buttons use the latest stable `TerminalDB-macOS.zip` GitHub asset.
The current build requires an Apple Silicon Mac (M1 or later) running macOS 13
or later and is not
notarized. Keep that installation caveat visible near the primary download and
in the installation instructions until the release process changes.

Keep the one-time manual update from 0.6.7 and earlier in the download/install
instructions, separate from the hero. Those versions' updaters expect a
universal bundle and cannot install the current Apple Silicon app. Do not
introduce an intermediate download or change the stable URL.

## Product screenshots

The hero, Claude account, and AWS sections use native TerminalDB captures:

- `uploads/terminaldb-native-current.png` (terminal, 1920 × 1264)
- `uploads/terminaldb-accounts-current.png` (Accounts on the Claude page, 1920 × 1264)
- `uploads/terminaldb-aws-current.png` (Accounts on the AWS page, 1920 × 1264)
- `uploads/terminaldb-aws-footer-current.png` (status bar AWS item with its
  sign-ins open, a 1000 × 680 detail of the same window)

Capture all four in one run from the build being released, so they agree with
each other. Use the app's isolated QA mode (`TERMINALDB_PEER_QA=1`,
`TERMINALDB_PEER_EPHEMERAL_IDENTITY=1`, a private `TERMINALDB_PEER_STATE_DIR`,
`HOME` and `ZDOTDIR`, a fixture `AWS_CONFIG_FILE`, and a fake `aws` named by
`TERMINALDB_AWS_QA_EXECUTABLE`), drive it with Accessibility actions, and
capture the window with `screencapture -l` so no pointer is in frame. Accounts, paths, hosts, usage, and reset
times must be fictional fixtures. Never capture real terminal contents, identity
fingerprints, account identifiers, tokens, passwords, or pairing material. Refresh
the captures when the native interface changes, and update each image's width,
height, and alternative text. The test reads the PNG dimensions directly. Set
`SCREENSHOT_VERSION` in `test_site.py` and each image's `?v=` value to the
release version so browsers replace cached captures.

AWS fixtures use `company-sso` and `partner-sso` sign-ins, `development`,
`staging`, `production` and `sandbox` profiles, repeated-digit account numbers,
and `example.com` portals. The page has no AWS illustration or account form.

## Deployment

The current public site is [terminaldb.pages.dev](https://terminaldb.pages.dev/).
The custom domain is not configured; custom-domain setup is separate from this
website update, and no DNS changes are included.

Cloudflare Pages serves `marketing` as its asset directory through the dedicated
site workflow. Configure repository variable `CLOUDFLARE_PAGES_PROJECT` and the
secrets `CLOUDFLARE_ACCOUNT_ID` and `CLOUDFLARE_API_TOKEN`. Deploying this static
site does not create terminal infrastructure or change native device trust.

`_headers` blocks script execution, network requests, embeds, and form submission.
CSS and screenshots use short revalidation caching so a release can replace the
stable asset names without leaving the previous interface cached for a week.

## Design

The page keeps TerminalDB's Graphite Ledger palette: graphite surfaces, cyan
context, lime availability, restrained borders, and native system typography.
Semantic HTML and local CSS support the layout, with native app screenshots
as the visual source of truth.
