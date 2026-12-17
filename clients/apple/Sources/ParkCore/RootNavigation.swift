import Foundation

public enum RootID: String, Codable, CaseIterable, Identifiable, Sendable {
    case home, discover, library, downloads, me, search, sites, siteRank, charts, browser, history, later
    public var id: String { rawValue }

    public var label: (title: String, icon: String) {
        switch self {
        case .home: return ("首页", "house")
        case .discover: return ("发现", "safari")
        case .library: return ("资源库", "books.vertical")
        case .downloads: return ("下载", "arrow.down.circle")
        case .me: return ("我的", "person.crop.circle")
        case .search: return ("搜索", "magnifyingglass")
        case .sites: return ("全部站点", "globe")
        case .siteRank: return ("网站排行", "chart.bar")
        case .charts: return ("作品排行", "list.number")
        case .browser: return ("浏览器", "network")
        case .history: return ("浏览历史", "clock")
        case .later: return ("稍后看", "bookmark")
        }
    }

    public var personal: Bool { self == .history || self == .siteRank || self == .later }
    public static func legacy(_ number: Int) -> Self? {
        switch number {
        case 0: return .home
        case 1: return .library
        case 2: return .downloads
        case 3: return .me
        default: return nil
        }
    }
}

public struct RootLayout: Codable, Equatable, Sendable {
    public static let key = "park.roots.v1"
    public static let standard = RootLayout()
    public var roots: [RootID]
    public var start: RootID
    private var version = 1

    public init(_ roots: [RootID] = [.home,.discover,.library,.downloads,.me], start: RootID = .home) {
        self.roots = roots
        self.start = start
    }

    public var valid: Bool {
        version == 1 && (3...5).contains(roots.count) && Set(roots).count == roots.count && roots.contains(start)
    }

    public static func read(_ data: Data) -> Self {
        guard let value = try? JSONDecoder().decode(Self.self, from: data), value.valid else { return .standard }
        return value
    }

    public mutating func replace(_ old:RootID, with new:RootID) {
        guard let index=roots.firstIndex(of:old), !roots.contains(new) else { return }
        roots[index]=new
        if start == old { start=new }
    }

    public mutating func hide(_ root:RootID) {
        guard roots.count > 3, roots.contains(root) else { return }
        roots.removeAll { $0 == root }
        if start == root { start=roots[0] }
    }

    public mutating func add(_ root:RootID) {
        guard roots.count < 5, !roots.contains(root) else { return }
        roots.append(root)
    }

    public func save(in defaults:UserDefaults = .standard) throws {
        let data=try encoded()
        defaults.set(data,forKey:Self.key)
        guard defaults.data(forKey:Self.key) == data else { throw CocoaError(.fileWriteUnknown) }
    }

    public func encoded() throws -> Data {
        guard valid else { throw CocoaError(.coderInvalidValue) }
        return try JSONEncoder().encode(self)
    }

    // All functions includes hidden tabs. Never derive it from the displayed order.
    public func directory(privateMode: Bool) -> [RootID] {
        RootID.allCases.filter { !privateMode || !$0.personal }
    }

    public func visible(privateMode: Bool) -> [RootID] {
        guard privateMode else { return roots }
        var safe = roots.filter { !$0.personal }
        for root in Self.standard.roots where safe.count < roots.count && !safe.contains(root) { safe.append(root) }
        return safe
    }

    public func resolve(_ selected: RootID?, privateMode: Bool) -> RootID {
        let choices = visible(privateMode: privateMode)
        if let selected, choices.contains(selected) { return selected }
        if choices.contains(start) { return start }
        return choices.first ?? .home
    }

    public func initial(scene: String, legacy: Int, privateMode: Bool) -> RootID {
        let candidate = scene.isEmpty ? RootID.legacy(legacy) : RootID(rawValue: scene)
        return resolve(candidate, privateMode: privateMode)
    }

    public enum NoticeTarget { case library, temporary }
    public func noticeTarget(libraryBusy:Bool) -> NoticeTarget {
        roots.contains(.library) && !libraryBusy ? .library : .temporary
    }

    public static func permitsNotice(adult: Bool, onboarded: Bool, locked: Bool, obscured: Bool, privateMode: Bool) -> Bool {
        adult && onboarded && !locked && !obscured && !privateMode
    }
}

