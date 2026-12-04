import Foundation

/// Ranking changes presentation only. Every entry originates in the latest
/// capturable-app snapshot, including matches found through a product alias.
struct AudioSourceCatalog {
    private struct Product {
        let ids: [String]
        let aliases: [String]
        init(_ ids: [String], _ aliases: [String]) {
            self.ids = ids.map { $0.lowercased() }; self.aliases = aliases
        }
    }
    private static let products = [
        Product(["com.microsoft.teams2", "com.microsoft.teams"], ["Microsoft Teams", "Teams"]),
        Product(["us.zoom.xos"], ["Zoom Workplace", "Zoom", "Zoom.us"]),
        Product(["com.google.Chrome"], ["Google Chrome", "Chrome", "Google Meet"]),
        Product(["com.apple.Safari"], ["Safari", "Google Meet"]),
        Product(["com.microsoft.edgemac"], ["Microsoft Edge", "Edge", "Google Meet"]),
        Product(["org.mozilla.firefox"], ["Firefox", "Google Meet"]),
        Product(["Cisco-Systems.Spark", "com.cisco.webexmeetingsapp"], ["Cisco Webex", "Webex Meetings"]),
        Product(["com.tencent.meeting", "com.tencent.voovmeeting"], ["腾讯会议", "騰訊會議", "Tencent Meeting", "VooV Meeting"]),
        Product(["com.apple.FaceTime"], ["FaceTime", "FaceTime 通话"]),
        Product(["com.tinyspeck.slackmacgap"], ["Slack"]),
        Product(["com.electron.lark", "com.bytedance.macos.feishu", "com.bytedance.macos.lark"], ["飞书", "飛書", "Feishu", "Lark"]),
        Product(["com.tencent.WeWorkMac"], ["企业微信", "企業微信", "WeCom", "WeChat Work"]),
        Product(["com.alibaba.DingTalkMac"], ["钉钉", "釘釘", "DingTalk"]),
        Product(["com.ringcentral.glip", "com.ringcentral.ringcentral"], ["RingCentral"]),
        Product(["com.hnc.Discord"], ["Discord"]),
        Product(["com.tencent.xinWeChat"], ["微信", "WeChat"]),
        Product(["net.whatsapp.WhatsApp", "WhatsApp"], ["WhatsApp"])
    ]

    let apps: [AudioSource]
    private let duplicateNames: Set<String>
    init(_ sources: [AudioSource] = []) {
        var seen = Set<pid_t>()
        apps = sources.filter { seen.insert($0.pid).inserted }.sorted(by: Self.alphabetical)
        duplicateNames = Set(Dictionary(grouping: apps, by: { $0.name.lowercased() }).filter { $0.value.count > 1 }.keys)
    }
    private static func alphabetical(_ a: AudioSource, _ b: AudioSource) -> Bool {
        let order = a.name.localizedStandardCompare(b.name)
        return order == .orderedSame ? a.pid < b.pid : order == .orderedAscending
    }
    private static func product(_ app: AudioSource) -> Int? {
        // Translated display names may change. Names and aliases are search
        // terms only; they never establish a process owner or a capture target.
        products.firstIndex { $0.ids.contains(app.bundleID.lowercased()) }
    }
    func title(_ app: AudioSource) -> String {
        duplicateNames.contains(app.name.lowercased()) ? "\(app.name) (PID \(app.pid))" : app.name
    }
    func search(_ query: String) -> [AudioSource] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return apps }
        return apps.filter { app in
            let aliases = Self.product(app).map { Self.products[$0].aliases } ?? []
            return ([title(app)] + aliases).contains { $0.localizedStandardContains(term) }
        }
    }
    func shortlist(selected: AudioSource?, favorites: [String]) -> [AudioSource] {
        func rank(_ app: AudioSource) -> (Int, Int)? {
            if app.sameInstance(as: selected) { return (0, 0) }
            if let index = favorites.firstIndex(of: app.bundleID) { return (1, index) }
            if app.outputActive { return (2, 0) }
            return Self.product(app).map { (3, $0) }
        }
        let ranked = apps.compactMap { app in rank(app).map { (app, $0) } }
        return ranked.sorted { a, b in
            a.1 == b.1 ? Self.alphabetical(a.0, b.0) : a.1 < b.1
        }.prefix(6).map { $0.0 }
    }
    func detail(_ app: AudioSource, selected: AudioSource?, favorites: [String]) -> String {
        if app.sameInstance(as: selected) { return "Selected" }
        if favorites.contains(app.bundleID) { return "Favorite" }
        return app.outputActive ? "Output active" : ""
    }
}

extension AudioSource {
    func sameInstance(as other: AudioSource?) -> Bool { pid == other?.pid && bundleID == other?.bundleID }
}
