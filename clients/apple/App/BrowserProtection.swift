#if os(iOS)
import Foundation
import SwiftUI
import WebKit
import LocalAuthentication
import ParkCore
import CryptoKit

enum ShieldRules {
  static let modes = ["严格保护","均衡保护","兼容模式"]
  static let sources = [
    ("EasyList", "https://easylist.to/easylist/easylist.txt"),
    ("EasyPrivacy", "https://easylist.to/easylist/easyprivacy.txt"),
    ("EasyList China", "https://easylist-downloads.adblockplus.org/easylistchina.txt"),
    ("Prigent Malware · Firebog", "https://v.firebog.net/hosts/Prigent-Malware.txt")
  ]
  static let ads = ["doubleclick.net","googlesyndication.com","adnxs.com","adservice.google.com","exoclick.com","exosrv.com","trafficjunky.net","juicyads.com","popads.net","popcash.net","adsterra.com","adform.net","propellerads.com","adroll.com","ad-delivery.net","taboola.com","outbrain.com","adsrvr.org","adtechus.com","adsystem.com"]
  static let trackers = ["google-analytics.com","analytics.google.com","connect.facebook.net","hotjar.com","clarity.ms","mc.yandex.ru","scorecardresearch.com","hm.baidu.com","cnzz.com","quantserve.com","mixpanel.com","segment.io","mouseflow.com","fullstory.com","amplitude.com","statcounter.com"]
  static func domain(_ name: String) -> Bool {
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    return name.utf8.count <= 253 && parts.count > 1 && parts.last!.count >= 2 &&
      parts.last!.contains(where: \.isLetter) &&
      parts.allSatisfy { !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" &&
        $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }
  }
  static func publicHost(_ h: String) -> Bool {
    domain(h) && !["local","localhost","internal","test","invalid","onion","lan","home","arpa"].contains(String(h.split(separator: ".").last!))
      && !["nip.io","sslip.io","localtest.me","lvh.me"].contains(where: { h == $0 || h.hasSuffix("." + $0) })
  }
  static func matches(_ host: String, _ domains: Set<String>) -> Bool {
    var part = host[...]
    while let index = part.firstIndex(of: ".") {
      if domains.contains(String(part)) { return true }
      part = part[part.index(after: index)...]
    }
    return false
  }
  static func parse(_ text: String, risk: Bool) -> Set<String> {
    var result = Set<String>()
    for line in text.split(whereSeparator: \.isNewline) where line.utf8.count < 260 {
      guard risk || (line.hasPrefix("||") && line.hasSuffix("^")) else { continue }
      let name = risk ? line.lowercased() : line.dropFirst(2).dropLast().lowercased()
      if domain(name) { result.insert(name) }
    }
    return result
  }
  static func json(_ domains: [String], strict: Bool = false) throws -> String {
    func rule(_ regex: String, _ action: String, third: Bool = false) -> [String:Any] {
      var trigger: [String:Any] = ["url-filter":regex]
      if third { trigger["load-type"] = ["third-party"] }
      return ["trigger":trigger, "action":["type":action]]
    }
    var rules = [[String:Any]]()
    if strict {
      rules.append(rule(".*","block",third:true))
      rules.append(rule(".*","block-cookies",third:true))
    }
    rules.append(rule("^http://","block"))
    for host in ["localhost[:/]",#"127\."#,#"10\."#,#"192\.168\."#,#"169\.254\."#,
                 #"172\.1[6-9]\."#,#"172\.2[0-9]\."#,#"172\.3[01]\."#,#"\["#] {
      rules.append(rule("^https://" + host,"block"))
    }
    for d in domains where domain(d) {
      let name = d.replacingOccurrences(of: ".", with: "\\.")
      rules.append(rule("^https://([^/:]+\\.)?" + name + "[:/]", "block"))
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
  }
  static func file(_ i: Int) -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("WebShield/\(i).txt")
  }
  static func read(_ i: Int) -> Set<String> {
    guard let text = try? String(contentsOf: file(i), encoding: .utf8) else { return [] }
    return Set(text.split(separator:"\n").map(String.init))
  }
}

