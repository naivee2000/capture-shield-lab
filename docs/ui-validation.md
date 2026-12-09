# Packaged application UI validation

Build 23 requires 17 cases per round. The source-exit test quits the isolated focus helper, checks the details in Normal and Legacy, and starts the replacement source manually using synthetic audio. Build 21 added packaged source search, local favorites and persistence after restart with 16 cases per round. Build 20 added a compact-window test that opens the native Normal source menu as a positive control, then selects and cancels from the Legacy table. It checks direct access to the Legacy controls, the in-window More commands, selected source, native menu-tracking count, recording phase, unchanged draft and zero sends. Its suite contained 15 UI cases per round.

This suite launches the **actual `.app` built by `scripts/build.sh`** with Apple's `XCUIApplication(url:)`. The separate Xcode project compiles only the UI test runner, not a second application. XCTest drives native controls, keyboard input, crop drags and WebKit upload callbacks. A successful build alone is not a UI result.

## Run on another Mac

Use Apple Silicon and an actual macOS version from **15.8.2 through 27.x**. This is the review range; the application deployment minimum remains **15.6**. Install a full Xcode version compatible with that host and Swift 6.2 or newer. Command Line Tools remain sufficient for ordinary app builds but do not include the XCTest UI runner.

```bash
gh repo clone naivee2000/capture-shield-lab
cd capture-shield-lab
# Optional: select an installed full Xcode for this shell only.
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
bash scripts/test-ui.sh --preflight
bash scripts/test.sh --no-parallel
python3 -m unittest discover -s Tests/ScriptTests -v
bash scripts/test-ui.sh
```

Use an unlocked graphical test session, an ABC/English input source, a primary visible desktop area of at least **1200×850 logical points**, and no other CaptureShield instance running. This leaves room for the 980×700 window and native movement/resizing; it is a test prerequisite, not a new app minimum size. Preserve any personal draft before closing your app yourself. The preflight does not quit apps, change permissions/display settings or install Xcode. It reports missing prerequisites as `not-tested` (exit 2). UI authorization is established only when XCTest actually launches; a successful preflight cannot attest to it. Complete legitimate system authorization locally if requested. Never patch TCC, disable SIP or grant capture permission merely to make this offline suite pass.

CI uses `ui-display.swift --ci-adjust` to select an already-supported virtual display mode using Apple's Core Graphics session configuration API; it refuses to adjust outside GitHub Actions. A separate read-only check records the resulting logical size. The change lasts only for that ephemeral login session. Other Macs are never adjusted automatically. The small default 1024×768 hosted desktop cannot establish a 980×700-window result because macOS clamps the frame to the available area.

The test command prints a run ID. It creates unique application identifiers under `dev.naivee2000.captureshield.uitest`, independent preview defaults, a nonpersistent WebKit store and synthetic image/voice fixtures. A per-test launch token seeds a fixed set of preview preferences inside that process, avoiding cross-process preferences-container differences; relaunch with the same token preserves changes made by the test. Seeding is unavailable to normal application identifiers or normal chat mode. It does not open the normal account store, capture the screen, use the microphone, record meeting audio, download speech models or contact ChatGPT. The application still uses the production attachment coordinator, public file-picker delegate, draft insertion and window settings. Only offline speech input/results are substituted.

On APFS, generated apps, Swift build files and DerivedData go under the run's ignored workspace. On exFAT, the runner creates a sparse APFS image in that workspace and mounts it under `/Volumes/CaptureShieldUI-<run-id>`. Its 80-GiB maximum is not preallocated. Nothing formats or repartitions the external disk. Signing failures stop the run. Paths are derived from the checkout/run ID and work when the checkout contains spaces; no SANDISK or developer-home path is required.

## Checks and verdicts

The default run performs **three sequential rounds**, each bounded to twenty minutes, without parallel UI execution or failure retries. The test cases cover:

- Packaged process launch, editable WebKit input, quit and restart, and confirmed local login reset using the nonpersistent preview store.
- Normal/Legacy sharing attributes, whole-window/content alpha, background alpha, Dock activation policy, 70/90/140% zoom, popup inheritance, dialogs and draft preservation.
- Native title-bar dragging, resize to 640×480, multiline editing, selection/undo, scroll and frame restoration; the other cases start at 980×700.
- Real image preview/crop/reset/cancel, cancelling a delayed synthetic retake with Add disabled, three consecutive synthetic file handoffs, visible image dimensions/counts, deletion/re-addition, unchanged draft and no automatic send.
- Compact-window movement, synthetic composition blocking, global hide/show with Finder foreground, minimize/restore.
- First Record after launch via the shortcut or toolbar using the saved synthetic source, idle/recording/cancel/processing/completed states, append exactly once, existing draft and attachment preservation.
- Synthetic recognition error, retained editable transcript, folding/reopening and explicit add.
- Three consecutive successful recordings with preserved draft/image and exactly one append per segment.
- A retained/edited error result, cancellation of a new segment, another recording and manual merged append.
- Normal/Legacy keyboard focus without changing the independently running background application’s foreground identity, plus focus return after hide.
- Persisted pin controls and native full-screen background behavior, using a separate synthetic FocusHost application.
- Website Home hover opens the synthetic history rail, retained through typing/mode changes; no duplicate native Sidebar control. Read-only page compatibility still reports structural status.
- Return and keypad Enter through the actual preview/file delegate; a crop survives window resizing, two images remain, draft is preserved, and normal chat Return resumes only after confirmation.
- Legacy's in-window grip, fixed top-left/minimum size, zoom/restore, Normal native edge resizing and absence of Sidebar in a compact toolbar/overflow.

