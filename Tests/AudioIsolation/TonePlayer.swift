import AppKit
import AVFoundation

// Runs only inside one of the two disposable QA bundles. Both emit a faint,
// distinct sine wave and expire even if their parent test is interrupted.
@main @MainActor enum TonePlayer {
    static func main() throws {
        guard let info = Bundle.main.infoDictionary, let frequency = info["ToneFrequency"] as? Double,
              let id = Bundle.main.bundleIdentifier, id.hasPrefix("dev.naivee2000.captureshield.tone.") else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 60, y: 80, width: 180, height: 44),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Synthetic audio fixture"; window.orderBack(nil)
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let rate = 48_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { samples[i] = 0.025 * Float(sin(2 * .pi * frequency * Double(i) / rate)) }
        engine.attach(player); engine.connect(player, to: engine.mainMixerNode, format: format)
        // Start playback only after the test has selected a silent fixture.
        let marker = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("play")
        // Scheduling a looping buffer completes synchronously. Waiting for its
        // playback completion here would prevent the player from starting.
        let play: @MainActor () throws -> Void = {
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
        }
        Task { @MainActor in
            while !FileManager.default.fileExists(atPath: marker.path) { try await Task.sleep(for: .milliseconds(100)) }
            do { try play() } catch { app.terminate(nil) }
        }
        Task { @MainActor in
            try await Task.sleep(for: .seconds(45))
            app.terminate(nil)
        }
        withExtendedLifetime((window, engine, player)) { app.run() }
    }
}