final class ShieldTransport: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

extension Notification.Name {
  static let parkCloseWeb = Notification.Name("park.close.web")
  static let parkApplyShield = Notification.Name("park.apply.shield")
}

@MainActor final class BrowserGuard: ObservableObject {
  static let shared = BrowserGuard()
  let prefs = UserDefaults.standard
  @Published var updating = false
  @Published var errors = Set<Int>()
  @Published var cleaning = false
  @Published var blocked = 0
  @Published var denied = 0
  @Published var rejected = 0
  @Published var revision = 0
  private var cached = [Int:Set<String>]()
  private var lists = [String:WKContentRuleList]()
  private var purging = [String:Task<Void,Never>]()
  func changed() {
    revision += 1
    NotificationCenter.default.post(name: .parkApplyShield, object: nil)
  }
  func mode(_ site: String?) -> Int {
    let key = "shield.mode." + (site ?? "")
    let global = prefs.object(forKey:"shield.default") as? Int ?? 1
    let value = site == nil ? global : prefs.object(forKey:key) as? Int ?? global
    return (0...2).contains(value) ? value : 1
  }
  func disabled(_ category: String, _ site: String?, mode: Int) -> Bool {
    guard mode == 2 else { return false }
    if let site, let local = prefs.object(forKey:"shield.off.\(category).\(site)") as? Bool { return local }
    return prefs.bool(forKey:"shield.off." + category)
  }
  func custom() -> Set<String> {
    Set((prefs.string(forKey:"shield.custom") ?? "").lowercased().split(whereSeparator:\.isWhitespace)
      .map(String.init).filter(ShieldRules.domain).prefix(256))
  }
  func dangerous(_ host: String) -> Bool {
    !ShieldRules.publicHost(host) || ShieldRules.matches(host,custom()) ||
      ShieldRules.matches(host,cached[3] ?? [])
  }
  func domains(_ index: Int) async -> Set<String> {
    if let saved = cached[index] { return saved }
    let loaded = await Task.detached(priority:.utility) { ShieldRules.read(index) }.value
    if let newer = cached[index] { return newer }
    cached[index] = loaded
    return loaded
  }
  private func compile(_ id: String, names: [String], strict: Bool = false) async throws -> WKContentRuleList {
    if let value = lists[id] { return value }
    guard let store = WKContentRuleListStore.default() else { throw CocoaError(.fileReadUnknown) }
    if let existing = try? await store.contentRuleList(forIdentifier:id) {
      lists[id] = existing
      return existing
    }
    let json = try await Task.detached { try ShieldRules.json(names,strict:strict) }.value
    guard let result = try await store.compileContentRuleList(forIdentifier:id,encodedContentRuleList:json)
    else { throw CocoaError(.fileReadCorruptFile) }
    lists[id] = result
    return result
  }
  private func discard(_ prefix: String) async {
    guard let store = WKContentRuleListStore.default() else { return }
    let names = await store.availableIdentifiers() ?? []
    for name in names where name.hasPrefix(prefix) {
      lists[name] = nil
      try? await store.removeContentRuleList(forIdentifier:name)
    }
  }

