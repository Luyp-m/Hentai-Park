import ParkCore
import SwiftUI
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension Notification.Name {
  static let parkSiteOrderChanged = Notification.Name("ParkSiteOrderChanged")
}

@MainActor final class SiteDisplayOrder: ObservableObject {
  @Published private(set) var elapsed: [String: TimeInterval] = [:]
  @Published private(set) var measured = false
  @Published private(set) var problems: [String: String] = [:]
  @Published private(set) var checkedAt: Date?

  @Published private(set) var temporarilyDown = [String: Date]()

  func recordAvailability(_ key: String, failed: Bool) {
    if failed { temporarilyDown[key] = Date().addingTimeInterval(180) }
    else if temporarilyDown[key] != nil { temporarilyDown.removeValue(forKey: key) }
  }

  func ordered(_ sites: [InstalledSite]) -> [InstalledSite] {
    guard measured || !temporarilyDown.isEmpty else { return sites }
    let now = Date()
    return sites.enumerated().sorted { first, second in
      let leftDown = (temporarilyDown[first.element.key] ?? .distantPast) > now
      let rightDown = (temporarilyDown[second.element.key] ?? .distantPast) > now
      if leftDown != rightDown { return !leftDown }
      let a = elapsed[first.element.id] ?? .infinity, b = elapsed[second.element.id] ?? .infinity
      return a == b ? first.offset < second.offset : a < b
    }.map(\.element)
  }

  func clear() { temporarilyDown.removeAll(); elapsed = [:]; problems = [:]; checkedAt = nil; measured = false }

  func measure(_ session: ProgressSession, library: SourceLibrary) async throws {
    let sites = try await session.sites(library).filter { $0.unavailable != true && $0.entryFeed != nil }
    var result: [String: TimeInterval] = [:]
    var errors: [String: String] = [:]
    await withTaskGroup(of: (String, TimeInterval?, String?).self) { group in
      var remaining = sites.makeIterator()
      func submit(_ site: InstalledSite) {
        group.addTask {
          let start = ProcessInfo.processInfo.systemUptime
          let issue = await withTaskGroup(of: String?.self) { probe in
            probe.addTask {
              do {
                let page = try await session.sitePage(library, site: site, keyword: "", page: 1, cursor: nil)
                return page.items.isEmpty ? "暂无内容" : nil
              } catch { return siteMessage(error) }
            }
            probe.addTask { try? await Task.sleep(nanoseconds: 15_000_000_000); return "请求超时" }
            let first = await probe.next() ?? nil
            probe.cancelAll()
            return first
          }
          return (site.id, issue == nil ? ProcessInfo.processInfo.systemUptime - start : nil, issue)
        }
      }
      for _ in 0..<6 { if let site = remaining.next() { submit(site) } }
      while let (id, time, issue) = await group.next() {
        errors[id] = issue
        if let time { result[id] = time }
        if !Task.isCancelled, let site = remaining.next() { submit(site) }
      }
    }
    try Task.checkCancellation()
    temporarilyDown.removeAll()
    problems = errors
    checkedAt = Date()
    elapsed = result
    measured = true
  }
}

enum InstalledSources {
  static let library: SourceLibrary? = {
    guard let resources = Bundle.main.url(forResource: "ParkSources", withExtension: nil),
      let cache = try? FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    else { return nil }
    return SourceLibrary(resources: resources, cache: cache)
  }()
}

@MainActor struct SourceDirectory: View {
  @EnvironmentObject private var displayOrder: SiteDisplayOrder
  let session: ProgressSession
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let close: () -> Void
  @State private var sites: [InstalledSite]?
  @State private var chosen: InstalledSite?
  @State private var customSites = false
  @State private var siteQuery = ""
  @AppStorage("park.favoriteSites") private var pinnedData = Data()
  private var pinned: Set<String> { (try? JSONDecoder().decode(Set<String>.self, from: pinnedData)) ?? [] }
  @FocusState private var siteFocus: Bool
  @State private var loadedRevision: Int?
  @State private var managing = false
  @State private var inspecting: InstalledSite?
  @State private var options: InstalledSite?
  @State private var searchOnly = false
  @State private var hidden = Set<String>()
  @State private var failed = false
  @State private var retry = 0

  var body: some View {
    ParkDrill(presented: (managing || chosen != nil) && InstalledSources.library != nil,
              pop: {
                if managing { managing = false; retry += 1 }
                chosen = nil; searchOnly = false
              }, destinationTitle: managing ? tr("站点管理") : (chosen?.name ?? chosen?.key ?? "")) {
      VStack(alignment: .leading) {
        ParkHeader(title: tr("全部站点"), backTitle: tr("返回"), back: close) {
          #if os(iOS)
          Button { customSites = true } label: { Label(tr("自定义网站"), systemImage: "plus") }
          #endif
          Button { managing = true } label: { Label(tr("站点管理"), systemImage: "slider.horizontal.3") }
        }
        if failed {
          Button(tr("站点加载失败，请重试")) { retry += 1 }.padding()
        } else if let sites {
          ParkSearchField(text: $siteQuery, focus: $siteFocus, tr: tr, identifier: "sites-filter",
                          submit: { siteFocus = false }, clear: {}, prompt: tr("搜索站点"))
            .padding(.horizontal)
          let favorites = pinned
          let available = displayOrder.ordered(sites).filter {
            siteQuery.isEmpty || ($0.name ?? $0.key).localizedCaseInsensitiveContains(siteQuery)
              || $0.key.localizedCaseInsensitiveContains(siteQuery)
          }
          let matches = available.filter { favorites.contains($0.key) } + available.filter { !favorites.contains($0.key) }
          if matches.isEmpty { ParkEmpty(title:tr(siteQuery.isEmpty ? "暂无内容" : "没有结果")) }
          List(matches) { site in
            Button {
              siteFocus = false; searchOnly = false; chosen = site
            } label: {
              HStack(spacing: 12) {
                Text(String((site.name ?? site.key).prefix(1))).font(.headline).foregroundColor(.accentColor)
                  .frame(width: 38, height: 38).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                  .accessibilityHidden(true)
                VStack(alignment: .leading) {
                  HStack {
                    Text(site.name ?? site.key).font(.headline)
                    if favorites.contains(site.key) { Image(systemName: "star.fill").foregroundColor(.orange).font(.caption) }
                  }
                  HStack(spacing: 10) {
                    if site.search == true { Label(tr("搜索"), systemImage: "magnifyingglass") }
                    if site.nativeVideo { Label(tr("视频"),systemImage:"play.rectangle") }
                    if site.album { Label(tr("相册"), systemImage: "photo") }
                    if site.homepage != nil { Label(tr("打开原站"), systemImage: "globe") }
                  }.font(.caption).foregroundColor(.secondary)
                  if site.accountRequired { Label(tr("需要登录"),systemImage:"person.crop.circle").font(.caption) }
                  if !site.enabled { Text(tr("未启用")).font(.caption) }
                  if site.unavailable == true { Text(tr("站点加载失败，请重试")).font(.caption).foregroundColor(.secondary) }
                  else if let end = displayOrder.temporarilyDown[site.key], end > Date() {
                    Label(tr("网络连接失败"),systemImage:"wifi.exclamationmark").font(.caption).foregroundColor(.orange)
                  } else if let problem = displayOrder.problems[site.key] {
                    Text(tr(problem)).font(.caption).foregroundColor(.orange)
                  } else if let seconds = displayOrder.elapsed[site.key] {
                    Label("\(Int(seconds*1000)) ms",systemImage:"network").font(.caption.monospacedDigit()).foregroundColor(.secondary)
                  }
                }
                Spacer()
                Image(systemName: "chevron.forward").font(.caption).foregroundColor(.secondary)
              }.frame(minHeight: 50).contentShape(Rectangle())
            }.buttonStyle(.plain).contextMenu {
              Button(tr(favorites.contains(site.key) ? "取消收藏" : "加入收藏")) {
                var updated = pinned
                if !updated.insert(site.key).inserted { updated.remove(site.key) }
                if let saved = try? JSONEncoder().encode(updated) { pinnedData = saved }
              }
              Button(tr("站点能力")) { inspecting = site }
              Button(tr("站点设置")) { options = site }
              if site.search == true { Button(tr("搜索")) { searchOnly = true; chosen = site } }
              Toggle(tr("显示该站点的作品并自动加载"), isOn: Binding(get: { !hidden.contains(site.key) }, set: { value in
                Task {
                  do { hidden = Set(try await session.setHomeSite(site.key, visible: value)) }
                  catch { failed = true }
                }
              }))
            }
          }.parkList().parkDismissKeyboard().refreshable { retry += 1 }
        } else {
          ParkPlaceholder()
        }
      }.parkPanel(item:$inspecting) { site in
        SiteCapabilities(session:session,site:site,locale:locale,tr:tr)
      }.onReceive(NotificationCenter.default.publisher(for: .parkHomeSiteVisibilityChanged)) { _ in
        retry += 1
      }.task(id: retry) {
        guard loadedRevision != retry else { return }
        failed = false
        do {
          guard let library = InstalledSources.library else { throw CocoaError(.fileNoSuchFile) }
          sites = try await session.sites(library)
          hidden = Set(try await session.privacySettings().homeHiddenSources ?? [])
          try Task.checkCancellation()
          loadedRevision = retry
        } catch { if !Task.isCancelled { failed = true } }
      }
      #if os(iOS)
      .parkPanel(isPresented: $customSites) { CustomSiteList(incognito: incognito, tr: tr).parkSheet() }
      #endif
      .parkPanel(item: $options) { site in
        if let library = InstalledSources.library {
          SiteSettingsPage(session: session, library: library, site: site, locale: locale, tr: tr,
                           changed: { retry += 1 }, signedIn: { options = nil })
        }
      }
    } next: {
      if managing, let library = InstalledSources.library {
        SiteOrderView(session: session, library: library, tr: tr) {
          managing = false
          retry += 1
        }
      } else if let chosen, let library = InstalledSources.library {
        SourceResults(
          session: session, library: library, site: chosen, locale: locale, incognito: incognito,
          tr: tr, startInSearch: searchOnly
        ) { self.chosen = nil; searchOnly = false }.id(chosen.id)
      }

    }
  }
}

@MainActor struct ReferenceDirectory: View {
  @FocusState private var referenceFocus: Bool
  let session: ProgressSession
  let library: SourceLibrary
  let domain: String
  let sites: [InstalledSite]
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  @State private var input = ""
  @State private var keyword: String?
  @State private var source: InstalledSite?

  var body: some View {
    ParkDrill(presented: keyword != nil || source != nil, pop: { keyword = nil; source = nil },
              destinationTitle: source?.name ?? source?.key ?? tr("搜索作品资料")) {
      VStack(alignment: .leading) {
        ParkHeader(title: tr("搜索作品资料"), backTitle: tr("返回"), back: back) { EmptyView() }
        HStack {
          ParkSearchField(text: $input, focus: $referenceFocus, tr: tr, identifier: "reference-keyword",
                          submit: { referenceFocus = false; submit() }, clear: {},
                          prompt: tr(domain == "jav" ? "搜索番号、作品名或演员" : "搜索作品名、标签或作者"))
          Button(tr("搜索"), action: submit)
        }
        List(sites) { site in Button(site.name ?? site.key) { source = site } }
      }.padding()
    } next: {
      if let keyword {
        AggregateSearchPage(session: session, locale: locale, incognito: incognito, tr: tr,
            back: { self.keyword = nil }, initialKeyword: keyword, category: domain, metadataOnly: true)
      } else if let source {
        SourceResults(session: session, library: library, site: source, locale: locale, incognito: incognito,
                      tr: tr, referenceDomain: domain) { self.source = nil }
      }
    }
  }

  private func submit() {
    let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if !term.isEmpty { keyword = term }
  }
}

