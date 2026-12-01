import Foundation
import CaptureCore
import Speech

enum AssetState: String, Sendable {
    case unsupported, supported, downloading, installed, unknown
    var readiness: String {
        switch self {
        case .installed: "ready"
        case .supported: "needs preparation"
        case .downloading: "downloading"
        case .unsupported: "unsupported"
        case .unknown: "unavailable"
        }
    }
}

enum LanguageProgress: Equatable {
    case checking, reserving, requesting, download(Double?), verifying, ready
    var text: String {
        switch self {
        case .checking: return "Checking language assets…"
        case .reserving: return "Reserving the selected language…"
        case .requesting: return "Requesting language assets…"
        case let .download(value):
            if let value, value.isFinite { return "Downloading language assets: \(Int(min(1, max(0, value)) * 100))%" }
            return "Downloading language assets…"
        case .verifying: return "Verifying installed language assets…"
        case .ready: return "On-device language is ready."
        }
    }
}
typealias LanguageInstall = @MainActor (@escaping @MainActor (LanguageProgress) -> Void) async throws -> Void

@MainActor protocol LanguageAssets {
    func resolve(_ language: TranscriptionLanguage) async -> Locale?
    func reserved(_ locale: Locale) async -> Bool
    func reserve(_ locale: Locale) async throws -> Bool
    func status(_ locale: Locale) async -> AssetState
    func installation(_ locale: Locale) async throws -> LanguageInstall?
}

@available(macOS 26, *)
@MainActor final class AppleLanguageAssets: LanguageAssets {
    private var modules: [Locale: SpeechTranscriber] = [:]
    private func module(_ locale: Locale) -> SpeechTranscriber {
        if let existing = modules[locale] { return existing }
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        modules[locale] = module
        return module
    }
    func resolve(_ language: TranscriptionLanguage) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language.rawValue))
    }
    func reserved(_ locale: Locale) async -> Bool {
        for candidate in await AssetInventory.reservedLocales {
            if candidate == locale { return true }
            if await SpeechTranscriber.supportedLocale(equivalentTo: candidate) == locale { return true }
        }
        return false
    }
    func reserve(_ locale: Locale) async throws -> Bool { try await AssetInventory.reserve(locale: locale) }
    func status(_ locale: Locale) async -> AssetState {
        switch await AssetInventory.status(forModules: [module(locale)]) {
        case .unsupported: .unsupported
        case .supported: .supported
        case .downloading: .downloading
        case .installed: .installed
        @unknown default: .unknown
        }
    }
    func installation(_ locale: Locale) async throws -> LanguageInstall? {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module(locale)]) else { return nil }
        return { update in
            let progress = request.progress
            let monitor = Task { @MainActor in
                while !Task.isCancelled {
                    update(.download(progress.isIndeterminate ? nil : progress.fractionCompleted))
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
            }
            defer { monitor.cancel() }
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await request.downloadAndInstall()
            } onCancel: {
                if progress.isCancellable { progress.cancel() }
            }
        }
    }
}

@MainActor final class LanguagePreparation {
    private let assets: any LanguageAssets
    private let sleep: (Duration) async throws -> Void
    private(set) var diagnostic = "Assets: not checked"
    init(assets: any LanguageAssets, sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.assets = assets; self.sleep = sleep
    }
    func inspect(_ language: TranscriptionLanguage) async -> AssetState {
        guard let locale = await assets.resolve(language) else { return .unsupported }
        return await assets.status(locale)
    }

    /// Apple can keep a system-managed installation alive after the caller
    /// cancels. Stop observing it immediately; a manual retry reads inventory.
    private func awaitInstall(_ install: @escaping LanguageInstall,
                              update: @escaping @MainActor (LanguageProgress) -> Void) async throws {
        let (stream, result) = AsyncThrowingStream<Void, any Error>.makeStream()
        var observing = true
        let worker = Task {
            do {
                try Task.checkCancellation()
                try await install { if observing { update($0) } }
                result.finish()
            } catch { result.finish(throwing: error) }
        }
        defer { observing = false; worker.cancel() }
        for try await _ in stream {}
        try Task.checkCancellation()
    }