  private func chunks(_ i: Int, _ entries: Set<String>, _ version: String) async throws -> [WKContentRuleList] {
    let sorted = await Task.detached { entries.sorted() }.value
    var result = [WKContentRuleList]()
    for begin in stride(from:0,to:sorted.count,by:10000) {
      try Task.checkCancellation()
      let part = Array(sorted[begin..<min(begin+10000, sorted.count)])
      result.append(try await compile("park-ext2-\(i)-\(version)-\(begin)", names:part))
    }
    return result
  }
  func prepare(_ config: WKWebViewConfiguration, site: String?, mode: Int, bypass: Bool) async throws {
    let ads = !bypass && !disabled("ads",site,mode:mode)
    let tracking = !bypass && !disabled("tracking",site,mode:mode)
    _ = await domains(3)
    let names = (ads ? ShieldRules.ads : []) + (tracking ? ShieldRules.trackers : []) + custom().sorted()
    let digest = SHA256.hash(data: Data(names.joined(separator:" ").utf8)).prefix(12).map { String(format:"%02x",$0) }.joined()
    let base = try await compile("park-base2-\(mode)-\(digest)",names:names,strict:mode == 0)
    config.userContentController.add(base)
    for i in 0...2 where i == 1 ? tracking : ads {
      if let version = prefs.string(forKey:"shield.version.\(i)") {
        let data = await domains(i)
        for list in try await chunks(i,data,version) { config.userContentController.add(list) }
      }
    }
  }
  func update() async {
    guard !updating else { return }
    updating = true
    errors = []
    defer { updating = false; changed() }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.httpShouldSetCookies = false
    cfg.httpCookieStorage = nil
    cfg.urlCredentialStorage = nil
    cfg.timeoutIntervalForResource = 60
    let session = URLSession(configuration:cfg,delegate:ShieldTransport(),delegateQueue:nil)
    defer { session.invalidateAndCancel() }
    for (i,source) in ShieldRules.sources.enumerated() {
      let version = UUID().uuidString
      do {
        let (temp,response) = try await session.download(from:URL(string:source.1)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let parsed = try await Task.detached(priority:.utility) {
          guard let size = try temp.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 12_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
          let text = try String(contentsOf:temp,encoding:.utf8)
          guard text.hasPrefix(i == 3 ? "# Prigent-Malware" : "[Adblock") else { throw URLError(.cannotParseResponse) }
          let data = ShieldRules.parse(text,risk:i == 3)
          guard (100...400000).contains(data.count) else { throw URLError(.cannotParseResponse) }
          return data
        }.value
        if parsed == (await domains(i)), prefs.string(forKey:"shield.version.\(i)") != nil {
          prefs.set(Date(),forKey:"shield.date.\(i)")
          continue
        }
        if i != 3 { _ = try await chunks(i,parsed,version) }
        try await Task.detached(priority:.utility) {
          let url = ShieldRules.file(i)
          try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
          try parsed.sorted().joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8)
        }.value
        let previous = prefs.string(forKey:"shield.version.\(i)")
        cached[i] = parsed
        prefs.set(version,forKey:"shield.version.\(i)")
        prefs.set(parsed.count,forKey:"shield.count.\(i)")
        prefs.set(Date(),forKey:"shield.date.\(i)")
        if let previous { await discard("park-ext2-\(i)-\(previous)-") }
      } catch {
        errors.insert(i)
        await discard("park-ext2-\(i)-\(version)-")
      }
    }
  }
  func storeName(_ site:String,_ slot:Int) -> String { slot == 1 ? site : "profile:\(slot):" + site }
  func register(_ site:String, host:String) {
    var registry = prefs.dictionary(forKey:"shield.sites") as? [String:String] ?? [:]
    if registry[site] != host { registry[site] = host; prefs.set(registry,forKey:"shield.sites") }
  }
  func registered() -> [String:String] {
    var result = prefs.dictionary(forKey:"shield.sites") as? [String:String] ?? [:]
    for origin in (prefs.string(forKey:"park.custom.web.origins") ?? "").split(separator:"\n") {
      if let h = URL(string:String(origin))?.host { result["custom:"+origin] = h }
    }
    return result
  }
  func lifetime(_ site:String) -> Int { prefs.integer(forKey:"shield.life."+site) }
  func store(_ site:String, slot:Int) async -> WKWebsiteDataStore {
    let key = storeName(site,slot)
    await purging[key]?.value
    let stamp = "shield.since."+key
    let days = lifetime(site)
    if let date = prefs.object(forKey:stamp) as? Date, days > 0,
       Date().timeIntervalSince(date) >= Double(days)*86400 { await purge(key,cache:false) }
    if prefs.object(forKey:stamp) == nil { prefs.set(Date(),forKey:stamp) }
    return SiteBrowserCookies.store(for:key)
  }
  func purge(_ key:String,cache:Bool) async {
    if let old = purging[key] { await old.value }
    let job = Task { @MainActor in
      let store = SiteBrowserCookies.store(for:key)
      let types:Set<String> = cache ? [WKWebsiteDataTypeDiskCache,WKWebsiteDataTypeMemoryCache] : WKWebsiteDataStore.allWebsiteDataTypes()
      await store.removeData(ofTypes:types,modifiedSince:.distantPast)
      if !cache { prefs.removeObject(forKey:"shield.since."+key) }
    }
    purging[key] = job
    await job.value
    purging[key] = nil
  }
  func erase(_ sites:[String], slot:Int? = nil, cache:Bool) async {
    guard !cleaning else { return }
    cleaning = true
    NotificationCenter.default.post(name:.parkCloseWeb,object:nil)
    var existing: Set<UUID>?
    if #available(iOS 17, *) {
      existing = Set(await WKWebsiteDataStore.allDataStoreIdentifiers)
    }
    for site in sites {
      for n in 1...3 where slot == nil || n == slot {
        let key = storeName(site,n)
        if let existing, !existing.contains(SiteBrowserCookies.identifier(for:key)) { continue }
        await purge(key,cache:cache)
      }
    }
    cleaning = false
    NotificationCenter.default.post(name:.parkPreviewReset,object:nil)
  }
}

