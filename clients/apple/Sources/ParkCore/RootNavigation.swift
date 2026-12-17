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
