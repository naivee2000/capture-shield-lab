# Language preparation after audio-source changes

Investigation date: 2026-12-01. Application source: `ca99aa3e97e23988a0c9b5f2649019eeb03b2288`, version 0.6.9/build 18. Observed host: Apple Silicon, macOS 26.6.2 (25G83), Command Line Tools Swift 6.4 / SDK 27.0.

## Report and observed reproduction

The user reported trouble with Prepare language when switching audio sources. The running application had Microsoft Teams selected and English as the transcription language. The source-switch sequence itself was not reproduced during this investigation.

1. The application's initial status was `Language model is not installed. Click Prepare language to download it before recording.`
2. Clicking Prepare language returned `Apple's language assets are not ready after preparation. No audio was recorded. Try Prepare language again later.` The error reproduced in the running app.
3. A separate temporary Swift diagnostic queried Apple's public Speech APIs. `SpeechTranscriber.isAvailable` was true. `installedLocales` listed English and Chinese locales, while `AssetInventory.status(forModules:)` returned `supported` for the equivalent `en_US` and `zh_CN` transcription modules. These calls came from a separate process and do not establish the app's own reservations or prove that its required module configuration was ready.
4. A second separate diagnostic used the English module and the same public preparation sequence. `reserve(locale:)` returned true. Status was then `installed`. An installation request was returned, `downloadAndInstall()` completed with progress 1.0, and status was still `installed` immediately afterward and two seconds later. This does not establish that a new model download occurred.
5. Clicking Prepare language again in the still-running application continued to produce its assets-not-ready error.
6. After a normal quit and relaunch of the same signed application, clicking Prepare language displayed `On-device language is ready. Click Record when ready.` No source selection was required for this successful language preparation.

The recovery included both separate-process preparation and an app restart. Their individual effects were not isolated. The precise underlying cause remains unconfirmed. A stale process/module state is a hypothesis, not an established diagnosis.

## Relevant source behavior

- `SpeechCoordinator.selectionChanged()` is shared by the audio-source and language pickers. It unconditionally resets the single diagnostic `capability` string to `not checked`, even when only the audio source changed. This can misleadingly suggest that language readiness depends on the selected source.
- `SpeechCoordinator.prepareLanguage()` calls the backend with the selected language and `download: true`. It does not pass an audio source.
- `ModernSpeechBackend.prepare()` caches a `SpeechTranscriber` for the selected language, reserves its equivalent locale, checks module status, obtains and awaits an installation request if needed, and then immediately checks for `installed`.
- A remaining non-installed status produces custom model error code 5. Its message does not expose the actual status before/after installation or whether an installation request was available.
- Successful preparation in one process does not currently cause the already-running app to recover in the observed scenario.

## Requested development investigation

Reproduce source-only changes separately from language changes. Inspect the app's actual locale, reservation and module-status sequence, whether the cached transcriber affects retries, installation-request availability, completion and cancellation, and app restart behavior. Preserve distinctions between installed locale listings, per-configuration readiness and per-app reservations. Avoid assuming that all of these observations refer to the same identity or module configuration.

Keep readiness associated with the language/backend configuration. A source-only change should preserve an accurate readiness indication, while Record should still check readiness before capture. Provide bounded, cancellable preparation and explicit status/error guidance for downloading, unsupported, installation failure and delayed readiness. Do not label a model ready without the required successful check or introduce an unverified fixed delay as a repair.

Add meaningful regression coverage for source changes after successful preparation, actual language changes, repeated preparation, installation completion with a non-installed result, cancellation and subsequent recovery. Use a fake asset-inventory seam for deterministic tests and separately validate the real signed app on the affected Mac. Preserve drafts, attachments and retained transcripts. Preparation must not start audio capture or send a message.

Follow the existing deployment floor and public Speech API availability guards. Never automatically erase language assets, reset permissions, clear website/login data or silently switch recognition engines to work around this report.

## Validation boundary

This investigation exercised the existing application's preparation controls and separate public-API diagnostics. It did not change application source or run new automated tests. Real audio capture, English/Mandarin recognition and switching sources during recording were not tested. Temporary diagnostic sources and executables were removed. No chat contents, audio, credentials or raw UI captures are included here.

Official API references: [AssetInventory](https://developer.apple.com/documentation/speech/assetinventory), [installation requests](https://developer.apple.com/documentation/speech/assetinventory/assetinstallationrequest(supporting:)), [asset status](https://developer.apple.com/documentation/speech/assetinventory/status).