#endif

#if os(iOS)
@MainActor struct ShieldCenter: View {
  let tr:(String)->String
  var site:String? = nil
  var host:String? = nil
  var trusted:[String] = []
  var revoke:((String)->Void)? = nil
  var temporary:Binding<Bool>? = nil
  @ObservedObject private var guarder = BrowserGuard.shared
  @Environment(\.dismiss) private var dismiss
  @AppStorage("shield.default") private var defaults = 1
  @AppStorage("shield.lock") private var lock = false
  @AppStorage("shield.custom") private var custom = ""
  @State private var draft = ""
  @State private var confirm:String?
  @State private var available = [String:String]()
  @State private var error = false
  @State private var done = false
  @State private var populated = false
  private var mode:Int { guarder.mode(site) }
  private var modeBinding:Binding<Int> {
    Binding(get:{
      if let site { return guarder.prefs.object(forKey:"shield.mode."+site) as? Int ?? -1 }
      return defaults
    },set:{ value in
      if let site {
        let key = "shield.mode."+site
        if value == -1 { guarder.prefs.removeObject(forKey:key) }
        else { guarder.prefs.set(value,forKey:key) }
      } else { defaults = value }
      temporary?.wrappedValue = false
      guarder.changed()
    })
  }
  private func filter(_ key:String) -> Binding<Bool> {
    Binding(get:{ !guarder.disabled(key,site,mode:mode) },set:{ value in
      guarder.prefs.set(!value,forKey:"shield.off."+key+(site.map { "."+$0 } ?? ""))
      guarder.changed()
    })
  }
  private var protection:some View {
    Section {
      if let host { Text(host).font(.headline) }
      if site != nil || host == nil {
        Picker(tr("保护模式"),selection:modeBinding) {
          if site != nil { Text(tr("跟随默认")).tag(-1) }
          ForEach(0..<3,id:\.self) { i in Text(tr(ShieldRules.modes[i])).tag(i) }
        }
        if mode == 2 {
          Toggle(tr("广告拦截"),isOn:filter("ads"))
          Toggle(tr("追踪保护"),isOn:filter("tracking"))
        }
      }
      if let temporary, mode != 0 {
        Toggle(tr("本次暂停广告与追踪过滤"),isOn:temporary)
      }
      if host == nil {
        Toggle(tr("浏览器锁"),isOn:Binding(get:{lock},set:{ value in
          Task {
            let auth = LAContext()
            guard (try? await auth.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:tr("浏览器锁"))) == true else { error = true; return }
            lock = value
            if value { NotificationCenter.default.post(name:.parkCloseWeb,object:nil) }
          }
        }))
      }
      if mode != 2 && temporary?.wrappedValue != true {
        Label(tr("广告拦截") + " · " + tr("追踪保护"), systemImage:"checkmark.shield")
      }
      Text(tr("仅限 HTTPS，禁止弹窗、自动下载和唤起应用")).font(.footnote)
      Text(tr("限制定位、相机、麦克风、剪贴板和通知")).font(.footnote)
    } header: { Text(tr(ShieldRules.modes[mode])) }
  }
  @ViewBuilder private var sessions:some View {
    if let site {
      Section(header:Text(tr("账号"))) {
        Picker(tr("登录保留期限"),selection:Binding(get:{guarder.lifetime(site)},set:{ value in
          guarder.prefs.set(value,forKey:"shield.life."+site)
          guarder.changed()
        })) {
          Text(tr("跟随默认")).tag(0)
          Text(tr("仅本次会话")).tag(-1)
          ForEach([1,7,30],id:\.self) { n in Text(DateComponentsFormatter.localizedString(from:DateComponents(day:n),unitsStyle:.full) ?? String(n)).tag(n) }
        }
        Text(tr("到期后再次打开时清除。临时会话不覆盖已有登录。")).font(.footnote)
        ForEach(1...3,id:\.self) { n in
          Button(tr("清除")+" · "+tr("账号")+" \(n)",role:.destructive) { confirm = String(n) }
        }
        Button(tr("清除网站缓存"),role:.destructive) { confirm = "cache" }
        Button(tr("清除网页登录状态"),role:.destructive) { confirm = "all" }
      }
    } else if host == nil {
      Section(header:Text(tr("账号"))) {
        DisclosureGroup(tr("站点")) {
          ForEach(available.keys.sorted(),id:\.self) { key in
            NavigationLink(available[key] ?? key) { ShieldCenter(tr:tr,site:key,host:available[key] ?? key) }
          }
        }
        Button(tr("清除网站缓存"),role:.destructive) { confirm = "cache" }.disabled(available.isEmpty)
        Button(tr("清除网页登录状态"),role:.destructive) { confirm = "all" }.disabled(available.isEmpty)
      }
    }
    if let revoke {
      Section(header:Text(tr("本次信任的域名"))) {
        if trusted.isEmpty { Text(tr("暂无内容")) }
        ForEach(trusted,id:\.self) { name in
          Button(name,role:.destructive) { revoke(name); dismiss() }
        }
      }
    }
  }
  private var rules:some View {
    Section(header:Text(tr("本地过滤规则"))) {
      Text(tr("仅导入域名规则。更新时连接以下来源，不上传访问记录。")).font(.footnote)
      ForEach(0..<4,id:\.self) { i in
        VStack(alignment:.leading) {
          Text(ShieldRules.sources[i].0)
          Text(URL(string:ShieldRules.sources[i].1)?.host ?? "").font(.caption).foregroundColor(.secondary)
          if let date = guarder.prefs.object(forKey:"shield.date.\(i)") as? Date {
            Text("\(guarder.prefs.integer(forKey:"shield.count.\(i)")) · " + date.formatted()).font(.caption)
          }
          if guarder.errors.contains(i) { Text(tr("加载失败")).foregroundColor(.orange) }
        }
      }
      if guarder.updating { ProgressView() }
      else { Button(tr("更新规则")) { Task { await guarder.update() } } }
      Text(tr("拦截域名")).font(.headline)
      TextEditor(text:$draft).frame(minHeight:84).textInputAutocapitalization(.never).disableAutocorrection(true)
      Text("example.org   ads.example.com").font(.caption).foregroundColor(.secondary)
      Button(tr("保存")) {
        let names = draft.lowercased().split(whereSeparator:\.isWhitespace).map(String.init)
        guard names.count <= 256, names.allSatisfy(ShieldRules.domain) else { error = true; return }
        custom = names.joined(separator:" ")
        guarder.changed()
        done = true
      }
    }
  }
  private var form: some View {
    Form {
      protection
      sessions
      if host == nil {
        rules
        Section(header:Text(tr("本次运行拦截统计"))) {
          Text(tr("网页跳转")+"  \(guarder.blocked)")
          Text(tr("弹窗")+"  \(guarder.rejected)")
          Text(tr("权限请求")+"  \(guarder.denied)")
        }
      }
      Section {
        Button(tr("关闭全部原站网页"),role:.destructive) { confirm = "close" }
        if guarder.cleaning { ProgressView() }
        if done { Text(tr("完成")) }
      }
    }
    .navigationTitle(tr("浏览器安全中心")).navigationBarTitleDisplayMode(.inline)
    .toolbar { ToolbarItem(placement:.confirmationAction) { Button(tr("完成")) { dismiss() } } }
  }
  private func populate() {
      if !populated { draft = custom; populated = true }
      if host == nil {
        available = guarder.registered()
        if let url = Bundle.main.url(forResource:"ParkSources",withExtension:nil)?.appendingPathComponent("index.json"),
           let data = try? Data(contentsOf:url), let dict = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
           let entries = dict["sources"] as? [[String:Any]] {
          for entry in entries {
            if let key = entry["key"] as? String, available[key] == nil { available[key] = entry["name"] as? String ?? key }
          }
        }
      }

  }
  private func message(_ action:String) -> String {
    let label = action == "close" ? "关闭全部原站网页" : action == "cache" ? "清除网站缓存" : "清除网页登录状态"
    let suffix = Int(action) == nil ? "" : " · "+tr("账号")+" "+action
    return tr(label) + " · " + (host ?? tr("全部")) + suffix
  }
  var body:some View {
    form.onAppear { populate() }
    .disabled(guarder.cleaning)
    .onChange(of:draft) { _ in done = false }
    .alert(tr("操作失败，请重试"),isPresented:$error) { Button(tr("确定")) {} }
    .alert(tr("确认操作？"),isPresented:Binding(get:{confirm != nil},set:{if !$0 { confirm=nil }}),presenting:confirm) { action in
      Button(tr("取消"),role:.cancel) {}
      Button(tr("确定"),role:.destructive) {
        if action == "close" { NotificationCenter.default.post(name:.parkCloseWeb,object:nil); return }
        Task {
          await guarder.erase(site.map { [$0] } ?? Array(available.keys),slot:Int(action),cache:action == "cache")
          done = true
        }
      }
    } message: { action in
      Text(message(action))
    }
  }
}
#endif