public enum ParkDensity: String, CaseIterable, Sendable {
    case roomy, standard, compact
    public static let key = "park.appearance.density.v1"
    public var label: String {
        switch self {
        case .roomy: return "宽松"
        case .standard: return "标准"
        case .compact: return "紧凑"
        }
    }

    public func adjustment(accessibility: Bool) -> Int {
        switch self {
        case .roomy: return 4
        case .standard: return 0
        case .compact: return accessibility ? 0 : -2
        }
    }
}

public struct ShortcutLayout: Codable, Sendable {
    public static let keys = ["浏览历史","作品排行","网站排行","全部站点","订阅"]
    public var order = keys
    public var hidden = Set<String>()
    // Zero is automatic. Existing saves always have an explicit value of 2...5.
    public var columns = 0
    public init() {}

    public static func read(_ data: Data) -> Self {
        guard let value = try? JSONDecoder().decode(Self.self, from: data),
              value.order.sorted() == keys.sorted(),
              value.columns == 0 || (2...5).contains(value.columns) else { return Self() }
        return value
    }

    // Build 96 requires columns in 2...5. Preserve its ability to read order and hidden items.
    private enum CodingKeys: String, CodingKey { case columns, automatic, order, hidden }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        order = try fields.decode([String].self, forKey: .order)
        hidden = try fields.decode(Set<String>.self, forKey: .hidden)
        let legacy = try fields.decode(Int.self, forKey: .columns)
        columns = try fields.decodeIfPresent(Bool.self, forKey:.automatic) == true ? 0 : legacy
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(order, forKey:.order)
        try fields.encode(hidden, forKey:.hidden)
        try fields.encode(columns == 0 ? 4 : columns, forKey:.columns)
        if columns == 0 { try fields.encode(true, forKey:.automatic) }
    }

    public func gridCount(items: Int, capacity: Int) -> Int {
        let limit = max(1, min(5, capacity, items))
        if columns > 0 { return min(columns, limit) }
        if items == 9 && limit >= 3 { return 3 }
        let rows = max(1, (items + limit - 1) / limit)
        return max(1, (items + rows - 1) / rows)
    }
}

/// Notification taps all open the same inbox. Coalesce within each target window only.
public struct SubscriptionInbox: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        let scene: String?
        let time: TimeInterval
        let id = UUID()
    }
    private var entries: [Entry] = []
    public init() {}
    public var isEmpty: Bool { entries.isEmpty }

    public mutating func enqueue(scene: String?, now: TimeInterval) {
        entries.removeAll { $0.scene == scene || now - $0.time > 120 }
        entries.append(Entry(scene: scene, time: now))
    }

    public mutating func take(scene: String, now: TimeInterval) -> Bool {
        entries.removeAll { $0.time > now || now - $0.time > 120 }
        let matches = entries.contains { $0.scene == scene || $0.scene == nil }
        if matches { entries.removeAll { $0.scene == scene || $0.scene == nil } }
        return matches
    }
}

/// A directory may temporarily present roots absent from the configured tab bar.
public struct DirectoryTrail: Sendable {
    public private(set) var path: [RootID] = []
    public init() {}
    public var current: RootID? { path.last }
    public mutating func visit(_ root: RootID) {
        if let index = path.firstIndex(of: root) { path.removeSubrange(index...) }
        path.append(root)
    }
    @discardableResult public mutating func back() -> RootID? { path.popLast() }
}

public enum ReaderVisit {
    /// A passive return to another window's earlier position must not advance the write timestamp.
    public static func shouldRecord(moved: Bool, first: Bool, restored: Bool,
                                    explicit: Bool, sameChapter: Bool, privateMode: Bool) -> Bool {
        !privateMode && (moved || first && !restored && (explicit || !sameChapter))
    }
}

public extension RootID {
    static var supported: [RootID] {
        #if os(macOS)
        return allCases.filter { $0 != .siteRank && $0 != .browser }
        #else
        return allCases
        #endif
    }
}

public extension RootLayout {
    func supportedLayout(_ supported: [RootID]) -> Self {
        var result = self
        for id in roots where !supported.contains(id) {
            if let replacement = supported.first(where: { !result.roots.contains($0) }) {
                result.replace(id, with:replacement)
            }
        }
        return result
    }
}
