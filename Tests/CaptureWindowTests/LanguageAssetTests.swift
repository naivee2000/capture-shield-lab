import Foundation
import Testing
import CaptureCore
@testable import CaptureShieldLab

@MainActor final class FixtureAssets: LanguageAssets {
    var statuses: [AssetState] = [.supported]
    var reads = 0, reservations = 0, requests = 0, installs = 0
    var isReserved = false
    var offersRequest = true
    var failure: NSError?
    var gate: SpeechTestGate?
    func resolve(_ language: TranscriptionLanguage) async -> Locale? { Locale(identifier: language.rawValue) }
    func reserved(_ locale: Locale) async -> Bool { isReserved }
    func reserve(_ locale: Locale) async throws -> Bool { reservations += 1; isReserved = true; return true }
    func status(_ locale: Locale) async -> AssetState {
        reads += 1
        return statuses.count > 1 ? statuses.removeFirst() : statuses[0]
    }
    func installation(_ locale: Locale) async throws -> LanguageInstall? {
        requests += 1
        guard offersRequest else { return nil }
        return { update in
            self.installs += 1
            update(.download(0.5))
            await self.gate?.wait()
            if let failure = self.failure { throw failure }
        }
    }
}

@MainActor struct LanguageAssetTests {
    @Test(arguments: [true, false])
    func installationIsConfirmedByStatusAndRepeatedPrepareSkipsDownload(request: Bool) async throws {
        let assets = FixtureAssets()
        assets.statuses = [.supported, .supported, .downloading, .installed]
        assets.offersRequest = request
        var delays = [Duration]()
        let p = LanguagePreparation(assets: assets, sleep: { delays.append($0) })
        try await p.run(.english, download: true) { _ in }
        #expect(assets.reads == 4 && assets.requests == 1)
        #expect(assets.installs == (request ? 1 : 0))
        #expect(delays == [.milliseconds(250)])
        try await p.run(.english, download: true) { _ in }
        #expect(assets.requests == 1)
    }

    @Test(arguments: [AssetState.supported, .downloading])
    func persistentStateIsBoundedAndManualRetryCanRecover(state: AssetState) async throws {
        let assets = FixtureAssets(); assets.statuses = [state]; assets.offersRequest = false
        var elapsed = Duration.zero
        let p = LanguagePreparation(assets: assets, sleep: { elapsed += $0 })
        do { try await p.run(.chinese, download: true) { _ in }; Issue.record("Unexpected ready") }
        catch { #expect(error is SpeechFailure) }
        #expect(elapsed == .seconds(10))
        #expect(assets.requests == 1)
        #expect(p.diagnostic.contains("request=none") && p.diagnostic.contains("after=\(state.rawValue)"))
        assets.statuses = [.installed]
        try await p.run(.chinese, download: true) { _ in }
        #expect(assets.requests == 1)
    }

    @Test func inspectionAndRecordChecksDoNotInstall() async throws {
        let assets = FixtureAssets(), p = LanguagePreparation(assets: assets)
        #expect(await p.inspect(.english) == .supported)
        #expect(assets.reservations == 0 && assets.requests == 0)
        do { try await p.run(.english, download: false) { _ in }; Issue.record("Unexpected ready") } catch { }
        #expect(assets.requests == 0 && assets.installs == 0)
        assets.statuses = [.unsupported]
        do { try await p.run(.english, download: true) { _ in }; Issue.record("Unexpected ready") } catch { }
        #expect(assets.requests == 0)
    }

    @Test func cancelDuringInstallIgnoresLateSuccessAndRetryStartsFresh() async throws {
        let assets = FixtureAssets(), gate = SpeechTestGate()
        assets.gate = gate
        let p = LanguagePreparation(assets: assets)
        let task = Task { try await p.run(.english, download: true) { _ in } }
        for _ in 0..<200 where !gate.entered { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.entered)
        task.cancel(); assets.statuses = [.installed]; gate.release()
        do { try await task.value; Issue.record("Cancelled install returned ready") }
        catch { #expect(error is CancellationError) }
        try await p.run(.english, download: true) { _ in }
        #expect(assets.requests == 1)
    }

    @Test func assetErrorsOnlyExposeStageDomainAndCode() async throws {
        let assets = FixtureAssets()
        assets.failure = NSError(domain: "SyntheticAsset", code: 42, userInfo: [NSLocalizedDescriptionKey:"private fixture text"])
        let p = LanguagePreparation(assets: assets)
        do { try await p.run(.english, download: true) { _ in }; Issue.record("Unexpected ready") } catch { }
        #expect(p.diagnostic.contains("stage=install") && p.diagnostic.contains("SyntheticAsset/42"))
        #expect(!p.diagnostic.contains("private fixture"))
    }
}
