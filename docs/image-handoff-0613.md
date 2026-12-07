# Crop, Return, Return (0.6.13 / build 22)

Screenshot or paste an image and drag to crop it. Return or keypad Enter confirms exactly that crop. Watch for **Image ready**, then press Return again to send using the chat's own editor. You can keep typing or manually use the website's Send button. Holding the first key or pressing it early never schedules a later send.

You can crop and confirm the next picture while the first is uploading. The app has one active handoff and one confirmed waiting crop per chat window. A further preview stays editable until there is space. Navigation cancels confirmations. A failed retake requires a successful retake or explicit **Use previous image**.

The app warms a lossless PNG in memory when a crop settles. It binds each confirmation to its chat document, crop, unique filename and one-use chooser ticket. A verified composer input can be used directly. Other layouts use the recognized attachment menu. File changes, thumbnail loads and composer mutations notify the app in an isolated WebKit content world. The website controls network upload and send availability.

After WebKit receives a file, a timeout or an unrecognized thumbnail leaves a status message in the window. Use **Images → Review prepared image** to inspect it. **Already handled** releases the wait when you have checked the chat. Retry only if the attachment is missing. A late chooser from another crop cannot receive the new file. If a file chooser never returns and subsequent requests cannot safely open, preserve the draft and resolve the outstanding chooser before retrying.

For an offline regression and timing run, use `bash scripts/test.sh --no-parallel --filter ImageHandoffTests`. The fixture checks same-size crops using their decoded pixels, submission order and actual File bytes. Timing covers 30 warm 1600×900 confirmations in a real WKWebView, with a synthetic 20 ms busy period. Report file-change, thumbnail and native-ready latency separately. For real ChatGPT acceptance use an empty chat and non-sensitive numbered images; inspect the attached crop before pressing the second Return yourself.

## Measured handoff time

On the same Apple Silicon Mac (macOS 26.6.2, build 25G83), each version confirmed 30 warm crops against the same offline page. Times below are milliseconds from confirmation. Network upload time is outside this measurement.

| Milestone | 0.6.12 median / P95 | 0.6.13 median / P95 |
| --- | ---: | ---: |
| WebKit file change | 22 / 27 | 8 / 16 |
| Thumbnail decoded by the page | 29 / 35 | 17 / 25 |
| Page enables Send | 50 / 57 | 38 / 46 |
| App releases the next Return | 175 / 183 | 44 / 50 |

The WebKit regression also submitted 20 sequences of three same-size, differently colored fixture images to the offline form. It checked the ordered pixel markers at submission. The latency test independently decoded the selected File bytes. The live website and the model's response require separate checks.

The final fixture lets WebKit render the thumbnails and uses native ImageIO to decode the exact files behind them, including the ordered files at submission. On the development Mac its P95 was 13 ms to file change and 43 ms to native readiness. The equivalent hosted measurements were 20 / 68 ms on macOS 15.8.2, 895 / 924 ms on 26.7.2 and 26 / 91 ms on 27.0.1. On the slower runner most elapsed time preceded the file-change event, with no network upload in that fixture. These measurements do not establish a fixed latency for another Mac.

## Live guest composer

On macOS 26.6.2 the live Chinese guest composer exposed separate photo, file and camera inputs. Its enabled **Add photos** action actually dispatched to the generic file input. The resulting thumbnail was a filename-labelled button next to a second button labelled **Remove file: [filename]**. Treating file input names as proof of their purpose, or looking for Remove only inside the thumbnail button, missed the actual flow.

A native test host using the production chat window and a fresh, nonpersistent ChatGPT session confirmed two 650×220 crops into the same synthetic draft. The first thumbnail decoded red, and after the second handoff the page contained red then blue. The draft survived, its editor had focus and Send was enabled both times. Approximate observed confirmation-to-ready times were 0.95 s and 0.38 s, including the observation interval. No message was sent. Account-specific layouts, network latency and the model's eventual reply require separate user verification.

The clean-clone signed application was also exercised directly on this Mac in an independent live guest session. With permission, a 1000×600 synthetic PNG was pasted from the system clipboard. A mouse drag selected the central arithmetic question and excluded its outer marker. One physical-key-equivalent Return closed the native preview. The visible composer showed the question's thumbnail, an insertion caret, an enabled Send button and the native ready status. The draft was left unsent for the user.

## Packaged application verification

The application and tests at `d1f29e4b5b70` were built from a clean GitHub clone. Both signed bundles resolved to their intended isolated installation with an arm64 macOS 15.6 deployment floor. The local full native regression and all 20 script tests passed. Live audio capture, speech-model recognition and layout export remained opt-in. The following offline packaged UI runs each included the two-Return interaction. Both native and UI deliberate-failure checks were recognized as expected. [GitHub Actions run](https://github.com/naivee2000/capture-shield-lab/actions/runs/47919518878)

| Runner OS (build) | Xcode | UI rounds | Failed / skipped |
| --- | --- | --- | --- |
| 15.8.2 (24H232) | 26.3 | 16 + 16 + 16 | 0 / 0 |
| 26.7.2 (25G332) | 26.6 | 16 + 16 + 16 | 0 / 0 |
| 27.0.1 (26A434) | 27.2 | 16 + 16 + 16 | 0 / 0 |

The first macOS 15 allocation had no runner and ran zero steps. Its standalone rerun executed all three rounds on 15.8.2. The initial macOS 27 fixture timed out while exercising its canvas-dependent image checks. The final fixture records the loaded image and verifies the underlying file pixels independently; the full macOS 27 run then passed.
