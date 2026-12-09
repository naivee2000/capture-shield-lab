import AppKit
import CaptureCore

/// Only constructed by the offline preview. Never reads applications/audio or downloads models.
@MainActor final class PreviewAudioCapture: AudioCaptureProviding {
    var failed: ((Int) -> Void)?
    func sources() async throws -> [AudioSource] {
        var sources = [AudioSource(bundleID: "synthetic.offline.audio", name: "Synthetic audio (no capture)", pid: -1),
         AudioSource(bundleID: "synthetic.second", name: "Second synthetic source", pid: -2, outputActive: true),
         AudioSource(bundleID: "synthetic.unlisted", name: "Unlisted 电话", pid: -3),
         AudioSource(bundleID: "com.microsoft.teams2", name: "Fixture Teams", pid: -4),
         AudioSource(bundleID: "us.zoom.xos", name: "Fixture Zoom", pid: -5),
         AudioSource(bundleID: "com.google.Chrome", name: "Fixture Chrome", pid: -6),
         AudioSource(bundleID: "com.apple.Safari", name: "Fixture Safari", pid: -7),
         AudioSource(bundleID: "com.electron.lark", name: "Fixture Lark", pid: -8)]
        // The packaged UI test quits only its own signed focus helper. Use its
        // actual PID for the workspace notification; its audio is still synthetic.
        if ProcessInfo.processInfo.environment["CAPTURESHIELD_UI_SOURCE_EXIT"] == "1",
           let id = Bundle.main.bundleIdentifier, id.hasPrefix("dev.naivee2000.captureshield.uitest."), id.hasSuffix(".lab") {
            let helper = String(id.dropLast(4)) + ".focus"
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: helper).first {
                sources.append(AudioSource(bundleID: helper, name: "QA meeting source", pid: app.processIdentifier))
            }
        }
        return sources
    }
    func start(source: AudioSource) async throws { try Task.checkCancellation() }
    func stop() async -> AudioCaptureStop { .init(samples: [Float](repeating: 0.2, count: 1600), terminationConfirmed: true, failure: nil) }
}

@MainActor final class PreviewSpeechBackend: SpeechTranscriptionBackend {
    private let assets: (any SpeechTranscriptionBackend)?
    var name: String { assets?.name ?? "Offline UI fixture — no speech recognition" }
    var assetDiagnostic: String { assets?.assetDiagnostic ?? "" }
    private var failure: Bool
    init(failure: Bool, assets: (any SpeechTranscriptionBackend)? = nil) {
        self.failure = failure; self.assets = assets
    }
    func inspect(_ language: TranscriptionLanguage) async -> String { await assets?.inspect(language) ?? "ready" }
    func prepare(_ language: TranscriptionLanguage, download: Bool, progress: @escaping @MainActor (LanguageProgress) -> Void) async throws {
        if let assets { try await assets.prepare(language, download: download, progress: progress); return }
        try Task.checkCancellation(); progress(.ready)
    }
    func transcribe(_ samples: [Float], language: TranscriptionLanguage,
                    partial: @escaping @MainActor (String) -> Void) async throws -> String {
        partial("Synthetic transcript 中文")
        try await Task.sleep(for: .seconds(2))
        if failure { failure = false; throw SpeechFailure(stage: .recognition, code: 900, message: "Synthetic recognition failure. No audio was captured.") }
        return "Synthetic transcript 中文"
    }
    func cancel() async {}
}