@MainActor struct ReferenceDetailPage: View {
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let id: String
  let tr: (String) -> String
  let back: () -> Void
  @StateObject private var prompt = SitePrompt()
  @State private var reference: ChartReference?
  @State private var failure: String?
  @State private var attempt = 0

  @Environment(\.parkStack) private var nativeBar
  var body: some View {
    List {
      if !nativeBar { Button(tr("返回"), action: back) }
      if let reference {
        Text(reference.title).font(.headline)
        if let code = reference.code { Text(code) }
        if let description = reference.description { Text(description) }
      } else if let failure {
        Text(tr(failure)); Button(tr("重试")) { attempt += 1 }
      } else { ProgressView() }
    }.task(id: attempt) {
      failure = nil
      do {
        let result = try await prompt.perform { ticket in
          try await session.referenceDetail(library, site: site, referenceID: id, confirmation: ticket)
        }
        try Task.checkCancellation()
        reference = result
      } catch { if !Task.isCancelled { failure = siteMessage(error) } }
    }.siteConfirmation(prompt, tr: tr)
  }
}

@MainActor struct SiteOrderView: View {
  @EnvironmentObject private var displayOrder: SiteDisplayOrder
  let session: ProgressSession
  let library: SourceLibrary
  let tr: (String) -> String
  let back: () -> Void
  @State private var rows: [ProgressSession.ManagedSite] = []
  @State private var busy = false
  @State private var failed = false
  @State private var confirm = false
  @State private var categories = false
  @State private var measuring = false
  @State private var orderQuery = ""
  @State private var onlyEnabled = false
  @State private var checkingUpdates = false
  @State private var updates: [String:String]?
  @State private var incomplete = false
  @State private var changedOnly = false
  @State private var upgrade:UpgradeReview?
  @State private var updateError:String?
  private struct UpgradeReview:Identifiable {
    let id:String
    let text:String
    let offer:PluginOffer
  }
  private func review(_ row:ProgressSession.ManagedSite,_ version:String) {
    guard !busy,!checkingUpdates,!version.isEmpty,let app=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String else { return }
    busy=true; updateError=nil
    Task {
      defer { busy=false }
      do {
        let offer=try await session.offerForUpgrade(library,key:row.id,version:version,app:app)
        guard let data=try JSONSerialization.jsonObject(with:Data(offer.description().utf8)) as? [String:Any],
              let manifest=data["manifest"] as? [String:Any] else { throw SiteReadError.malformed }
        let domains=(manifest["domains"] as? [String] ?? []).joined(separator:", ")
        upgrade=UpgradeReview(id:row.id,text:[row.name,version,domains].joined(separator:"\n"),offer:offer)
      } catch { updateError=siteMessage(error) }
    }
  }

  var body: some View {
    VStack(alignment: .leading) {
      ParkHeader(title: tr("站点管理"), backTitle: tr("返回"), back: back) {
        Button { confirm = true } label: { Label(tr("恢复站点默认顺序"), systemImage: "arrow.counterclockwise") }
          .disabled(measuring)
      }
      ParkLocalSearch(text: $orderQuery, prompt: tr("搜索站点"), tr: tr).padding(.horizontal)
        .task(id:checkingUpdates) {
          guard checkingUpdates else { return }
          defer { checkingUpdates = false }
          changedOnly = false; updates = nil; incomplete = false
          do {
            let result = try await session.inspectOfficialUpdates(library)
            try Task.checkCancellation()
            updates = result.versions; incomplete = result.incomplete
          } catch { if !Task.isCancelled { incomplete = true } }
        }
      ParkFilterStrip {
      Button { onlyEnabled.toggle() } label: {
        Label(tr("启用"), systemImage: onlyEnabled ? "checkmark.circle.fill" : "circle")
      }
      BatchInspection(session:session,library:library,works:nil,tr:tr)
      Button(tr("分类顺序")) { categories = true }
      Button(tr("检查更新")) { checkingUpdates = true }.disabled(checkingUpdates)
      if checkingUpdates { ProgressView() }
      if let updates, !updates.isEmpty || !incomplete {
        Button {
          if !updates.isEmpty { changedOnly.toggle() }
        } label: {
          Label(tr("发现 {count} 个插件更新").replacingOccurrences(of:"{count}",with:String(updates.count)),
                systemImage:changedOnly ? "checkmark.circle.fill" : "arrow.down.circle")
        }
      }
      if measuring {
        Button(tr("取消探测")) { measuring = false }
        ProgressView()
      } else {
        Button(tr("测速并自动排序")) { measuring = true }.disabled(rows.isEmpty)
        if displayOrder.measured || !displayOrder.temporarilyDown.isEmpty { Button(tr("恢复原显示顺序")) { displayOrder.clear() } }
      }
      }
      if failed { Button(tr("重试")) { Task { await update {} } }.padding(.horizontal) }
      if busy { ProgressView() }
      if let updateError { Text(tr(updateError)).font(.caption).foregroundColor(.orange).padding(.horizontal) }
      if incomplete { Text(tr("无法检查官方插件更新，请检查网络后重试")).font(.caption).foregroundColor(.orange).padding(.horizontal) }
      if let checked = displayOrder.checkedAt {
        HStack {
          Text(tr("站点检测"))
          Text("\(displayOrder.elapsed.count) / \(displayOrder.elapsed.count + displayOrder.problems.count)")
          Spacer()
          Text(checked, style: .time)
        }.font(.caption).foregroundColor(.secondary).padding(.horizontal)
      }
      List(Array(rows.enumerated()).filter { pair in
        (!changedOnly || updates?[pair.element.id] != nil) && (!onlyEnabled || pair.element.enabled) && (orderQuery.isEmpty || pair.element.name.localizedCaseInsensitiveContains(orderQuery))
      }, id: \.element.id) { index, row in
        HStack {
          VStack(alignment: .leading) {
            Text(row.name).font(.body.weight(.medium))
            if let version = updates?[row.id] {
              if version.isEmpty { Text(tr("官方插件已撤回")).font(.caption).foregroundColor(.orange) }
              else { Button(version) { review(row,version) }.font(.caption).disabled(checkingUpdates) }
            }
            if let key = displayOrder.problems[row.id] {
              Text(tr(key)).font(.caption).foregroundColor(.orange)
            }
          }
          if let elapsed = displayOrder.elapsed[row.id] {
            Text("\(Int((elapsed * 1000).rounded())) ms").font(.caption.monospacedDigit())
          }
          if !row.enabled { Text(tr("未启用")).font(.caption) }
          Spacer()
          Toggle(tr("启用"), isOn: Binding(get: { row.enabled }, set: { enabled in
            Task { await update {
              try await session.setSiteEnabled(library, key: row.id, enabled: enabled)
              displayOrder.clear()
              NotificationCenter.default.post(name: .parkSiteOrderChanged, object: nil)
            } }
          })).labelsHidden().accessibilityLabel(tr("启用") + " " + row.name)
            .accessibilityIdentifier("site-enabled:" + row.id)
          if orderQuery.isEmpty && !onlyEnabled {
          Button { move(index, -1) } label: { Image(systemName: "arrow.up") }
            .accessibilityLabel(Text(tr("上移") + " " + row.name)).disabled(index == 0)
          Button { move(index, 1) } label: { Image(systemName: "arrow.down") }
            .accessibilityLabel(Text(tr("下移") + " " + row.name)).disabled(index + 1 == rows.count)
            .accessibilityIdentifier("site-down:" + row.id)
          }
        }.buttonStyle(.borderless).disabled(measuring)
      }.parkList().parkDismissKeyboard()
    }.disabled(busy)
    .parkPanel(isPresented: $categories) {
      CategoryOrderView(session: session, tr: tr) { categories = false }
    }
    .task { await update {} }
    .task(id: measuring) {
      guard measuring else { return }
      do { try await displayOrder.measure(session, library: library) }
      catch { if !Task.isCancelled { failed = true } }
      if !Task.isCancelled { measuring = false }
    }
    .alert(item:$upgrade) { change in
      Alert(title:Text(tr("确认升级")),message:Text(change.text),primaryButton:.default(Text(tr("确认升级"))) {
        Task { await update {
          try await session.installUpgrade(library,offer:change.offer)
          updates?[change.id]=nil
          if updates?.isEmpty == true { changedOnly=false }
          displayOrder.clear()
          NotificationCenter.default.post(name:.parkPreviewReset,object:nil)
          NotificationCenter.default.post(name:.parkSiteOrderChanged,object:nil)
        } }
      },secondaryButton:.cancel(Text(tr("取消"))))
    }
    .alert(tr("恢复站点默认顺序"), isPresented: $confirm) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("恢复")) { Task { await update {
        try await session.restoreSiteOrder(library)
        displayOrder.clear()
        NotificationCenter.default.post(name: .parkSiteOrderChanged, object: nil)
      } } }
    } message: { Text(tr("将替换当前手动排列的站点顺序，是否继续？")) }
  }

  private func move(_ index: Int, _ offset: Int) {
    guard rows.indices.contains(index + offset) else { return }
    let key = rows[index].id, anchor = rows[index + offset].id
    Task { await update {
      try await session.moveSite(library, key: key, anchor: anchor, after: offset > 0)
      displayOrder.clear()
      NotificationCenter.default.post(name: .parkSiteOrderChanged, object: nil)
    } }
  }

  private func update(_ change: () async throws -> Void) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await change()
      rows = try await session.managedSites(library)
      failed = false
    } catch { if !Task.isCancelled { failed = true } }
  }
}

@MainActor private struct CategoryOrderView: View {
  let session: ProgressSession
  let tr: (String) -> String
  let close: () -> Void
  @State private var rows: [String] = []
  @State private var confirm = false
  @State private var failed = false
  @State private var saving = false
  @State private var retry = 0

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Button(tr("返回"), action: close)
        Text(tr("分类顺序")).font(.headline)
        Spacer()
        Button(tr("恢复默认顺序")) { confirm = true }
      }.padding()
      if failed { Button(tr("重试")) { retry += 1 } }
      List(Array(rows.enumerated()), id: \.element) { index, id in
        let label = tr(appleCategoryOptions.first { $0.id == id }?.label ?? id)
        HStack {
          Text(label)
          Spacer()
          Button { move(index, -1) } label: { Image(systemName: "arrow.up") }
            .accessibilityLabel(Text(tr("上移") + " " + label)).disabled(index == 0)
          Button { move(index, 1) } label: { Image(systemName: "arrow.down") }
            .accessibilityLabel(Text(tr("下移") + " " + label)).disabled(index + 1 == rows.count)
        }.buttonStyle(.borderless)
      }
    }
    .disabled(saving).interactiveDismissDisabled(saving).parkSheet()
    .task(id: retry) {
      do {
        let prefs = try await session.privacySettings()
        rows = discoveryDomains(order: prefs.domainOrder ?? [], dimension: "all", media: "all")
        failed = false
      } catch { if !Task.isCancelled { failed = true } }
    }
    .alert(tr("恢复默认顺序"), isPresented: $confirm) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("恢复")) { save(discoveryDomains(order: [], dimension: "all", media: "all")) }
    } message: { Text(tr("将替换当前手动排列的分类顺序，是否继续？")) }
  }

  private func move(_ index: Int, _ offset: Int) {
    guard rows.indices.contains(index + offset) else { return }
    var updated = rows
    updated.swapAt(index, index + offset)
    save(updated)
  }

  private func save(_ order: [String]) {
    guard !saving else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        let json = String(decoding: try JSONEncoder().encode(order), as: UTF8.self)
        try await session.setPreference("domainOrder", json: json)
        rows = order
        NotificationCenter.default.post(name: .parkSiteOrderChanged, object: nil)
        failed = false
      } catch { failed = true }
    }
  }
}