#if os(iOS)
import Security

private enum SearchSecret {
  static var key:[String:Any] {
    [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"park.search.brave",
     kSecAttrAccount as String:"user"]
  }
  static func read()->String? {
    var query=key
    query[kSecReturnData as String]=true
    let context=LAContext()
    context.interactionNotAllowed=true
    query[kSecUseAuthenticationContext as String]=context
    var result:CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary,&result)==errSecSuccess,let bytes=result as? Data else { return nil }
    return String(data:bytes,encoding:.utf8)
  }
  static func write(_ value:String)->Bool {
    if value.isEmpty {
      let status=SecItemDelete(key as CFDictionary)
      return status==errSecSuccess || status==errSecItemNotFound
    }
    let changes=[kSecValueData as String:Data(value.utf8),kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String:Any]
    let status=SecItemUpdate(key as CFDictionary,changes as CFDictionary)
    if status==errSecItemNotFound {
      return SecItemAdd(key.merging(changes){_,v in v} as CFDictionary,nil)==errSecSuccess
    }
    return status==errSecSuccess
  }
}

private struct WebHit:Identifiable,Sendable {
  let url:URL
  let title:String
  var id:String { url.absoluteString }
}

private enum PublicSearch {
  static let brave="api.search.brave.com"
  static func parse(_ data:Data,brave:Bool)throws->[WebHit] {
    guard let top=try JSONSerialization.jsonObject(with:data) as? [String:Any],
          let results=(brave ? (top["web"] as? [String:Any])?["results"] : top["results"]) as? [[String:Any]]
    else { throw URLError(.cannotParseResponse) }
    return results.prefix(40).compactMap { row in
      guard let raw=row["url"] as? String, raw.count < 4096, var parts=URLComponents(string:raw),
            let title=row["title"] as? String,!title.isEmpty else { return nil }
      parts.fragment=nil
      guard let url=parts.url,ParkWebAddress.valid(url) else { return nil }
      return WebHit(url:url,title:String(title.prefix(220)))
    }
  }
  static func fetch(host:String,query:String) async throws->[WebHit] {
    let api=host==brave
    guard ShieldRules.publicHost(host), !query.isEmpty, query.utf8.count<=2048 else { throw URLError(.badURL) }
    var parts=URLComponents()
    parts.scheme="https"; parts.host=host; parts.path=api ? "/res/v1/web/search" : "/search"
    parts.queryItems=[URLQueryItem(name:"q",value:query)]
    if !api { parts.queryItems?.append(URLQueryItem(name:"format",value:"json")) }
    parts.percentEncodedQuery=parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
    guard let url=parts.url, url.host==host else { throw URLError(.badURL) }
    var request=URLRequest(url:url)
    request.setValue("application/json",forHTTPHeaderField:"Accept")
    if api {
      guard let secret=SearchSecret.read() else { throw URLError(.userAuthenticationRequired) }
      request.setValue(secret,forHTTPHeaderField:"X-Subscription-Token")
    }
    let config=URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies=false; config.httpCookieStorage=nil; config.urlCredentialStorage=nil; config.urlCache=nil
    config.timeoutIntervalForRequest=9; config.timeoutIntervalForResource=15
    let client=URLSession(configuration:config,delegate:ShieldTransport(),delegateQueue:nil)
    defer { client.invalidateAndCancel() }
    let (stream,response)=try await client.bytes(for:request)
    guard let http=response as? HTTPURLResponse, http.statusCode==200, response.expectedContentLength<=2_097_152 else {
      throw URLError(.badServerResponse)
    }
    var data=Data()
    for try await byte in stream {
      guard data.count<2_097_152 else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(byte)
    }
    return try parse(data,brave:api)
  }
}

