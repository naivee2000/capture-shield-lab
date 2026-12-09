# Speech source and language status (0.6.14 / build 23)

When a selected app exits, transcription details ask you to select a source. Open the picker and confirm another running app. The summary, details and icon update immediately. Browsing, starring or dismissing the picker leaves the selection alone. Press Record to start the replacement source.

If the old source was recording, any recovered text remains available for review. A genuine permission, cleanup or language problem retains its own message. The Compatibility panel separately identifies the last speech error for diagnosis.

Opening audio settings checks the selected language locally. Changing English or Mandarin checks that language and updates the label and details together. Use **Prepare language** if the system reports that the language needs preparation or authorization. Record rechecks readiness before starting capture. Cancelling a preparation checks the resulting state again; you can retry manually.

## Reproduction and regression

On the previous version a synthetic source exit followed by selection of source B left the old selection warning visible. First opening settings also left language readiness unchecked. Regression tests now assert the visible details, summary, accessible icon severity, selection, retained transcript, draft and send count. The packaged UI test launches and quits its own signed source helper, exercises Normal and Legacy, and manually starts another synthetic recording.

On the first cross-system run, macOS 15.8.2 passed all 17 packaged cases in round one. In round two its source-exit test could not find the inline picker footer after changing foreground applications. The test now waits for the chat to regain key-window status, the selected sharing policy to take effect, and the audio settings and list to be visibly open before clicking. The source-warning, retained-text and recording assertions remain in place.

On the development Mac (Apple Silicon, macOS 26.6.2 / 25G83), a separate signed test host exercised the production Apple speech backend. English returned an installation request, reached installed in about 15.5 seconds, and was ready on repeat without another installation. Mandarin went from supported to installed after the host reserved its locale and also stayed ready on repeat. A second check cancelled at the initial checking stage and both languages prepared successfully afterward. These results describe this installation; the earlier intermittent failure did not recur. Cancellation during a slow install is covered with a controlled test backend.

A clean GitHub clone of `32be30f5f8a6` built and registered both arm64 applications with valid signatures and a macOS 15.6 deployment floor. The three native test processes reported 168, 10 and 1 tests respectively. Three opt-in scenarios (two-source audio capture, live recognition and layout export) were skipped in the default suite. All 20 script tests passed.

The final cross-system run used the same source commit and the actual packaged application in offline preview. Each host passed its build, native tests, packaged UI rounds, and deliberate-failure controls. [GitHub Actions run](https://github.com/naivee2000/capture-shield-lab/actions/runs/48411553913)

| Apple Silicon host | Xcode | Passed cases in rounds 1 / 2 / 3 | Failed / skipped |
| --- | --- | --- | --- |
| macOS 15.8.2 (24H232) | 26.3 | 17 / 17 / 17 | 0 / 0 |
| macOS 26.7.2 (25G332) | 26.6 | 17 / 17 / 17 | 0 / 0 |
| macOS 27.0.1 (26A434) | 27.2 | 17 / 17 / 17 | 0 / 0 |

Teams was unavailable on the development Mac. The packaged tests observed an actual workspace exit notification from the disposable helper. The local desktop was locked during direct button verification, so a local click through Prepare with real assets remains a device check. The separate signed-backend results above used real Apple assets; the hosted UI fixtures used synthetic speech.

## Quick check on another Mac

1. With a disposable meeting session, select its source, then quit that app. Open transcription details, select a different running app, and open details again. Check that the replacement is named, the selection prompt is gone, and recording waits for Record.
2. Repeat during a recording. Review any recovered text after switching the source.
3. Open audio settings, select English and use Prepare language twice. Repeat with Mandarin. If preparation fails, keep the process running and capture the technical language, stage, module state and error code from Compatibility before retrying.