@MainActor struct SourceResults: View {
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  var startingTag: DetailSearchTag? = nil
  var startingLink: URL? = nil
  var referenceDomain: String? = nil
  var startInSearch = false
  let close: () -> Void
  @Environment(\.openURL) private var externalBrowser
  @State private var offeredBrowser = false
  @State private var originalPrompt = false
  @State private var originalOpen = false
  @State private var accountState:Bool?
  @State private var sessionExpired=false
  @State private var accountRevision=0
  @State private var suggestedAuthors: [String] = []
  @State private var suggestedTags: [String] = []
  @State private var filterSearch = false
  @State private var input = ""
  @FocusState private var searchingText: Bool
  @State private var keyword = ""
  @State private var works: [SiteWork] = []
  @State private var selected: SiteWork?
  @State private var randomTarget: String?
  @State private var randomRequest: UUID?
  @State private var randomError: String?
  @StateObject private var randomPrompt = SitePrompt()
  @State private var page = 1
  @State private var cursor: String?
  @State private var next = false
  @State private var loading = true
  @State private var catalog: SiteBrowseOptions?
  @State private var chosenFeed: String?
  @State private var filters: [String: [String: PluginOptionValue]] = [:]
  @State private var limits: [String: [String: [String: String]]] = [:]
  @State private var showFilters = false
  @State private var settingsChanged = false
  @State private var showLogin = false
  @State private var albumScope: Data?
  @StateObject private var translationPage = TranslationPage()
  @State private var problem: String?
  @State private var attempt = 0
  @State private var delivered: Int?
  @StateObject private var prompt = SitePrompt()
  @StateObject private var filterPrompt = SitePrompt()

  @EnvironmentObject private var previews: ParkPreviewStore
  final class Position {
    private var visible = Set<String>()
    var ordering = [String:Int]()
    var top: String?
    func show(_ id:String) {
      visible.insert(id)
      locate()
    }
    func hide(_ id:String) {
      visible.remove(id)
      if !visible.isEmpty { locate() }
    }
    private func locate() {
      top = visible.min { ordering[$0,default:Int.max] < ordering[$1,default:Int.max] }
    }
  }
  @Environment(\.blurCovers) private var privateCovers
  @State private var position = Position()
  @State private var scrollRequest: String?
  @State private var refreshing = false
  @State private var automatic = false
  @State private var saveData = true
  @State private var neighbor = [String:String]()

  private func indexWorks() {
    position.ordering = Dictionary(uniqueKeysWithValues:works.enumerated().map { ($0.element.id,$0.offset) })
    neighbor = [:]
    guard !saveData && !privateCovers && !incognito else { return }
    neighbor = Dictionary(uniqueKeysWithValues:zip(works,works.dropFirst()).compactMap { pair in
      guard let address = pair.1.cover, !address.isEmpty else { return nil }
      return (pair.0.id,address)
    })
  }

  private var resultList: some View {
      let bookmark = position
      return ScrollViewReader { proxy in
        List {
          ForEach(works) { item in
            Group {
            let title = RemoteText(original: item.title, dictionary: nil, session: session, library: library, locale: locale, page: translationPage)
            if (referenceDomain != nil ? site.metadataDetail : site.detail) {
              Button { selected = item } label: {
                ParkResult(item: item, session: session, source: site.key) { title }
              }.buttonStyle(.plain)
            } else { ParkResult(item: item, session: session, source: site.key, interactive: false) { title } }
            }.id(item.id)
            .contextMenu {
              if !incognito && site.detail && referenceDomain==nil { LaterButton(site:site.key,id:item.id,title:item.title,tr:tr) }
            }
            .onAppear { bookmark.show(item.id) }
            .onDisappear { bookmark.hide(item.id) }
            .task(id: item.id) {
              guard !privateCovers, !saveData, !incognito, let next = neighbor[item.id] else { return }
              await previews.warm(session:session,source:site.key,address:next)
            }
          }
          if sessionExpired {
            Button(tr("登录已失效")+" · "+tr("去登录")) { showLogin=true }
          }
          if let problem {
            Text(tr(problem))
            if problem == "这个站点需要登录后才能浏览" { Button(tr("去登录")) { showLogin = true } }
            Button(tr("重试")) { attempt += 1 }
          } else if loading {
            if works.isEmpty { ParkPlaceholder().listRowBackground(Color.clear) }
            else { ProgressView().frame(maxWidth: .infinity) }
          } else if next {
            ParkNextPage(tr:tr,automatic:automatic && !saveData && selected == nil && randomTarget == nil) {
              guard !loading, next, problem == nil else { return }
              loading = true
              page += 1
              attempt += 1
            }.id(page)
          } else if works.isEmpty {
            ParkEmpty(title:tr("暂无内容"))
          }
        }.parkList().parkDismissKeyboard()
        .refreshable {
          guard !loading, !works.isEmpty else { return }
          refreshing = true
          loading = true
          attempt += 1
        }
        .task(id: scrollRequest) {
          guard let id = scrollRequest else { return }
          await Task.yield()
          guard !Task.isCancelled else { return }
          proxy.scrollTo(id,anchor:.top)
          scrollRequest = nil
        }
        .overlay(alignment:.bottomTrailing) {
          if works.count > 20 && !searchingText, let first = works.first {
            ParkTop(tr:tr) { proxy.scrollTo(first.id,anchor:.top) }
          }
        }
      }
  }

  struct ReturnPage {
    let feed: String
    let snapshot: Snapshot
    let locale: String
  }
  struct Snapshot {
    let works: [SiteWork]
    let page: Int
    let cursor: String?
    let next: Bool
    let authors, tags: [String]
    let position: Position
    let date = Date()
  }
  @State private var snapshots: [String: Snapshot] = [:]
  @State private var recent: [String] = []
  private var pica: Bool { site.key == "pica" && startingLink == nil && startingTag == nil && referenceDomain == nil }

  private var restorable: Bool {
    !incognito && !startInSearch && startingTag == nil && startingLink == nil && referenceDomain == nil
  }

  private func cacheChannel(_ token: UUID) {
    guard restorable, token == previews.generation, !searching, let feed else { return }
    guard filters[scope] == nil, limits[scope] == nil, works.count <= 150, !works.isEmpty else {
      previews.channelHistory.removeValue(forKey: site.key)
      return
    }
    let snapshot = Snapshot(works: works, page: page, cursor: cursor, next: next,
                            authors: suggestedAuthors, tags: suggestedTags, position: position)
    previews.channelHistory[site.key] = ReturnPage(feed: feed, snapshot: snapshot, locale: locale)
    if previews.channelHistory.count > 6,
       let oldest = previews.channelHistory.min(by: { $0.value.snapshot.date < $1.value.snapshot.date }) {
      previews.channelHistory.removeValue(forKey: oldest.key)
    }
  }

  private func restore(_ saved: Snapshot) {
    let top = saved.position.top
    position = Position()
    works = saved.works; page = saved.page; cursor = saved.cursor; next = saved.next
    indexWorks()
    position.top = top
    scrollRequest = top ?? works.first?.id
    refreshing = false; automatic = false
    suggestedAuthors = saved.authors; suggestedTags = saved.tags
    loading = false; problem = nil
    delivered = attempt
  }

  private func rememberFeed() {
    guard !searching, let feed, !loading, problem == nil, !works.isEmpty, works.count <= 150 else { return }
    snapshots[feed] = Snapshot(works: works, page: page, cursor: cursor, next: next,
                               authors: suggestedAuthors, tags: suggestedTags, position: position)
    if snapshots.count > 4, let oldest = snapshots.min(by: { $0.value.date < $1.value.date }) {
      snapshots.removeValue(forKey: oldest.key)
    }
  }

  private func switchChannel(_ key: String) {
    guard searching || feed != key else { return }
    rememberFeed()
    chosenFeed = key
    input = ""; keyword = ""; filterSearch = false; searchingText = false
    guard let saved = snapshots.removeValue(forKey: key), Date().timeIntervalSince(saved.date) < 300 else {
      restartResults()
      return
    }
    attempt += 1
    restore(saved)
    cacheChannel(previews.generation)
  }

  @ViewBuilder private func picaControls(_ options: SiteBrowseOptions) -> some View {
    ParkFilterStrip {
      ForEach(options.feeds) { channel in
        let active = !searching && feed == channel.key
        Button { switchChannel(channel.key) } label: {
          Label(options.localized(channel.label ?? channel.key),
                systemImage: channel.key == "ranking" ? "chart.bar.fill" : channel.key == "random" ? "shuffle" : "square.grid.2x2.fill")
            .font(.subheadline.weight(.semibold)).frame(minHeight: 36)
        }.tint(active ? .pink : .secondary).accessibilityAddTraits(active ? .isSelected : [])
      }
      if options.hasSettings {
        Button { showLogin = true } label: { Label(tr("站点设置"), systemImage: "person.crop.circle") }
      }
      if !incognito && !recent.isEmpty {
        Menu {
          ForEach(recent, id: \.self) { term in Button(term) { input = term; submit() } }
          Button(tr("清空"), role: .destructive) { recent.removeAll() }
        } label: { Label(tr("搜索历史"), systemImage: "clock") }
      }
      Button { restartResults() } label: { Label(tr("刷新"), systemImage: "arrow.clockwise") }.disabled(loading)
    }
  }

  @ViewBuilder private func picaChoices(_ options: SiteBrowseOptions) -> some View {
    ForEach(definitions) { option in
      if ["category", "period", "sort"].contains(option.key), let choices = option.values, !choices.isEmpty,
         option.type != "multi" {
        let value = filters[scope]?[option.key] ?? option.defaultValue
        Menu {
          ForEach(choices, id: \.value) { choice in
            Button {
              var values = filters[scope] ?? SiteBrowseOptions.defaults(definitions)
              values[option.key] = choice.value
              filters[scope] = values
              restartResults()
            } label: {
              if choice.value == value { Label(options.localized(choice.label), systemImage: "checkmark") }
              else { Text(options.localized(choice.label)) }
            }
          }
        } label: {
          Label(options.localized(choices.first(where: { $0.value == value })?.label ?? option.label ?? option.key),
                systemImage: "chevron.down")
        }
      }
    }
  }

  private var feed: String? { chosenFeed ?? site.entryFeed?.key }
  private var searching: Bool { !keyword.isEmpty || filterSearch || startingLink != nil }
  private var scope: String { !searching ? "feed:" + (feed ?? "") : "search" }
  private var commonRules: [String: SiteCommonRule] {
    if searching { return catalog?.searchCommonFilters ?? [:] }
    return catalog?.feeds.first { $0.key == feed }?.commonFilters ?? [:]
  }
  private var sharedDimensions: Set<String> {
    guard !searching, let catalog, catalog.feeds.count > 1 else { return [] }
    return Set(commonRules.keys.filter { dimension in
      catalog.feeds.allSatisfy { $0.commonFilters?[dimension] == commonRules[dimension] }
    })
  }
  private var definitions: [PluginOption] {
    if searching { return catalog?.searchFilters ?? [] }
    return catalog?.feeds.first { $0.key == feed }?.options ?? []
  }

  #if os(iOS)
  @Environment(\.parkStack) private var nativeBar
  #else
  private var nativeBar: Bool { false }
  #endif

