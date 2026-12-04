import AppKit
import CoreAudio
import Darwin

/// A point-in-time metadata query. Never opens a stream or samples audio.
enum AudioOutputActivity {
    static func activeSources(in sources: [AudioSource]) -> Set<pid_t> {
        guard let processes = try? AudioHardwareSystem.shared.processes else { return [] }
        var active = Set<pid_t>()
        for process in processes {
            guard (try? process.isRunningOutput) == true, let pid = try? process.pid else { continue }
            if let owner = ownerPID(for: pid, sources: sources, executable: executableURL, parent: parentPID, root: { source in
                guard let app = NSRunningApplication(processIdentifier: source.pid), app.bundleIdentifier == source.bundleID else { return nil }
                return app.bundleURL?.resolvingSymlinksInPath()
            }) { active.insert(owner) }
        }
        return active
    }
    static func ownerPID(for pid: pid_t, sources: [AudioSource], executable: (pid_t) -> URL?,
                         parent: (pid_t) -> pid_t, root: (AudioSource) -> URL?) -> pid_t? {
        if sources.contains(where: { $0.pid == pid }) { return pid }
        guard let path = executable(pid) else { return nil }
        var ancestor = pid
        for _ in 0..<16 {
            let next = parent(ancestor)
            guard next > 1, next != ancestor else { break }
            if let source = sources.first(where: { $0.pid == next }), let bundle = root(source),
               path.path.hasPrefix(bundle.path + "/Contents/") { return next }
            ancestor = next
        }
        return nil
    }
    private static func executableURL(for pid: pid_t) -> URL? {
        var bytes = [CChar](repeating: 0, count: 4096)
        let size = bytes.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard size > 0 else { return nil }
        return URL(fileURLWithPath: String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)).resolvingSymlinksInPath()
    }
    private static func parentPID(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return pid_t(info.pbi_ppid)
    }
}
