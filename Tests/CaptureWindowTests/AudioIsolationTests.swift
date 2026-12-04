import AppKit
import Testing
import CoreGraphics
@testable import CaptureShieldLab

@MainActor struct AudioIsolationTests {
    private struct FixtureError: Error { let stage: String }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CAPTURESHIELD_TONE_FIXTURES"] != nil))
    func selectedAppOnlyWithTwoSimultaneousTones() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["CAPTURESHIELD_TONE_FIXTURES"])
        guard CGPreflightScreenCaptureAccess() else { throw FixtureError(stage: "screen/system audio permission unavailable") }
        let dir = URL(fileURLWithPath: path)
        let defaults = UserDefaults(suiteName: "dev.naivee2000.captureshield.tone." + UUID().uuidString)!
        let service = AudioCaptureService(defaults: defaults)
        var players: [NSRunningApplication] = []
        defer { for app in players where !app.isTerminated { app.terminate() } }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        for name in ["First", "Second"] {
            let url = dir.appendingPathComponent(name + ".app")
            let id = try #require(Bundle(url: url)?.bundleIdentifier)
            guard id.hasPrefix("dev.naivee2000.captureshield.tone."),
                  NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
                throw FixtureError(stage: "foreign or already running fixture")
            }
            let player = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            guard player.bundleURL?.standardizedFileURL == url.standardizedFileURL else { throw FixtureError(stage: "wrong fixture path") }
            players.append(player)
        }
        var targets: [AudioSource] = []
        for _ in 0..<20 {
            let sources = try await service.sources()
            targets = players.compactMap { app in sources.first { $0.pid == app.processIdentifier && $0.bundleID == app.bundleIdentifier } }
            if targets.count == 2 { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        try #require(targets.count == 2)
        try await service.start(source: targets[0])
        do {
            try Data().write(to: dir.appendingPathComponent("play"))
            try await Task.sleep(for: .seconds(2))
        } catch { _ = await service.stop(); throw error }
        let first = await service.stop()
        try #require(first.terminationConfirmed)
        let fresh = try await service.sources()
        #expect(targets.allSatisfy { target in fresh.contains { $0.sameInstance(as: target) && $0.outputActive } })
        try await service.start(source: targets[1])
        try? await Task.sleep(for: .seconds(2))
        let second = await service.stop()
        try #require(second.terminationConfirmed)
        for (clip, expected, other) in [(first.samples, 440.0, 880.0), (second.samples, 880.0, 440.0)] {
            try #require(clip.count >= 8_000)
            let tone = magnitude(clip, at: expected), interference = magnitude(clip, at: other)
            #expect(tone > 0.0005)
            #expect(tone > 20 * interference)
        }
        players[0].terminate()
        for _ in 0..<30 where !players[0].isTerminated { try await Task.sleep(for: .milliseconds(100)) }
        try #require(players[0].isTerminated)
        do {
            try await service.start(source: targets[0])
            _ = await service.stop()
            Issue.record("The vanished source must not start capture of the remaining player.")
        } catch let error as SpeechFailure {
            #expect(error.stage == .source)
        }
    }
    private func magnitude(_ samples: [Float], at frequency: Double) -> Double {
        // Fixed trailing window ignores the silent startup and never writes audio.
        let slice = samples.suffix(8_000)
        var real = 0.0, imaginary = 0.0
        for (i, value) in slice.enumerated() {
            let phase = 2 * Double.pi * frequency * Double(i) / 16_000
            real += Double(value) * cos(phase); imaginary += Double(value) * sin(phase)
        }
        return hypot(real, imaginary) / Double(slice.count)
    }
}