  var body: some View {
    ParkDrill(presented: selected != nil || randomTarget != nil,
              pop: { selected = nil; randomTarget = nil }, destinationTitle: site.name ?? site.key) {
      VStack(alignment: .leading) {
        ParkHeader(title: site.name ?? site.key, backTitle: tr("返回"), back: close) {
          if site.homepage != nil {
            Button { originalPrompt = true } label: { Label(tr("打开原站"), systemImage: "globe") }
          }
          Menu {
          TranslationControls(page: translationPage, tr: tr)
          Button { restartResults() } label: { Label(tr("刷新"), systemImage: "arrow.clockwise") }.disabled(loading)
          if catalog?.hasSettings == true {
            Button { showLogin = true } label: { Label(tr("站点设置"), systemImage: "gearshape") }
          }
          if site.album, catalog != nil, startingLink == nil, searching || feed != nil {
            Button { openAlbum() } label: { Label(tr("相册"), systemImage: "photo.on.rectangle") }
          }
          } label: { Label(tr("更多"), systemImage: "ellipsis.circle") }
        }
        if (site.search == true || referenceDomain != nil && site.metadataSearch) && startingLink == nil {
          HStack(spacing: 8) {
            ParkSearchField(text: $input, focus: $searchingText, tr: tr, identifier: "site-keyword",
                            submit: submit, clear: { if searching { submit() } })
            Button(action: submit) {
              Image(systemName: "arrow.forward.circle.fill").font(.title).frame(width: 44, height: 44)
            }.accessibilityLabel(Text(tr("搜索")))
          }.padding(.horizontal, 16)
        }
        if searchingText && !incognito && !recent.isEmpty && (!pica || !input.isEmpty) {
          ParkFilterStrip {
            ForEach(recent.filter { input.isEmpty || $0.localizedCaseInsensitiveContains(input) },id:\.self) { word in
              Button { input = word; submit() } label: { Label(word,systemImage:"clock").lineLimit(1) }
            }
            Button(tr("清空")) { recent.removeAll() }
          }
        }
        if pica, let catalog { picaControls(catalog) }
        if !suggestedAuthors.isEmpty || !suggestedTags.isEmpty || (!searching && (catalog?.feeds.count ?? 0) > 1) ||
           (startingLink == nil && (!definitions.isEmpty || !commonRules.isEmpty || (site.random && startingTag == nil))) {
          ParkFilterStrip {
          if site.search == true && startingLink == nil && (!suggestedAuthors.isEmpty || !suggestedTags.isEmpty) {
            Menu {
              if !suggestedAuthors.isEmpty {
                Section(header: Text(tr("作者"))) {
                  ForEach(suggestedAuthors, id: \.self) { name in Button(name) { input = name; submit() } }
                }
              }
              if !suggestedTags.isEmpty {
                Section(header: Text(tr("标签"))) {
                  ForEach(suggestedTags, id: \.self) { name in Button(name) { input = name; submit() } }
                }
              }
            } label: { Label(tr("作者") + " · " + tr("标签"), systemImage: "safari") }
          }
            if pica, let catalog { picaChoices(catalog) }
            if !pica, !searching, let catalog, catalog.feeds.count > 1 {
              ForEach(catalog.feeds) { channel in
                Button {
                  switchChannel(channel.key)
                } label: {
                  HStack(spacing: 4) {
                    if channel.key == feed { Image(systemName: "checkmark") }
                    Text(catalog.localized(channel.label ?? channel.key))
                  }.frame(minHeight: 32)
                }.tint(channel.key == feed ? Color.accentColor : Color.secondary)
              }
            }
            if startingLink == nil && (!definitions.isEmpty || !commonRules.isEmpty) { Button { showFilters = true } label: { Label(tr("筛选"), systemImage: "line.3.horizontal.decrease") } }
            if site.random && startingTag == nil && startingLink == nil {
              Button(tr(randomRequest == nil ? "随机一部" : "取消")) {
                randomError = nil
                randomRequest = randomRequest == nil ? UUID() : nil
              }
              .task(id: randomRequest) {
                guard randomRequest != nil else { return }
                do {
                  let reference = try await randomPrompt.perform { ticket in
                    try await session.randomReference(library, site: site, confirmation: ticket)
                  }
                  let target = try await randomPrompt.perform { ticket in
                    try await session.resolveWorkReference(library, site: site, reference: reference, confirmation: ticket)
                  }
                  try Task.checkCancellation()
                  randomRequest = nil
                  randomTarget = target
                } catch {
                  if !Task.isCancelled { randomError = siteMessage(error); randomRequest = nil }
                }
              }.siteConfirmation(randomPrompt, tr: tr)
            }
          }
        }
        if let randomError { Text(tr(randomError)).font(.caption) }
        resultList
      }.parkEdgeBack(enabled: !nativeBar, close)
    } next: {
      if let target = selected?.id ?? randomTarget {
        if referenceDomain != nil {
          ReferenceDetailPage(session: session, library: library, site: site, id: target, tr: tr) {
            selected = nil; randomTarget = nil
          }.id(target)
        } else { SiteDetails(
          session: session, library: library, site: site, workId: target,
          preview: selected, locale: locale, incognito: incognito, tr: tr
        ) { selected = nil; randomTarget = nil }.id(target) }
      }
    }
    .task(id: attempt) {
      if delivered == attempt { return }
      loading = true
      problem = nil
      do {
        let token = previews.generation
        var requestKeyword = keyword
        var requestFilterSearch = filterSearch
        var requestValues = filters[scope] ?? SiteBrowseOptions.defaults(definitions)
        if catalog == nil {
          let privacy = try? await session.privacySettings()
          try Task.checkCancellation()
          saveData = privacy == nil || (privacy?.dataSavingMode ?? "off") != "off"
          let options = try await session.browseOptions(library, site: site.key, locale: locale)
          try Task.checkCancellation()
          catalog = options
          if restorable, attempt == 0, !searching, let cached = previews.channelHistory[site.key],
             cached.locale == locale, Date().timeIntervalSince(cached.snapshot.date) < 180,
             options.feeds.contains(where: { $0.key == cached.feed }) {
            chosenFeed = cached.feed
            restore(cached.snapshot)
            cacheChannel(token)
            return
          }
          if startInSearch && startingTag == nil && attempt == 0 && keyword.isEmpty {
            filterSearch = true
            loading = false
            delivered = attempt
            return
          } else if let startingTag {
            requestKeyword = startingTag.keyword
            requestFilterSearch = !startingTag.filters.isEmpty
            requestValues = SiteBrowseOptions.defaults(options.searchFilters).merging(startingTag.filters) { _, value in value }
            input = requestKeyword
            keyword = requestKeyword
            filterSearch = requestFilterSearch
            filters["search"] = requestValues
          } else {
            let options = searching ? options.searchFilters : options.feeds.first { $0.key == feed }?.options ?? []
            requestValues = filters[scope] ?? SiteBrowseOptions.defaults(options)
          }
        }
        if requestKeyword.isEmpty && !requestFilterSearch && startingLink == nil && feed == nil {
          loading = false
          delivered = attempt
          return
        }
        let reset = refreshing
        let result = try await prompt.perform { ticket in
          try await session.sitePage(
            library, site: site, keyword: requestKeyword, page: reset ? 1 : page, cursor: reset ? nil : cursor, feedKey: feed,
            values: requestValues, filterSearch: requestFilterSearch, link: startingLink, referenceDomain: referenceDomain,
            common: try SiteCommonRule.validated(limits[scope] ?? [:], rules: commonRules), confirmation: ticket)
        }
        try Task.checkCancellation()
        if reset {
          refreshing = false; page = 1; works = []; suggestedAuthors = []; suggestedTags = []
          position = Position()
        }
        let before = works.count
        var seen = Set(works.map(\.id))
        if reset && !incognito && !result.items.isEmpty {
          let defaults=UserDefaults.standard
          let prior=(defaults.string(forKey:"park.recentSites") ?? "").split(separator:"\n").map(String.init)
          defaults.set(([site.key]+prior.filter{$0 != site.key}.prefix(9)).joined(separator:"\n"),forKey:"park.recentSites")
        }
        works.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
        automatic = works.count > before && page % 5 != 0
        indexWorks()
        if site.search == true {
          func unique(_ input: [String]) -> [String] {
            var seen = Set<String>()
            return Array(input.lazy.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(32))
          }
          suggestedAuthors = unique(suggestedAuthors + result.items.flatMap { $0.authors ?? [] })
          suggestedTags = unique(suggestedTags + result.items.flatMap { $0.searchTags.map(\.name) })
        }
        cursor = result.cursor
        next = result.hasNext
        delivered = attempt
        cacheChannel(token)
      } catch { if !Task.isCancelled { problem = siteMessage(error) } }
      if !Task.isCancelled { loading = false }
    }.siteConfirmation(prompt, tr: tr)
    .onReceive(NotificationCenter.default.publisher(for: .parkPreviewReset)) { _ in
      snapshots.removeAll(); recent.removeAll()
    }
    .onChange(of: incognito) { _ in snapshots.removeAll(); recent.removeAll() }
    #if os(iOS)
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
      snapshots.removeAll()
    }
    #endif
    .parkPanel(isPresented: $showFilters) {
      if let catalog {
        PluginFilterForm(localize: catalog.localized, definitions: definitions,
                         values: filters[scope] ?? SiteBrowseOptions.defaults(definitions), tr: tr,
                         query: { option, values in
                           SiteFilterQuery(source: site.key, feed: !searching ? feed : nil,
                                           keyword: keyword, option: option, values: values, definitions: definitions)
                         }, load: { query in
                           try await filterPrompt.perform { ticket in
                             try await session.filterChoices(library, query: query, confirmation: ticket)
                           }
                         }, commonRules: commonRules, sharedDimensions: sharedDimensions,
                         limits: limits[scope] ?? [:]) { values, boundaries in
          snapshots.removeAll()
          filters[scope] = values
          limits[scope] = boundaries
          restartResults()
        }.siteConfirmation(filterPrompt, tr: tr)
      }
    }
    .onAppear {
      guard !offeredBrowser else { return }
      offeredBrowser = true
      if !incognito, !startInSearch, startingTag == nil, startingLink == nil, site.homepage != nil,
         UserDefaults.standard.bool(forKey: "park.preferOriginal." + site.key) {
        originalPrompt = true
      }
    }
    .confirmationDialog(tr("原站网页可能直接显示未模糊的图片。"), isPresented: $originalPrompt, titleVisibility: .visible) {
      if let url = site.homepage {
        Button(tr("打开原站") + " · " + (url.host ?? "")) { originalOpen = true }
        #if os(iOS)
        if let origin = ParkWebAddress.origin(url.absoluteString) {
          Button(tr("在浏览器中打开") + " · " + (origin.host ?? "")) {
            Task {
              _ = await BrowserGuard.shared.domains(3)
              if !BrowserGuard.shared.dangerous(origin.host ?? "") { externalBrowser(origin) }
              else { problem = "已阻止访问" }
            }
          }
        }
        #else
        Button(tr("在浏览器中打开")) { externalBrowser(url) }
        #endif
        if !incognito {
          let preference = "park.preferOriginal." + site.key
          if UserDefaults.standard.bool(forKey: preference) {
            Button(tr("跟随默认")) { UserDefaults.standard.removeObject(forKey: preference) }
          } else {
            Button(tr("原站") + " · " + tr("设为默认")) {
              UserDefaults.standard.set(true, forKey: preference)
              originalOpen = true
            }
          }
        }
      }
      Button(tr("取消"), role: .cancel) {}
    }
    .task(id:accountRevision) {
      guard site.accountStatus, !incognito,accountRevision>0 else { return }
      guard let verified=try? await session.siteSettings(library,source:site.key,locale:locale).account?.loggedIn,!Task.isCancelled else { return }
      sessionExpired = accountState==true && !verified
      accountState=verified
      if verified && !loading {
        if works.isEmpty { restartResults() }
        else { refreshing=true; loading=true; attempt+=1 }
      }
    }
    .parkPanel(isPresented: $originalOpen, onDismiss: {
      accountRevision+=1
      if !incognito { NotificationCenter.default.post(name: .parkPreviewReset, object: nil) }
    }) {
      if let url = site.homepage { ParkOriginalPage(url: url, site: incognito ? nil : site.key, tr: tr).parkSheet() }
    }
    .parkPanel(isPresented: $showLogin, onDismiss: {
      if settingsChanged { settingsChanged = false; snapshots.removeAll(); recent.removeAll(); filters = [:]; limits = [:]; restartResults() }
    }) {
      SiteSettingsPage(session: session, library: library, site: site, locale: locale, tr: tr,
                       changed: { settingsChanged = true }, signedIn: { showLogin = false })
    }
    .parkPanel(isPresented: Binding(get: { albumScope != nil }, set: { if !$0 { albumScope = nil } })) {
      if let albumScope {
        SiteAlbumPage(session: session, library: library, site: site, scope: albumScope, locale: locale,
                      incognito: incognito, tr: tr, close: { self.albumScope = nil }).environment(\.parkStack, false)
      }
    }
  }

  private func openAlbum() {
    let values = filters[scope] ?? SiteBrowseOptions.defaults(definitions)
    do {
      let options = try JSONSerialization.jsonObject(with: JSONEncoder().encode(values))
      let input: [String:Any]
      if searching { input = ["search":["keyword":keyword,"filters":options] as [String:Any]] }
      else if let feed { input = ["feed":feed,"options":options] }
      else { return }
      albumScope = try JSONSerialization.data(withJSONObject: input)
    } catch { problem = siteMessage(error) }
  }

  private func submit() {
    searchingText = false
    let next = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if next != keyword, let catalog, var values = filters["search"] {
      let dependent = Set(catalog.searchFilters.filter { $0.keywordDependent == true }.map(\.key))
      SiteBrowseOptions.reset(dependent, in: catalog.searchFilters, values: &values)
      filters["search"] = values
    }
    if next.isEmpty && searching, let feed, startingTag == nil, startingLink == nil {
      switchChannel(feed)
      return
    }
    if !next.isEmpty {
      rememberFeed()
      if !incognito {
        recent.removeAll { $0 == next }
        recent = Array(([next] + recent).prefix(10))
      }
    }
    filterSearch = false
    keyword = next
    restartResults()
  }

  private func restartResults() {
    suggestedAuthors = []; suggestedTags = []
    refreshing = false; automatic = false; neighbor = [:]
    position = Position(); scrollRequest = nil
    works = []
    cursor = nil
    next = false
    page = 1
    loading = true
    attempt += 1
  }
}

