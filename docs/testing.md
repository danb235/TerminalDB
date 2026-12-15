# Testing guide

## Fast local checks

```sh
make test-ci
python3 marketing/test_site.py
git diff --check
```

`make test-ci` builds the application, runs the native self test suite, verifies
the code signature, verifies the icon bundle, scans the working tree for
Anthropic API keys, checks the Claude tab state bridge, runs native peer framing/TLS tests, and
exercises real persistent helper sessions.

## Full local checks

```sh
make test
```

The full target adds background tab QA. It opens native windows during the test,
so use `make test-ci` when you need the app to remain in the background.

Focused targets are available:

```sh
make qa-signature
make qa-icon
make qa-secrets
make qa-tabs
make qa-claude-state
```

## Native self tests

The application binary supports:

```sh
build/TerminalDB.app/Contents/MacOS/TerminalDB --self-test
```

The self tests cover terminal parsing, command blocks, history, private
sessions, permission classification, read only inspection, symlink escape
protection, assistant command actions, patch review, profiles, usage parsing,
and product state.

## Visual QA

The application provides deterministic visual fixtures:

```sh
build/TerminalDB.app/Contents/MacOS/TerminalDB --visual-qa
```

Additional arguments select history, inspector, split, and scrollback fixtures.
The current manual and adversarial audit is tracked in
[QA_AUDIT.md](../QA_AUDIT.md).

Visual QA should verify:

- every top-level menu and its in-window panel, sheet, or intentional window
- normal, private, split, and tabbed terminal states
- empty, loading, success, failure, and destructive permission states
- long paths, large output, narrow windows, and multiple Claude profiles
- keyboard focus, VoiceOver labels, contrast, truncation, and scroll behavior
- the app icon at Finder, Dock, About, and alert sizes

## QA runs stay out of the way

A QA run is the app started with `TERMINALDB_PEER_QA=1` or with one of the
flags `--terminal-qa`, `--visual-qa` or `--background-tab-qa`. The self tests
(`--self-test`, `--peer-self-test`) count as test runs too.

**Background mode.** Add `TERMINALDB_QA_BACKGROUND=1` to a QA run to keep it
behind everything else on a Mac that is in use:

```sh
TERMINALDB_PEER_QA=1 TERMINALDB_QA_BACKGROUND=1 build/TerminalDB.app/Contents/MacOS/TerminalDB
```

- The app never activates itself and never puts a window above another
  app's. Its windows, sheets, alerts and popovers open at the back, below the
  normal window level.
- A screen capture by window id and Accessibility still reach those windows,
  so a visible QA pass can press the real controls and read the result.
- The variable must be exactly `1`, and it counts only in a QA run. The
  installed app ignores it and always comes forward when asked.
- A self-test run shows nothing on screen at all, with or without the
  variable.
- One known limit: macOS may slow the timers of an app whose windows are all
  hidden, so a once a second countdown can advance in jumps. Judge tick rates
  in a normal run.

**Preferences.** A QA or self-test run never writes into the installed app's
preferences (`com.terminaldb.app`). It keeps its preferences in a folder of
its own under the temporary directory, named `terminaldb-qa-preferences-`
followed by its process id, and removes the folder when the run ends. A
later QA or self-test run also clears what earlier such runs left behind.
Because the folder belongs to one process, a setting does not survive
quitting and reopening a QA app. Check persistence across launches in the
installed app.

## User-perspective acceptance QA

For every user-visible feature, write a short journey-based QA plan before the
final handoff and execute it through the same installed app and deployed web
interface a user opens. Click the real menu items and buttons, type into the
real forms and terminal, and verify the visible success, error, and recovery
states. Automated tests and developer fixtures remain useful regression gates,
but do not replace this acceptance pass.

For native peer changes, execute [native-peer-qa.md](native-peer-qa.md).
Claude profiles remain native features; TerminalDB cloud accounts are retired.

## CI separation

Application CI ignores marketing only changes. Site CI validates changes under
`marketing/` and deploys only the static site. Release CI runs only for version
tags.

Native multi-Mac acceptance and current evidence: [native-peer-qa.md](native-peer-qa.md).

Optional networking integration (requires Bonjour permission):

```sh
make -C apps/macos qa-peer-network
```

Persistent Keychain identity and TLS signing, on a test Mac with Keychain access:

```sh
TERMINALDB_PEER_VERIFY_KEYCHAIN=1 apps/macos/build/TerminalDB.app/Contents/MacOS/TerminalDB --peer-self-test
```

The normal self-test uses disposable software keys and does not touch Keychain.
The optional Keychain pass uses the installation identity, verifies stable pins
across certificate renewal, and exercises the actual hardware/software signer.