Native tests additionally cover held/repeated Enter, pending handoff, busy/crop drag, composition/modals, exact crop pixels and screen bounds. These state-level checks are not a physical keyboard or meeting-cursor result.

Focus-specific keys are sent by XCTest through the already-foreground background test application, avoiding activation of the panel's application. Actual keyboard input destinations, panel key state and the background foreground PID remain asserted; targeting an element alone is never proof of delivery. No separate event-posting permission is requested or assumed.

Custom chat panels are exposed as accessibility system dialogs; resolve their stable owned-surface identifiers instead of assuming an ordinary window role. Metadata combines AppKit inventory with owned windows, while popup acceptance also requires the actual accessibility surface.

Read-only native metadata supplements visible UI assertions for window geometry, sharing settings and alpha. It samples in common run-loop modes during menu/resize tracking and includes monotonic sample time; stale samples cannot satisfy an assertion. That output is enabled only for an isolated UI-test bundle launched with `--chat-preview`. It contains no page text and exposes no application-control commands. An actual image decoded by the offline webpage is required after file handoff; returning a file URL alone is insufficient.

The JSON summary records actual OS/build, architecture, source commit, toolchain, app version/build/hash, each round's counts and failure stage. Exit 0 means all expected UI cases passed in every requested round. Zero, skipped, partial or unknown counts fail. The native `scripts/test.sh` runs explicit selections in fresh processes, once each (other cases, window lifecycle and system configuration; newer SwiftPM may split a selection further by test target), uses a synchronous test entry point to survive a stopped AppKit run loop, and requires a nonzero successful completion marker for every Swift Testing process; an early process exit with code 0 is a failure. Exit 1 means failure; exit 2 means a missing environment or UI-authorization prerequisite. The first failed round is retained and subsequent rounds do not run. Separate `real_capture`, `real_speech`, `real_chatgpt` and `receiver` fields stay `not-tested`.

To check the harness itself:

```bash
bash scripts/test-ui.sh --negative --repeat 1
```

This deliberately requires an absent control in the launch test. **Expected: exit 1**, one failed assertion, and `negative_control_expected_failure: true`. An authorization failure, missing executable or zero tests cannot satisfy that control. CI verifies this separately after a successful full run. Script tests additionally reject a wrong app identity/path and unsafe cleanup requests.

An application defect needs a reproducible failed behavior, a scoped fix and a new run. A test selector or resource-preparation defect is a harness issue. Unavailable Xcode, locked sessions, authorization restrictions or absent OS images are environment limits. Do not erase the first failure or rerun unchanged failures until they happen to pass.

## Evidence that still needs devices

Hosted UI tests do not establish real ChatGPT login/upload success, actual screenshot pixels, audio filtering or speech quality. Unicode text and synthetic composition do not establish physical Pinyin candidate behavior. Alpha and sharing properties do not establish local physical appearance or receiver hiding. Use [the device/receiver matrix](testing.md), record sender/receiver OS and client versions, and repeat full-display trials three times. Existing user success reports remain scoped to their original environment.

Check real screenshot → crop → visible attachment, keep a preexisting draft, add/delete/re-add images, then manually send a harmless image to verify interpretation. For voice, use harmless English/Mandarin audio, verify app filtering and no microphone, stop/cancel, draft preservation and manual editing. For Teams, independently observe Normal/Legacy, candidates, popups, background continuity, other windows and mode transitions. Keep Private Cursor restricted to the offline experiment until receiver evidence supports enabling it.

## Clean only registered test resources

Copy the sanitized summary into the review ledger before deleting raw evidence. Raw logs, xcresult, screenshots and recordings stay ignored and must not be committed.

```bash
bash scripts/cleanup-tests.sh --dry-run
bash scripts/cleanup-tests.sh --run-id uiYOUR-PRINTED-RUN-ID
```

Cleanup accepts a registered run ID, not an arbitrary deletion path. It validates ownership, summary, canonical paths, the image's actual mount location (including during dry-run) and use state. It also verifies each existing test application's Bundle ID and refuses redirected application directories or identity files before unregistering anything. It refuses uncertain inspection or nested mounts, does not follow build-product symlinks, unregisters only that run's test apps, detaches its verified image, and removes its build/raw evidence, attachment directory and preview preferences. Technical summary and ownership manifest remain. It reports allocated bytes, not the sparse image's maximum size. A still-running test or unfinished run is retained for inspection; cleanup does not kill it. Close only windows created for this test.

Old unregistered QA builds and shared caches require a separate inventory and proof that no process uses them. Never delete the normal app, active QA042, website/login storage, another project's cache or unknown files. CI's ephemeral runner is discarded after its job; the workflow retains only sanitized GitHub log/summary evidence and no uploaded raw xcresult artifact.

The repository-local [compatibility skill](../.agents/skills/capture-shield-compatibility/SKILL.md) routes future reviews to these same commands. No global skill installation is required.

Reference: [Apple XCUIApplication URL initializer](https://developer.apple.com/documentation/xcuiautomation/xcuiapplication/init(url:)-90e7z).