@MainActor struct StoredSiteDetails: View {
  let session: ProgressSession
  let source: String
  let workId: String
  let title: String
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  @State private var site: InstalledSite?
  @State private var failed = false
  @State private var retry = 0

  var body: some View {
    Group {
      if let site, let library = InstalledSources.library {
        SiteDetails(
          session: session, library: library, site: site, workId: workId, preview: nil,
          locale: locale, incognito: incognito, tr: tr, close: back)
      } else {
        VStack {
          ParkHeader(title: title, backTitle: tr("返回"), back: back) { EmptyView() }
          if failed { Button(tr("站点加载失败，请重试")) { retry += 1 } } else { ProgressView() }
        }
      }
    }.task(id: retry) {
      if site != nil { return }
      failed = false
      do {
        guard let library = InstalledSources.library,
          let found = try await session.sites(library).first(where: {
            $0.key == source && $0.detail
          })
        else { throw SiteReadError.malformed }
        site = found
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

private struct DetailSection<Content: View>: View {
  let title: String
  @Binding var expanded: Bool
  @ViewBuilder let content: () -> Content
  var body: some View {
    #if os(macOS)
    VStack(alignment: .leading, spacing: 8) {
      Button {
        expanded.toggle()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
          Text(title)
        }.frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(expanded ? .isSelected : [])
      if expanded { content() }
    }
    #else
    DisclosureGroup(title, isExpanded: $expanded, content: content)
    #endif
  }
}

private struct FavoriteFolder: Identifiable, Hashable {
  let id: Int64
  let name: String
}

private struct FavoriteFolderSelection: View {
  let folders: [FavoriteFolder]
  let saving: Bool
  let failed: Bool
  let tr: (String) -> String
  let cancel: () -> Void
  let save: ([Int64]) -> Void
  @State private var selected = Set<Int64>()

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ParkSheetTitle(title: tr("收藏到"), closeLabel: tr("取消"), close: cancel)
      List(folders) { folder in
        Toggle(folder.name, isOn: Binding(get: { selected.contains(folder.id) }, set: { enabled in
          if enabled { selected.insert(folder.id) } else { selected.remove(folder.id) }
        }))
      }
      #if os(macOS)
      .frame(minHeight: 96, idealHeight: CGFloat(min(max(folders.count, 1), 8) * 32 + 16))
      #endif
      if failed { Text(tr("保存失败，请重试")) }
      HStack {
        Button(tr("取消"), action: cancel)
        Spacer()
        Button(tr("确定")) { save(selected.sorted()) }.buttonStyle(.borderedProminent).controlSize(.large)
      }
    }.padding().disabled(saving).interactiveDismissDisabled(saving)
  }
}

private enum DetailDestination: Hashable, Identifiable {
  case author(String)
  case search(DetailSearchTag)
  case editions(String)
  case similar(source: String, id: String, title: String)
  case existing(source: String, id: String, title: String)
  case category([FavoriteFolder])
  var id: Self { self }
}

@MainActor struct SiteDetails: View {
  @Environment(\.parkStack) private var nativeBar
  @EnvironmentObject private var recorder: BroadcastRecorder
  @Environment(\.blurCovers) private var blurCovers
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let workId: String
  let preview: SiteWork?
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  var startChapter: String? = nil
  var openedDetail: SiteWork? = nil
  var openedEvent: String? = nil
  let close: () -> Void
  @State private var detail: SiteWork?
  @State private var work: LibraryWork?
  @State private var chapter: ChapterKey?
  @State private var novelAnchor: NovelReaderAnchor?
  @State private var previewPage: Int?
  @State private var previewsExpanded = false
  @State private var previewPager = PreviewPager()
  @State private var previewAttempt = 0
  @State private var lastPreviewAttempt = 0
  @StateObject private var translationPage = TranslationPage()
  @Environment(\.autoTranslateContent) private var automaticTranslation
  @Environment(\.privacyObscured) private var translationObscured
  @State private var previewBusy = false
  @State private var previewError: String?
  @State private var resumedChapter: String?
  @State private var progressReady = false
  @State private var progressFailed = false
  @State private var progressAttempt = 0
  @State private var article: [SiteArticleBlock] = []
  @State private var selectedBlock: Int?
  @State private var relatedWork: SiteWork?
  @State private var destination: DetailDestination?
  @State private var drillTarget: DetailDestination?
  @State private var dictionary: SearchDictionary?
  @State private var dictionaryRevision = 0
  @State private var tagsExpanded = false
  @State private var descriptionExpanded = false
  @Environment(\.dynamicTypeSize) private var textSize
  @State private var playingGame = false
  @State private var browsingGameResources = false
  @State private var browsingVoice = false
  @State private var downloadSheet = false
  @State private var saving = false
  @State private var saveFailed = false
  @State private var favoriteRevision = 0
  @State private var favoriteReadFailed = false
  @State private var cover: CGImage?
  @State private var imageFailed = false
  @State private var showLogin = false
  @State private var problem: String?
  @State private var attempt = 0
  @State private var imageAttempt = 0
  @StateObject private var prompt = SitePrompt()
  var body: some View {
    content.onReceive(NotificationCenter.default.publisher(for: .parkFavoritesChanged)) { event in
      guard let ids = event.object as? Set<LibraryWorkID>, !ids.isEmpty else { return }
      if work.map({ ids.contains($0.libraryID) }) ?? true { favoriteRevision += 1 }
    }
  }

  @ViewBuilder private var content: some View {
    if let index = selectedBlock, let detail {
      ArticleGallery(session: session, library: library, site: site.key, work: detail,
        blocks: article, selection: index, tr: tr, select: { selectedBlock = $0 })
    } else if browsingVoice, let detail {
      VoiceDirectoryPage(session: session, library: library, site: site.key, work: detail,
        folder: detail.voiceRoot, incognito: incognito, tr: tr, back: { browsingVoice = false }).environment(\.parkStack, false)
    } else if browsingGameResources, let work {
      GameResourcePage(session: session, library: library, work: work, tr: tr) { browsingGameResources = false }
    } else if playingGame {
      SiteGame(session: session, library: library, site: site.key, work: workId, tr: tr) {
        playingGame = false
      }
    } else {
      #if os(iOS)
      ParkDrill(presented: chapter != nil && work != nil) {
        details.parkEdgeBack(enabled: !nativeBar, close)
      } next: {
        if let chapter, let work {
          reader(chapter, work)
            .opacity(translationObscured ? 0 : 1)
            .allowsHitTesting(!translationObscured)
            .accessibilityHidden(translationObscured)
        }
      }.onChange(of: chapter == nil) { returned in
        if returned { progressAttempt += 1 }
      }
      #else
      if let chapter, let work { reader(chapter, work) } else { details }
      #endif
    }
  }

  @ViewBuilder private func reader(_ chapter: ChapterKey, _ work: LibraryWork) -> some View {
    if work.media == "novel" {
      NovelReader(
        session: session, key: chapter, work: work, incognito: incognito, locale: locale,
        showBack: true, tr: tr,
        back: { self.chapter = nil }, library: library, changeChapter: { self.chapter = $0 }, navigationAnchor: $novelAnchor
      ).id(chapter)
    } else if work.media == "video" {
      MovieReader(
        key: chapter,
        title: work.chapters.first { $0.id == chapter.chapterId }?.title ?? work.title,
        incognito: incognito,
        showBack: true, tr: tr, back: { self.chapter = nil }, library: library,
        immersive: true, episodes: work.chapters, selectEpisode: { self.chapter = $0 }
      ).id(chapter)
    } else {
      PageReader(
        incognito: incognito, tr: tr, session: session, key: chapter, work: work, showBack: true,
        back: { self.chapter = nil; previewPage = nil }, library: library, initialPage: previewPage,
        changeChapter: { next in previewPage = nil; self.chapter = next }
      ).id(chapter)
    }
  }

  private func changeFavorite(to favorite: Bool, checkSimilar: Bool, categories: [Int64]? = nil) {
    guard let detail, !saving else { return }
    saving = true
    saveFailed = false
    Task { @MainActor in
      defer { saving = false }
      do {
        if favorite, checkSimilar,
          let match = try await session.similarFavorite(source: site.key, id: detail.id, title: detail.title) {
          destination = .similar(source: match.source, id: match.id, title: match.title)
          return
        }
        if favorite, categories == nil, try await session.favoritePreferences().askCategoryOnFavorite == true {
          let folders = try await session.shelfCategories().map { FavoriteFolder(id: $0.id, name: $0.name) }
          if !folders.isEmpty { destination = .category(folders); return }
        }
        self.work = try await session.openSiteWork(library, site: site, item: detail, incognito: incognito,
          favorite: favorite, categories: categories)
        destination = nil
        ParkStyle.feedback()
      } catch { if !Task.isCancelled { saveFailed = true } }
    }
  }

  private func searchDetail(_ tag: DetailSearchTag) {
    drillTarget = .search(tag)
  }

  private func tagRow(_ tag: DetailSearchTag, link: String? = nil, isAuthor: Bool = false) -> some View {
    DetailTagRow(session: session, library: library, site: site, tag: tag, locale: locale,
      localText: dictionary?.translation(name: tag.name, namespace: tag.namespace), tr: tr, translationPage: translationPage,
      isAuthor: isAuthor, canOpen: link != nil || site.search == true) {
        if let link { drillTarget = .author(link) } else { searchDetail(tag) }
      }
  }

  @ViewBuilder private func primaryActions(_ work: LibraryWork, detail: SiteWork) -> some View {
    HStack(spacing: 8) {
      if let first = work.chapters.first {
        let resume = work.chapters.first { $0.id == resumedChapter }
        Button {
          chapter = ChapterKey(source: site.key, workId: work.workId, chapterId: (resume ?? first).id)
        } label: {
          Label(tr(work.media == "video" ? "播放" : resume == nil ? "开始阅读" : "继续阅读"),
                systemImage: work.media == "video" ? "play.fill" : "book.fill")
            .font(.headline).frame(maxWidth: .infinity, minHeight: 40)
        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(!progressReady)
        .task(id: progressAttempt) {
          progressReady = false
          progressFailed = false
          do {
            let saved = try await session.lastReadChapter(source: site.key, work: work.workId)
            try Task.checkCancellation()
            resumedChapter = saved
            progressReady = true
          } catch { if !Task.isCancelled { progressFailed = true } }
        }
      }
      Button {
        changeFavorite(to: !work.favorite, checkSimilar: true)
      } label: {
        Label(tr(work.favorite ? "取消应用内收藏" : "应用内收藏"), systemImage: work.favorite ? "heart.fill" : "heart")
          .labelStyle(.iconOnly).frame(width: 44, height: 44)
      }.buttonStyle(.borderless).disabled(saving || favoriteReadFailed)
      .task(id: favoriteRevision) {
        guard favoriteRevision > 0 else { return }
        do {
          let saved = try await session.isFavorite(source: work.source, work: work.workId)
          try Task.checkCancellation()
          self.work?.favorite = saved
          favoriteReadFailed = false
        } catch { if !Task.isCancelled { favoriteReadFailed = true } }
      }
        if !work.chapters.isEmpty && (work.media == "comic" || work.media == "novel" || work.media == "video" && site.nativeVideo) {
          Button { downloadSheet = true } label: {
            Label(tr("下载"), systemImage: "arrow.down.circle").labelStyle(.iconOnly).frame(width: 44, height: 44)
          }.buttonStyle(.borderless)
            .parkPanel(isPresented: $downloadSheet) {
              SiteDownload(session: session, library: library, detail: detail, work: work, tr: tr)
            }
        }
    }.font(.title3).frame(maxWidth:.infinity)
    if progressFailed { Button(tr("重试") + " · " + tr("继续阅读")) { progressAttempt += 1 } }
    if favoriteReadFailed { Button(tr("重试") + " · " + tr("应用内收藏")) { favoriteRevision += 1 } }
    if saveFailed { Text(tr("保存失败，请重试")) }
  }

  private func overview(_ detail: SiteWork) -> some View {
    HStack(alignment: .top, spacing: 16) {
      if !blurCovers, !textSize.isAccessibilitySize, let address = detail.cover ?? preview?.cover, !address.isEmpty {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(Color.secondary.opacity(0.1))
          .frame(width: 104, height: 140)
          .overlay {
            if let cover {
              Image(decorative: cover, scale: 1).resizable().scaledToFit()
                .blur(radius: blurCovers ? 18 : 0)
            } else if imageFailed {
              Button(tr("重试")) { imageAttempt += 1 }
            } else { ProgressView() }
          }.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      }
      VStack(alignment: .leading, spacing: 8) {
        if blurCovers {
          Label(site.name ?? site.key, systemImage: "globe").font(.caption.weight(.medium)).foregroundColor(.secondary)
        }
        remote(detail.title).font(.system(.title2, design: .rounded).bold())
          .fixedSize(horizontal: false, vertical: true)
        if let subtitle = detail.subtitle { remote(subtitle).font(.subheadline).foregroundColor(.secondary) }
        if let work, !work.chapters.isEmpty {
          Text(tr(work.media == "video" ? "选集" : "章节") + " · " + String(work.chapters.count))
            .font(.caption.weight(.medium)).foregroundColor(.secondary)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private var details: some View {
    VStack(alignment: .leading) {
      ParkHeader(title: site.name ?? site.key, backTitle: tr("返回"), back: close) {
        TranslationControls(page: translationPage, tr: tr)
      }
      if let detail {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 16) {
            overview(detail)
            ParkFilterStrip {
              Button { drillTarget = .editions(detail.workCode.flatMap { $0.isEmpty ? nil : $0 } ?? detail.title) }
                label: { Label(tr("查找资源"),systemImage:"magnifyingglass") }
              if !incognito { LaterButton(site:site.key,id:workId,title:detail.title,tr:tr) }
            }.buttonStyle(.bordered)
            #if os(macOS)
            if let work { primaryActions(work, detail: detail) }
            #endif
            if let description = detail.description, !description.isEmpty {
              let long = description.count > 120 || description.contains("\n")
              remote(description).lineSpacing(5).lineLimit(long && !descriptionExpanded ? 4 : nil)
              if long { Button(tr(descriptionExpanded ? "收起" : "展开")) { descriptionExpanded.toggle() } }
            }
            let tags = detail.searchTags
            if !detail.variants.isEmpty || detail.workCode?.isEmpty == false {
              Text(tr("其他版本")).font(.headline)
              ForEach(detail.variants) { variant in
                Button(variant.editions?.isEmpty == false ? variant.editions!.joined(separator: " · ") : variant.title) {
                  relatedWork = variant
                }
              }
              if let code = detail.workCode, !code.isEmpty {
                if site.search == true {
                  Button(tr("站内查找版本")) { searchDetail(DetailSearchTag(name: code)) }
                }
                if site.category != nil {
                  Text(code).font(.caption.monospaced()).textSelection(.enabled)
                }
              }
            }
            if let authors = detail.authors, !authors.isEmpty, !tags.contains(where: { authors.contains($0.name) }) {
              Text(tr("作者")).font(.headline)
              ForEach(Array(authors.enumerated()), id: \.offset) { _, name in
                let tag = DetailSearchTag(name: name, keyword: detail.authorSearch?.keyword,
                  filters: detail.authorSearch?.filters ?? [:])
                HStack {
                  tagRow(tag, link: detail.authorSearch?.url, isAuthor: true)
                  Spacer()
                  if !incognito { FollowButton(name: name, tr: tr) }
                }
              }
            }
            if !tags.isEmpty {
              DetailSection(title: tr("标签"), expanded: $tagsExpanded) {
                if (translationPage.override ?? automaticTranslation) && !translationObscured {
                  TagPackGuide(session: session, library: library, key: TagPackKey(source: site.key, locale: locale),
                               name: site.name ?? site.key, tr: tr)
                }
                ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                  tagRow(tag)
                }
              }
            }
            if !article.isEmpty {
              ArticleBody(session: session, library: library, site: site.key, title: detail.title,
                blocks: article, tr: tr, select: { selectedBlock = $0 })
            }
            if let work {
              if work.media == "tavern" {
                TavernResourceActions(session: session, library: library, site: site.key, item: detail, tr: tr)
                  .id(work.libraryID)
              }
              if work.contentDomain == "live", work.media == "video", site.nativeVideo {
                if recorder.contains(work.libraryID) {
                  Button(tr("停止录制")) { recorder.stop(work.libraryID) }
                    .disabled(recorder.isStopping(work.libraryID))
                } else {
                  Button(tr("开始录制")) { recorder.start(library, work: work) }
                }
                if recorder.failures.contains(work.libraryID) {
                  Text(tr("录制失败，已保存已有内容"))
                }
              }
              if work.media == "voice" {
                Button(tr(detail.voiceRoot?.type == "directory" ? "打开目录" : "播放")) {
                  browsingVoice = true
                }
              }
              if work.contentDomain == "onlineGame" && work.media == "game" {
                Button(tr("开始游戏")) { playingGame = true }
              }
              if site.gameResources {
                Button(tr("查看游戏资源")) { browsingGameResources = true }
              }
              SiteChapterDirectory(session: session, library: library, detail: detail, work: work, tr: tr,
                                   canDownload: work.media == "comic" || work.media == "novel" || work.media == "video" && site.nativeVideo) { row in
                  chapter = ChapterKey(source: site.key, workId: work.workId, chapterId: row.id)
              }
              if work.media == "comic", let first = work.chapters.first, !previewPager.items.isEmpty || previewPager.hasNext {
                DetailSection(title: tr("预览"), expanded: $previewsExpanded) {
                  let tiles = ForEach(Array(previewPager.items.enumerated()), id: \.offset) { ordinal, item in
                    let page = item.index.flatMap { $0 >= 0 ? $0 : nil } ?? ordinal
                    Button {
                      let target = work.chapters.first { $0.id == resumedChapter } ?? first
                      previewPage = page
                      chapter = ChapterKey(source: site.key, workId: work.workId, chapterId: target.id)
                    } label: {
                      VStack {
                        DetailThumbnail(session: session, library: library, source: site.key, item: item)
                        Text(String(UInt(page) + 1))
                      }
                    }.disabled(!progressReady)
                    .accessibilityLabel(tr("第 {value0} 页").replacingOccurrences(of: "{value0}", with: String(UInt(page) + 1)))
                    .onAppear {
                      if ordinal == previewPager.items.count - 1 && previewPager.automatic && previewPager.hasNext && !previewBusy && previewError == nil {
                        previewAttempt += 1
                      }
                    }
                  }
                  #if os(macOS)
                  ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 8) { tiles }
                  }.frame(height: 124)
                  #else
                  LazyVGrid(columns: [GridItem(.adaptive(minimum: 82, maximum: 140))]) { tiles }
                  #endif
                  if previewPager.hasNext {
                    if let previewError { Text(tr(previewError)) }
                    else if previewPager.nextRemotePage > 1 && !previewPager.automatic {
                      Text(tr("本页没有新增预览，可继续加载")).font(.caption).foregroundColor(.secondary)
                    }
                    Button(tr(previewError == nil ? "加载更多预览" : "重试")) {
                      previewPager.startManually()
                      previewAttempt += 1
                    }.disabled(previewBusy)
                  }
                }.task(id: previewAttempt) {
                  guard previewAttempt != lastPreviewAttempt && previewsExpanded else { return }
                  lastPreviewAttempt = previewAttempt
                  await morePreviews()
                }
              }
            }
            if site.comments && detail.allowsComments {
              DetailEntriesPanel(session: session, library: library, site: site, work: detail, kind: .comments,
                locale: locale, incognito: incognito, tr: tr, select: { relatedWork = $0 })
            }
            if site.related || !detail.recommendations.isEmpty {
              DetailEntriesPanel(session: session, library: library, site: site, work: detail, kind: .related,
                locale: locale, incognito: incognito, tr: tr, select: { relatedWork = $0 })
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .parkDismissKeyboard()
        #if os(iOS)
        .safeAreaInset(edge:.bottom,spacing:0) {
          if let work {
            VStack(spacing:4) {
              Divider()
              primaryActions(work,detail:detail)
            }.padding(.horizontal,16).padding(.bottom,6).background(.regularMaterial)
          }
        }
        #endif
        .task(id: "\(site.key)/\(locale)/\(dictionaryRevision)") {
          let result = try? await session.tagDictionary(source: site.key, locale: locale)
          if !Task.isCancelled { dictionary = result }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tagPackChanged)) { notification in
          if notification.object as? TagPackKey == TagPackKey(source: site.key, locale: locale) { dictionaryRevision += 1 }
        }
        .task(id: blurCovers ? nil : imageAttempt) {
          guard !blurCovers else { cover = nil; return }
          guard cover == nil, let url = detail.cover ?? preview?.cover, !url.isEmpty else { return }
          imageFailed = false
          do {
            let asset = try await session.siteImage(library, site: site.key, address: url)
            let pixels = try await decodedPage(asset, maxSize: 480)
            try Task.checkCancellation()
            cover = pixels
          } catch { if !Task.isCancelled { imageFailed = true } }
        }
      } else if let problem {
        Text(tr(problem))
              if problem == "这个站点需要登录后才能浏览" { Button(tr("去登录")) { showLogin = true } }
        Button(tr("重试")) { attempt += 1 }
      } else {
        ParkPlaceholder().frame(maxHeight: .infinity, alignment: .top)
      }
    }.parkPanel(item: $destination) { target in
      Group {
      switch target {
      case .similar(let source, let id, let title):
        VStack(alignment: .leading, spacing: 12) {
          Text(tr("书库中已有相似作品")).font(.headline)
          Text("「\(title)」（\(source)）")
          Button(tr("打开已有")) { destination = .existing(source: source, id: id, title: title) }
          Button(tr("仍然收藏")) { changeFavorite(to: true, checkSimilar: false) }
          Button(tr("取消")) { destination = nil }
          if saveFailed { Text(tr("保存失败，请重试")) }
        }.padding().disabled(saving).parkSheet(compact:true)
      case .existing(let source, let id, let title):
        AnyView(StoredSiteDetails(session: session, source: source, workId: id, title: title, locale: locale,
          incognito: incognito, tr: tr, back: { destination = nil }))
      case .category(let folders):
        FavoriteFolderSelection(folders: folders, saving: saving, failed: saveFailed, tr: tr,
          cancel: { destination = nil }, save: { changeFavorite(to: true, checkSimilar: false, categories: $0) }).parkSheet(compact: true)
      default: EmptyView()
      }
      }.environment(\.parkStack, false)
    }.parkRoute(item: $drillTarget) { target in
      switch target {
      case .author(let link):
        AnyView(ContentLinkDestination(session: session, library: library, site: site, address: link, locale: locale,
          incognito: incognito, tr: tr, close: { drillTarget = nil }))
      case .search(let tag):
        AnyView(SourceResults(session: session, library: library, site: site, locale: locale, incognito: incognito,
          tr: tr, startingTag: tag, close: { drillTarget = nil }))
      case .editions(let code):
        AnyView(AggregateSearchPage(session: session, locale: locale, incognito: incognito, tr: tr,
          back: { drillTarget = nil }, initialKeyword: code, category: site.category))
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 560, minHeight: 320, idealHeight: 440)
        #endif
      default: EmptyView()
      }
    }.parkRoute(item: $relatedWork) { selected in
      AnyView(SiteDetails(session: session, library: library, site: site, workId: selected.id, preview: selected,
        locale: locale, incognito: incognito, tr: tr, close: { relatedWork = nil }).id(selected.id))
    }.task(id: attempt) {
      guard detail == nil else { return }
      problem = nil
      do {
        let found: SiteWork
        if let openedDetail { found = openedDetail }
        else {
          found = try await prompt.perform {
            try await session.siteDetail(library, site: site.key, id: workId, preview: preview, confirmation: $0)
          }
        }
        let opened = try await session.openSiteWork(
          library, site: site, item: found, incognito: incognito)
        if opened.media == "article" { article = try found.articleBlocks() }
        try Task.checkCancellation()
        if let openedEvent, startChapter == nil || opened.chapters.contains(where: { $0.id == startChapter }) {
          try await session.readSubscriptionEvent(openedEvent)
        }
        work = opened
        previewPager = PreviewPager(local: found.thumbnails ?? [], remote: site.thumbnails, total: found.thumbnailsTotal)
        previewError = nil
        detail = found
        if let startChapter, work?.chapters.contains(where: { $0.id == startChapter }) == true {
          chapter = ChapterKey(source: site.key, workId: workId, chapterId: startChapter)
        }
      } catch { if !Task.isCancelled { problem = siteMessage(error) } }
    }.siteConfirmation(prompt, tr: tr)
    .parkPanel(isPresented: $showLogin) {
      SiteSettingsPage(session: session, library: library, site: site, locale: locale, tr: tr, signedIn: {
        showLogin = false; attempt += 1
      })
    }
  }

  private func remote(_ text: String) -> some View {
    RemoteText(original: text, dictionary: nil, session: session, library: library, locale: locale, page: translationPage)
  }

  private func morePreviews() async {
    previewBusy = true
    defer { previewBusy = false }
    previewError = nil
    if previewPager.appendLocal() { return }
    do {
      let batch = try await prompt.perform {
        try await session.siteThumbnails(library, site: site.key, work: workId, page: previewPager.nextRemotePage, confirmation: $0)
      }
      try Task.checkCancellation()
      previewPager.append(batch)
    } catch {
      if !Task.isCancelled { previewPager.stopAutomatic(); previewError = siteMessage(error) }
    }
  }
}

@MainActor private struct DetailTagRow: View {
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let tag: DetailSearchTag
  let locale: String
  let localText: String?
  let tr: (String) -> String
  @ObservedObject var translationPage: TranslationPage
  let isAuthor: Bool
  let canOpen: Bool
  let open: () -> Void
  @State private var translating = false
  @State private var checkingSubscription = false
  @State private var checkFailed = false
  @State private var result: String?
  @State private var failed = false
  @State private var attempt = 0
  @State private var saving = false
  @State private var status: String?

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        let label = Group {
          if isAuthor { Text(tag.name) }
          else { RemoteText(original: tag.name, dictionary: localText, session: session, library: library, locale: locale, page: translationPage) }
        }
        if canOpen { Button(action: open) { label } }
        else { label }
        Menu { actions } label: {
          Image(systemName: "ellipsis.circle")
            .accessibilityLabel(tr("更多") + " · " + tag.name)
        }.fixedSize()
      }.contextMenu { actions }.disabled(saving)
      if saving { ProgressView() }
      if let status { Text(status).font(.caption) }
      if checkFailed {
        Text(tr("部分订阅检查失败，请查看订阅状态")).font(.caption)
        Button(tr("重试")) { checkSubscription() }
      }
    }.parkPanel(isPresented: $translating) {
      VStack(alignment: .leading, spacing: 12) {
        Text(tr("划词翻译")).font(.headline)
        Text(tag.name).textSelection(.enabled)
        if localText != nil { Text(tr("词库译文")).font(.caption) }
        if let text = localText ?? result {
          Text(text).textSelection(.enabled)
          Button(tr("复制译文")) { copy(text) }
        } else if failed {
          Text(tr("翻译失败，请重试"))
          Button(tr("重试")) { attempt += 1 }
        } else { ProgressView() }
        Button(tr("关闭")) { translating = false }.keyboardShortcut(.cancelAction)
      }.padding().task(id: attempt) {
        guard localText == nil else { return }
        failed = false
        do {
          let text = try await session.translateTag(tag.name, locale: locale, library: library)
          try Task.checkCancellation()
          result = text
        } catch { if !Task.isCancelled { failed = true } }
      }
    }
  }