@MainActor struct NativeSearchPane:View {
  let query:String
  let tr:(String)->String
  @AppStorage("park.instances.v1") private var instances=""
  @State private var input=""
  @State private var token=""
  @State private var hasToken=false
  @State private var selected=Set<String>()
  @State private var results=[WebHit]()
  @State private var statuses=[String:String]()
  @State private var confirm=false
  @State private var storageFailed=false
  @State private var job:Task<Void,Never>?
  @State private var generation=UUID()
  @ObservedObject private var guardrail=BrowserGuard.shared
  private var hosts:[String] { instances.split(separator:"\n").map(String.init) }
  private var candidate:String? {
    guard let host=ParkWebAddress.origin(input)?.host, host != PublicSearch.brave,
          !guardrail.dangerous(host), !hosts.contains(host) else { return nil }
    return host
  }
  private func cancel() {
    generation=UUID(); job?.cancel(); job=nil
  }
  private func run(_ targets:[String],test:Bool) {
    let term=test ? "demo" : query.trimmingCharacters(in:.whitespacesAndNewlines)
    let allowed=targets.filter { !guardrail.dangerous($0) && (test || hosts.contains($0) || (hasToken && $0==PublicSearch.brave)) }
    cancel()
    let ticket=generation
    results=[]; statuses=[:]
    job=Task {
      await withTaskGroup(of:(String,[WebHit]?).self) { group in
        for host in allowed.prefix(3) {
          group.addTask { (host,try? await PublicSearch.fetch(host:host,query:term)) }
        }
        for await (host,rows) in group {
          guard !Task.isCancelled, generation==ticket else { group.cancelAll(); return }
          guard let rows else { statuses[host]="加载失败"; continue }
          statuses[host]=test || !rows.isEmpty ? "已完成" : "没有结果"
          if test {
            if !hosts.contains(host) { instances=(hosts+[host]).joined(separator:"\n") }
            input=""
          } else {
            var seen=Set(results.map(\.id))
            results.append(contentsOf:rows.filter { seen.insert($0.id).inserted && !guardrail.dangerous($0.url.host ?? "") })
          }
        }
      }
      if generation==ticket { job=nil }
    }
  }
  @ViewBuilder private func engine(_ host:String)->some View {
    HStack {
      Toggle(host,isOn:Binding(get:{ selected.contains(host) },set:{ on in
        if on { selected.insert(host) } else { selected.remove(host) }
      })).disabled(job != nil || (!selected.contains(host) && selected.count>=3))
      if host != PublicSearch.brave {
        Button(role:.destructive) {
          selected.remove(host); instances=hosts.filter{$0 != host}.joined(separator:"\n")
        } label:{ Image(systemName:"trash") }.buttonStyle(.borderless).disabled(job != nil)
      }
    }
  }
  private var services:some View {
    Group {
      Text("SearXNG · JSON").font(.headline)
      TextField("https://example.org/",text:$input).keyboardType(.URL).textInputAutocapitalization(.never).disableAutocorrection(true)
      Text(tr("仅限公开 HTTPS 网站。不要填写密码或令牌。")).font(.caption)
      Button(tr("测试连接")+" · demo") { if let candidate { run([candidate],test:true) } }
        .disabled(job != nil || candidate==nil)
      ForEach(hosts,id:\.self) { host in engine(host) }
      DisclosureGroup("Brave Search API") {
        SecureField("X-Subscription-Token",text:$token).textInputAutocapitalization(.never).disableAutocorrection(true)
        Text(tr("仅在本机保存")).font(.caption)
        Button(tr("保存")) {
          storageFailed = !SearchSecret.write(token)
          token=""; hasToken=SearchSecret.read() != nil
        }.disabled(token.isEmpty || token.utf8.count>512 || !token.utf8.allSatisfy { (33...126).contains($0) })
        if hasToken {
          Button(tr("清除"),role:.destructive) {
            storageFailed = !SearchSecret.write(""); hasToken=SearchSecret.read() != nil
            selected.remove(PublicSearch.brave)
          }
        }
        if storageFailed { Text(tr("保存失败，请重试")) }
      }
      if hasToken { engine(PublicSearch.brave) }
    }
  }
  var body:some View {
    DisclosureGroup(tr("原生搜索")) {
      services
      if job != nil {
        HStack { ProgressView(); Button(tr("取消")) { cancel() } }
      } else {
        Button(tr("搜索")+" · \(selected.count)") { confirm=true }
          .disabled(selected.isEmpty || query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
      }
      ForEach(statuses.keys.sorted(),id:\.self) { host in
        Text(host+" · "+tr(statuses[host] ?? "未验证")).font(.caption)
      }
      ForEach(results) { row in
        VStack(alignment:.leading) {
          ParkWebLink(title:row.title,url:row.url,site:nil,tr:tr)
          Text(row.url.host ?? "").font(.caption).foregroundColor(.secondary)
        }
      }
    }.onAppear { hasToken=SearchSecret.read() != nil }
     .onChange(of:query) { _ in cancel(); results=[]; statuses=[:] }
     .onDisappear { cancel(); token="" }
     .confirmationDialog(tr("搜索请求将发送给以下服务"),isPresented:$confirm,titleVisibility:.visible) {
        Button(tr("搜索")) { run(selected.sorted(),test:false) }
        Button(tr("取消"),role:.cancel) {}
     } message: { Text(selected.sorted().joined(separator:"\n")+"\n"+query) }
  }
}
#endif
