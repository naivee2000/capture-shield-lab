# Audio sources in build 21

Transcription → Audio settings → Audio source opens a snapshot of running ScreenCaptureKit applications. Only an explicit source choice changes the target. To record, press Record or Cmd-Shift-R. If the chosen process exits, pick again. On a new launch the saved bundle identifier is restored only if it matches one running process.

The first six eligible instances are ranked by current selection, favorites in the order starred, active output streams by name, then product priority. The built-in order is Teams, Zoom, Chrome, Safari, Edge, Firefox, Webex, Tencent/VooV Meeting, FaceTime, Slack, Feishu/Lark, WeCom, DingTalk, RingCentral, Discord, WeChat and WhatsApp. Unsupported editions or differently named clients remain searchable by their running app name. Meet uses the browser playing the meeting, which may also play other tabs.

**All apps…** lets you search and star an application even while it is silent. Stars persist locally per bundle. Use the arrow keys to highlight a row and Return to select it. Escape leaves the previous source selected. Normal opens a native recommendations menu. Legacy uses a scrollable list inside the window with at most four rows of height and a separate All apps button. The search and stars appear inside the window in both modes.

Discovery reads Core Audio output-stream state when the list opens or is explicitly refreshed. An active stream can carry silence. A helper is attributed to an application only when its process ancestry and enclosing application bundle agree. Unavailable or ambiguous activity information adds no priority. Capture uses the selected ScreenCaptureKit instance and rechecks that identity at start. No microphone or system mix is requested. [Apple Core Audio process state](https://developer.apple.com/documentation/coreaudio/audiohardwareprocess/isrunningoutput)

## Reproduce the checks

- Run `bash scripts/test.sh --no-parallel` and `python3 -B -m unittest discover -s Tests/ScriptTests`. Use `bash scripts/test-ui.sh` on a clean desktop with full Xcode for three packaged UI rounds. The offline preview uses fictitious sources and never probes system audio.
- On a Mac with an audio output device and an authorized test host, run `python3 -B scripts/test-audio-isolation.py`. It launches two disposable signed apps, selects the first while silent, then plays 440 Hz and 880 Hz simultaneously. The production audio service captures each selected app in turn. Both captures must contain their own tone at more than 20 times the other tone's amplitude. PCM stays in memory. Denial, missing sources, silence or an unavailable output cannot pass. The fixture apps quit after the test and have a 45-second safety timeout.
- On the target Mac, also repeat with headphones and with audio playing in the meeting browser. Check the chosen client still works after a quiet start and its exit leaves recording stopped. During three full-display shares, observe the shortlist, scrolling, refresh, search, a star change and confirmation on an independent receiver. Use Normal as a visible control, and verify other windows keep updating. Record the actual OS, client and receiver versions. Native menu counts, fixture tones and UI passes each cover different behavior.

## Development device results

On an Apple Silicon Mac running macOS 26.6.2 (25G83), Swift 6.2.4 and SDK 26.2, the clean checkout of `c203fb334369` built and signed both apps as 0.6.12/build 21, with the 15.6 deployment floor. Launch Services resolved each bundle to its exact installed QA path under the user cache. A preliminary install directly in a temporary directory failed that registration check. The project’s normal app cache path worked.

- **Native and script regression — pass.** 165 native tests passed. Three opt-in fixtures were skipped in the ordinary suite. The two-tone fixture was then run separately. All 20 script tests passed.
- **Two simultaneous players — pass.** A silent target was selected before starting two generated tones. The real capture service measured each target separately, with both players active and a target-to-other amplitude ratio above 20 in both recordings. Both apps appeared output-active. After the selected player quit, attempting to record that same instance returned a source error with the other player still running. The output device was the built-in speaker.
- **Browser helper — pass for the observed configuration.** Chrome 158.0.8127.108 played a generated tone from a local file in an isolated profile. The selected browser instance received the output-active flag through verified helper ancestry. This check queried activity metadata only.
- **Headphones, physical Pinyin and independent meeting receiver — not tested.** The development desktop was locked during packaged pointer/keyboard checks and had Command Line Tools only. Its native AppKit geometry checks passed at both window sizes. The hosted desktop results below cover packaged interaction.

## Packaged UI compatibility

[Final CI run 47415541462](https://github.com/naivee2000/capture-shield-lab/actions/runs/47415541462) used clean Apple Silicon checkouts of `c203fb334369`. All 144 packaged UI executions passed, with zero skipped. Each host also built, signed and registered both applications and ran the native and script regressions.

| Actual macOS | Toolchain | Packaged UI rounds | Deliberately wrong UI expectation |
|---|---|---|---|
| 15.8.2 (24H232) | Xcode 26.3 | 16/16 × 3 | Expected failure observed |
| 26.7.2 (25G332) | Xcode 26.6 | 16/16 × 3 | Expected failure observed |
| 27.0.1 (26A434) | Xcode 27.2 | 16/16 × 3 | Expected failure observed |

The [initial run](https://github.com/naivee2000/capture-shield-lab/actions/runs/47411226326) reported 13/16 on both macOS 15 and 27. The acceptance checks were revised to drive the sixth recommendation with real keys, check the fixed footer, confirm the restored favorite by selecting it and bring the composition control into the web viewport before clicking. Native tests also verify the clipped four-row viewport and the last row scrolling into view. The initial macOS 26 job acquired no runner. The final three-host run supersedes those results for this release.