  @ViewBuilder private var actions: some View {
    Button(tr("复制")) {
      copy(tag.name)
      status = tr("已复制「{label}」").replacingOccurrences(of: "{label}", with: tag.name)
    }
    Button(tr("翻译")) { result = nil; failed = false; translating = true }
    if site.subscriptionUpdates {
      Button(tr("订阅此标签更新")) {
        save {
          try await session.subscribeToTag(tag, source: site.key, library: library)
          status = tr("已添加更新订阅")
          checkSubscription()
        }
      }
    }
    blockButton(tag.name, prompt: "屏蔽「{label}」")
    if !tag.namespace.isEmpty {
      blockButton(tag.namespace + ":" + tag.name, prompt: "仅屏蔽「{label}」")
    }
  }

  private func blockButton(_ entry: String, prompt: String) -> some View {
    Button(tr(prompt).replacingOccurrences(of: "{label}", with: entry)) {
      save {
        try await session.blockTag(entry)
        status = tr("已屏蔽「{label}」，列表中将隐藏带有该标签的作品").replacingOccurrences(of: "{label}", with: entry)
      }
    }
  }

  private func checkSubscription() {
    guard !checkingSubscription else { return }
    checkingSubscription = true
    checkFailed = false
    Task {
      defer { checkingSubscription = false }
      do { checkFailed = try await !session.checkSubscriptions(library, force: true) }
      catch { if !Task.isCancelled { checkFailed = true } }
    }
  }

