# Crop, Return, Return (0.6.13 / build 22)

Screenshot or paste an image and drag to crop it. Return or keypad Enter confirms exactly that crop. Watch for **Image ready**, then press Return again to send using the chat's own editor. You can keep typing or manually use the website's Send button. Holding the first key or pressing it early never schedules a later send.

You can crop and confirm the next picture while the first is uploading. The app has one active handoff and one confirmed waiting crop per chat window. A further preview stays editable until there is space. Navigation cancels confirmations. A failed retake requires a successful retake or explicit **Use previous image**.

The app warms a lossless PNG in memory when a crop settles. It binds each confirmation to its chat document, crop, unique filename and one-use chooser ticket. A verified composer input can be used directly. Other layouts use the recognized attachment menu. File changes, thumbnail loads and composer mutations notify the app in an isolated WebKit content world. The website controls network upload and send availability.

After WebKit receives a file, a timeout or an unrecognized thumbnail leaves a status message in the window. Use **Images → Review prepared image** to inspect it. **Already handled** releases the wait when you have checked the chat. Retry only if the attachment is missing. A late chooser from another crop cannot receive the new file. If a file chooser never returns and subsequent requests cannot safely open, preserve the draft and resolve the outstanding chooser before retrying.

For an offline regression and timing run, use `bash scripts/test.sh --no-parallel --filter ImageHandoffTests`. The fixture checks same-size crops using their decoded pixels, submission order and actual File bytes. Timing covers 30 warm 1600×900 confirmations in a real WKWebView, with a synthetic 20 ms busy period. Report file-change, thumbnail and native-ready latency separately. For real ChatGPT acceptance use an empty chat and non-sensitive numbered images; inspect the attached crop before pressing the second Return yourself.