    /// Only the read-only post-install observation is bounded. A slow Apple
    /// status call can retire after the deadline without updating a later attempt.
    private func verifiedState(_ locale: Locale, previous: AssetState) async throws -> AssetState {
        let (stream, events) = AsyncThrowingStream<AssetState, any Error>.makeStream()
        let reader = Task { [assets, sleep] in
            do {
                var remaining: Duration = .seconds(10)
                var interval: Duration = .milliseconds(250)
                while true {
                    try Task.checkCancellation()
                    let state = await assets.status(locale)
                    try Task.checkCancellation()
                    events.yield(state)
                    guard state == .supported || state == .downloading, remaining > .zero else { break }
                    let delay = min(remaining, interval)
                    try await sleep(delay)
                    remaining -= delay
                    interval = min(.seconds(2), interval * 2)
                }
                events.finish()
            } catch { events.finish(throwing: error) }
        }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(10)); events.finish() } catch {}
        }
        defer { reader.cancel(); deadline.cancel() }
        var latest = previous
        for try await sample in stream { latest = sample }
        try Task.checkCancellation()
        return latest
    }

    func run(_ language: TranscriptionLanguage, download: Bool, update: @escaping @MainActor (LanguageProgress) -> Void) async throws {
        let start = ContinuousClock.now
        var stage = "resolve", resolved = "unknown", before = "unknown", after = "unknown"
        var reservedBefore = "unknown", afterReserve = "not checked"
        var reservation = "unknown", request = "not requested", result = "not started", errorID = "none"
        func snapshot() {
            let duration = start.duration(to: .now).components
            let ms = duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000
            diagnostic = "Assets: language=\(language.rawValue) locale=\(resolved) reservedBefore=\(reservedBefore) reserved=\(reservation) before=\(before) afterReserve=\(afterReserve) after=\(after) request=\(request) install=\(result) stage=\(stage) elapsedMs=\(ms) error=\(errorID)"
        }
        func fail(_ code: Int, _ message: String) -> SpeechFailure {
            let state = AssetState(rawValue: after)
            return SpeechFailure(stage: .model, code: code, message: message,
                                 languageReadiness: state == .installed ? nil : state?.readiness)
        }
        defer {
            if stage == "cancelled" && result == "in progress" { result = "observation cancelled" }
            snapshot()
        }
        do {
            update(.checking); snapshot()
            guard let locale = await assets.resolve(language) else { throw fail(1, "On-device transcription is unavailable for this language.") }
            resolved = locale.identifier
            try Task.checkCancellation()
            stage = "status"
            var state = await assets.status(locale)
            before = state.rawValue; after = before
            try Task.checkCancellation()
            reservation = await assets.reserved(locale) ? "yes" : "no"
            reservedBefore = reservation
            try Task.checkCancellation()
            guard state != .unsupported && state != .unknown else { throw fail(1, "This language configuration is unavailable on this Mac.") }
            if reservation == "no" {
                stage = "reserve"; snapshot(); update(.reserving)
                _ = try await assets.reserve(locale)
                try Task.checkCancellation()
                reservation = await assets.reserved(locale) ? "yes" : "no"
                state = await assets.status(locale); after = state.rawValue
                afterReserve = after
            }
            try Task.checkCancellation()
            if state != .installed {
                guard state == .supported || state == .downloading else { throw fail(1, "This language configuration is unavailable on this Mac.") }
                guard download else {
                    throw fail(2, state == .downloading ? "Language assets are downloading. Check again with Prepare language." : "Language model is not installed. Click Prepare language before recording.")
                }
                stage = "request"; update(.requesting); snapshot()
                let install = try await assets.installation(locale)
                try Task.checkCancellation()
                request = install == nil ? "none" : "obtained"
                if let install {
                    stage = "install"; result = "in progress"; snapshot(); update(.download(nil))
                    try await awaitInstall(install, update: update); result = "completed"
                }
                try Task.checkCancellation()
                stage = "verify"; snapshot(); update(.verifying)
                state = try await verifiedState(locale, previous: state); after = state.rawValue
                switch state {
                case .installed: break
                case .downloading: throw fail(5, "Apple still reports a download in progress. Let it finish, then click Prepare language again.")
                case .supported:
                    throw fail(5, request == "none"
                        ? "Apple returned no installation request and the module still needs assets. Check Compatibility, then retry Prepare language."
                        : "Installation returned, but Apple still reports the module needs assets. Check Compatibility, then retry Prepare language.")
                case .unsupported, .unknown: throw fail(1, "The selected transcription configuration is unavailable. Check Compatibility for its final status.")
                }
            }
            try Task.checkCancellation()
            stage = "ready"; update(.ready)
        } catch is CancellationError {
            stage = "cancelled"; throw CancellationError()
        } catch {
            if Task.isCancelled { stage = "cancelled"; throw CancellationError() }
            if let failure = error as? SpeechFailure { errorID = "CaptureShield/\(failure.code)"; throw failure }
            let ns = error as NSError
            errorID = "\(ns.domain)/\(ns.code)"
            if stage == "install" { result = "failed" }
            throw fail(ns.code, "Language asset \(stage) failed (\(errorID)). Check the connection and available storage, then retry Prepare language.")
        }
    }
}