  private func save(_ operation: @escaping @MainActor () async throws -> Void) {
    saving = true
    status = nil
    Task {
      defer { saving = false }
      do { try await operation() }
      catch { if !Task.isCancelled { status = tr("保存失败，请重试") } }
    }
  }

  private func copy(_ value: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    #else
    UIPasteboard.general.string = value
    #endif
  }
}

@MainActor private struct DetailThumbnail: View {
  let session: ProgressSession
  let library: SourceLibrary
  let source: String
  let item: SiteThumbnail
  @State private var image: CGImage?

  var body: some View {
    Group {
      if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
      else { Image(systemName: "photo").foregroundStyle(.secondary) }
    }.frame(height: 90).accessibilityHidden(true)
    .task(id: item) {
      guard image == nil else { return }
      do {
        let asset = try await session.siteImage(library, site: source, address: item.url)
        let result: CGImage
        if let width = item.width, let height = item.height, width > 0, height > 0,
          item.offsetX != nil || item.offsetY != nil {
          result = try await Task.detached {
            try withExtendedLifetime(asset) {
              let url = URL(fileURLWithPath: try asset.path())
              let box = CGRect(x: item.offsetX ?? 0, y: item.offsetY ?? 0, width: width, height: height)
              guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                    let sprite = CGImageSourceCreateImageAtIndex(source, 0, nil),
                    let tile = sprite.cropping(to: box) else { throw CocoaError(.fileReadCorruptFile) }
              return tile
            }
          }.value
        } else { result = try await decodedPage(asset, maxSize: 320) }
        try Task.checkCancellation()
        image = result
      } catch { }
    }
  }
}

@MainActor private struct ContentLinkDestination: View {
  @Environment(\.openURL) private var openURL
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let address: String
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let close: () -> Void
  @State private var target: SiteLinkTarget?
  @State private var problem: String?
  @State private var attempt = 0
  @StateObject private var prompt = SitePrompt()

  var body: some View {
    Group {
      switch target {
      #if os(iOS)
      case .external(let url):
        VStack {
          ParkHeader(title:site.name ?? site.key,backTitle:tr("返回"),back:close) { EmptyView() }
          Spacer()
          Text(url.host ?? "").font(.headline).textSelection(.enabled)
          ParkWebLink(title:tr("打开原站"),url:url,site:nil,tr:tr)
          Spacer()
        }
      #endif
      case .work(let source, let id):
        SiteDetails(session: session, library: library, site: source, workId: id, preview: nil,
          locale: locale, incognito: incognito, tr: tr, close: close)
      case .search(let source, let url):
        SourceResults(session: session, library: library, site: source, locale: locale,
          incognito: incognito, tr: tr, startingLink: url, close: close)
      default:
        VStack {
          ParkHeader(title: site.name ?? site.key, backTitle: tr("返回"), back: close) { EmptyView() }
          if let problem {
            Text(tr(problem))
            Button(tr("重试")) { attempt += 1 }
          } else { ProgressView() }
        }
      }
    }.task(id: attempt) {
      guard target == nil else { return }
      problem = nil
      do {
        let result = try await prompt.perform {
          try await session.contentLink(library, source: site, address: address, confirmation: $0)
        }
        try Task.checkCancellation()
        #if os(iOS)
        target = result
        #else
        if case .external(let url) = result {
          openURL(url) { opened in if opened { close() } else { problem = "无法打开原站" } }
        } else { target = result }
        #endif
      } catch { if !Task.isCancelled { problem = siteMessage(error) } }
    }.siteConfirmation(prompt, tr: tr)
  }
}

@MainActor private struct SiteCommentBody: View {
  let row: SiteComment
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  @State private var revealed = false
  @State private var expanded = false
  @State private var link: String?

  private var long: Bool { row.body.reduce(0) { $0 + ($1.text?.count ?? 0) } > 800 }
  private var parts: [(index: Int, text: String)] {
    var remaining = 800
    return row.body.enumerated().compactMap { index, part in
      let text = part.text ?? ""
      if expanded { return (index,text) }
      guard remaining > 0 else { return nil }
      let preview = String(text.prefix(remaining))
      remaining -= preview.count
      return (index,preview)
    }
  }
  var body: some View {
    VStack(alignment: .leading) {
      if row.spoiler == true && !revealed {
        Button(tr("显示剧透评论")) { revealed = true }
      } else {
        ForEach(parts, id: \.index) { element in
          let part = row.body[element.index]
          if part.type == "image", let address = part.url {
            ArticlePicture(session: session, library: library, site: site.key, address: address,
              title: element.text, maximum: 1000, tr: tr, openFailedImage: { link = address })
          } else if part.type == "link", let address = part.url {
            Button(element.text.isEmpty ? address : element.text) { link = address }
          } else if !element.text.isEmpty { Text(element.text) }
        }
        if long { Button(tr(expanded ? "收起" : "展开全文")) { expanded.toggle() } }
      }
    }.parkPanel(isPresented: Binding(get: { link != nil },set: { if !$0 { link = nil } })) {
      if let address = link {
        ContentLinkDestination(session: session, library: library, site: site, address: address, locale: locale,
          incognito: incognito, tr: tr, close: { link = nil })
      }
    }
  }
}

@MainActor private struct DetailEntriesPanel: View {
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let work: SiteWork
  let kind: DetailSectionKind
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let select: (SiteWork) -> Void
  var parent: SiteComment? = nil
  @State private var selectedReply: SiteComment?
  @State private var sort = "default"
  @State private var orders: [SiteCommentOrder] = []
  @State private var open = false
  @State private var entries: [DetailEntry] = []
  @State private var nextPage: Int? = 1
  @State private var cursor: PluginOptionValue?
  @State private var attempt = 0
  @State private var delivered: Int?
  @State private var loading = false
  @State private var refreshing = false
  @State private var problem: String?
  @StateObject private var prompt = SitePrompt()

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if parent == nil {
        Button(tr(kind == .comments ? "评论" : "相关作品")) { open.toggle() }
      }
      if open || parent != nil {
        VStack(alignment: .leading, spacing: 8) {
          if parent == nil && !orders.isEmpty {
            Picker(tr("排序"), selection: Binding(get: {
              sort == "default" ? orders[0].value : sort
            }, set: { value in
              sort = value
              entries.removeAll()
              nextPage = 1
              cursor = nil
              refreshing = false
              delivered = nil
              attempt += 1
            })) {
              ForEach(orders) { order in Text(tr(order.label)).tag(order.value) }
            }
          }
          ForEach(entries) { entry in
            switch entry {
            case .work(let row):
              Button { select(row) } label: { ParkResult(item: row, session: session, source: site.key) { Text(row.title) } }.buttonStyle(.plain)
            case .comment(let row):
              Divider()
              if let name = row.author?.name, !name.isEmpty {
                Label(name, systemImage: "person.crop.circle").font(.subheadline.weight(.semibold)).foregroundColor(.secondary)
              }
              SiteCommentBody(row: row, session: session, library: library, site: site, locale: locale, incognito: incognito, tr: tr)
              if row.repliesAvailable == true || row.replies?.isEmpty == false {
                Button(tr("查看回复")) { selectedReply = row }
                  .accessibilityHint(row.author?.name ?? "")
              }
            }
          }
          if loading { ProgressView() }
          else if let problem {
            Text(tr(problem))
            Button(tr("重试")) { attempt += 1 }
          } else if delivered != nil {
            if entries.isEmpty { Text(tr(kind == .comments ? "暂无评论" : "暂无内容")) }
            if nextPage != nil { Button(tr("加载更多")) { attempt += 1 } }
            if kind == .comments && (parent == nil || parent?.repliesAvailable == true) {
              Button(tr("刷新")) { refreshing = true; attempt += 1 }
            }
          }
        }.task(id: attempt) { await load() }
      }
    }.siteConfirmation(prompt, tr: tr)
    .parkPanel(item: $selectedReply) { row in
      VStack(alignment: .leading) {
        ParkSheetTitle(title: tr("查看回复"), closeLabel: tr("返回")) { selectedReply = nil }
        ScrollView {
          DetailEntriesPanel(session: session, library: library, site: site, work: work, kind: .comments,
            locale: locale, incognito: incognito, tr: tr, select: select, parent: row)
        }
      }.padding().parkSheet()
    }
  }

  private func load() async {
    guard delivered != attempt, let page = (refreshing ? 1 : nextPage) else { return }
    if let parent, delivered == nil && entries.isEmpty {
      entries = (parent.replies ?? []).map(DetailEntry.comment)
      if parent.repliesAvailable != true { nextPage = nil; delivered = attempt; return }
    }
    if kind == .related && delivered == nil {
      var seen = Set<String>()
      entries = work.recommendations.filter { seen.insert($0.id).inserted }.map(DetailEntry.work)
      if !site.related { nextPage = nil; delivered = attempt; return }
    }
    loading = true
    problem = nil
    do {
      let result = try await prompt.perform { consent in
        try await session.detailEntries(library, site: site, work: work, section: kind, page: page,
          cursor: refreshing ? nil : cursor, confirmation: consent, sort: sort, parent: parent?.id)
      }
      try Task.checkCancellation()
      if result.reset || refreshing { entries.removeAll() }
      if !result.orders.isEmpty { orders = result.orders }
      var seen = Set(entries.map(\.id))
      let fresh = result.entries.filter { seen.insert($0.id).inserted }
      entries.append(contentsOf: fresh)
      nextPage = page > 1 && fresh.isEmpty && !result.entries.isEmpty ? nil : result.nextPage
      cursor = result.cursor
      delivered = attempt
      refreshing = false
    } catch { if !Task.isCancelled { problem = siteMessage(error) } }
    if !Task.isCancelled { loading = false }
  }
}

@MainActor private struct SiteCapabilities: View {
  let session:ProgressSession
  let site:InstalledSite
  let locale:String
  let tr:(String)->String
  @Environment(\.dismiss) var dismiss
  @State private var status = "未验证"
  @State private var checking = false
  var body:some View {
    VStack {
      ParkSheetTitle(title:site.name ?? site.key,closeLabel:tr("完成")) { dismiss() }.padding(.horizontal)
      List {
        Section(tr("站点能力")) {
          if let key = site.entryFeed?.key {
            let lower = key.lowercased()
            let kind = ["rank","toplist","leaderboard"].contains(where:lower.contains) ? "排行榜" :
              ["hot","popular","trending"].contains(where:lower.contains) ? "热门" :
              ["recommend","featured","promote"].contains(where:lower.contains) ? "推荐" :
              ["latest","recent","newest"].contains(where:lower.contains) ? "最新" : "未验证"
            Label(tr(kind)+" · "+key,systemImage:"rectangle.stack")
          }
          if site.search == true { Label(tr("搜索"),systemImage:"magnifyingglass") }
          if site.detail { Label(tr("详情"),systemImage:"doc.text") }
          if site.nativeVideo { Label(tr("视频"),systemImage:"play.rectangle") }
          if site.album { Label(tr("相册"),systemImage:"photo") }
          if site.comments { Label(tr("评论"),systemImage:"bubble.left") }
          if site.subscriptionUpdates { Label(tr("订阅"),systemImage:"bell") }
          Text(tr("下载")+" · "+tr("未验证")).foregroundColor(.secondary)
        }
        Section(tr("站点账号")) {
          if site.accountRequired { Text(tr("需要登录")) }
          Text(tr(status))
          Button(tr("刷新")) {
            guard let library = InstalledSources.library else { return }
            checking = true
            Task {
              defer { checking = false }
              do {
                let settings = try await session.siteSettings(library, source:site.key,locale:locale)
                if let account = settings.account { status = account.loggedIn ? "已登录" : "未登录" }
                else { status = "未验证" }
              } catch { status = siteMessage(error) }
            }
          }.disabled(checking || !site.accountStatus || !site.enabled)
          if checking { ProgressView() }
        }
      }
    }
  }
}

@MainActor struct BatchInspection:View {
    let session:ProgressSession
    let library:SourceLibrary
    let works:[LibraryWork]?
    let tr:(String)->String
    @State private var open=false
    @State private var running=false
    @State private var results=[String]()
    @State private var total=0
    @State private var search=false
    @State private var detail=false
    @State private var failed=false
    @State private var run=0
    var body:some View {
        Button(tr("批量检测")) { open=true }
        .parkPanel(isPresented:$open,onDismiss:{ running=false; results=[]; run=0 }) {
            VStack {
                ParkSheetTitle(title:tr("批量检测"),closeLabel:tr("完成")) { open=false }.padding(.horizontal)
                List {
                    if works==nil {
                        Text(tr("全部站点")+" · "+tr("推荐"))
                        Toggle(tr("搜索")+" · "+tr("标题"),isOn:$search).disabled(running)
                        Toggle(tr("详情"),isOn:$detail).disabled(running)
                    } else { Text(tr("详情")+" · \(works?.count ?? 0)") }
                    if running {
                        ProgressView(value:Double(results.count),total:Double(max(1,total)))
                        Button(tr("停止")) { running=false; run+=1 }
                    } else {
                        Button(tr("批量检测")) { results=[]; failed=false; total=0; running=true; run+=1 }
                    }
                    if failed { Text(tr("加载失败")) }
                    Text("\(results.count) / \(total)").font(.caption)
                    ForEach(results.indices,id:\.self) { i in Text(results[i]).font(.subheadline) }
                }.parkList()
            }.task(id:run) {
                guard running else { return }
                do {
                    let sites=try await session.installedSites(library)
                    try Task.checkCancellation()
                    if let works {
                        total=works.count
                        for work in works {
                            try Task.checkCancellation()
                            var status="已跳过"
                            if sites.contains(where:{$0.key==work.source && $0.enabled && $0.unavailable != true && $0.detail}) {
                                do {
                                    _=try await session.siteDetail(library,site:work.source,id:work.workId)
                                    status="已完成"
                                } catch { status=siteMessage(error) }
                            }
                            try Task.checkCancellation()
                            results.append(work.title+" · "+work.source+"\n"+tr(status))
                            try await Task.sleep(nanoseconds:300_000_000)
                        }
                    } else {
                        total=sites.count
                        for site in sites {
                            try Task.checkCancellation()
                            let value=await inspect(site)
                            try Task.checkCancellation()
                            results.append((site.name ?? site.key)+"\n"+value)
                        }
                    }
                } catch { if !Task.isCancelled { failed=true } }
                if !Task.isCancelled { running=false }
            }
        }
    }
    private func inspect(_ site:InstalledSite) async ->String {
        guard site.enabled,site.unavailable != true,let feed=site.entryFeed else { return tr("已跳过") }
        do {
            let page=try await session.sitePage(library,site:site,keyword:"",page:1,cursor:nil,feedKey:feed.key)
            guard let first=page.items.first else { return tr("推荐")+" · "+tr("暂无内容") }
            var parts=[tr("推荐")+" · \(page.items.count)"]
            if search && site.search == true && !first.title.isEmpty && !Task.isCancelled {
                do {
                    let hits=try await session.sitePage(library,site:site,keyword:first.title,page:1,cursor:nil)
                    parts.append(tr("搜索")+" · \(hits.items.count)")
                } catch { parts.append(tr("搜索")+" · "+tr(siteMessage(error))) }
            }
            if detail && site.detail && !Task.isCancelled {
                do {
                    _=try await session.siteDetail(library,site:site.key,id:first.id,preview:first)
                    parts.append(tr("详情")+" · "+tr("已完成"))
                } catch { parts.append(tr("详情")+" · "+tr(siteMessage(error))) }
            }
            return parts.joined(separator:"  ")
        } catch { return tr("推荐")+" · "+tr(siteMessage(error)) }
    }
}
