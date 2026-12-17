import AVFoundation
import ParkCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct ChartPage: View {
  let session: ProgressSession
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  @State private var charts: [SiteChart]?
  @State private var active: SiteChart?
  @State private var failedBoard: SiteChart?
  @State private var settings: ChartSettings?
  @State private var busy = false
  @State private var error: String?
  @State private var attempt = 0

  var body: some View {
    VStack(alignment: .leading) {
      ParkHeader(title: tr("作品排行"), backTitle: tr("返回"), back: back) { EmptyView() }
      if let error {
        ParkEmptyState(icon:"exclamationmark.triangle", title:tr(error),
                       actionTitle:tr("重试"), action:{ attempt += 1 }).frame(maxHeight:.infinity)
      } else if let charts, charts.isEmpty || active == nil {
        ParkEmpty(title:tr("暂无可用排行榜"),symbol:"chart.bar").frame(maxHeight:.infinity)
      }
      else if let charts, let active, let settings, let library = InstalledSources.library {
        if let failedBoard {
          Button { select(failedBoard) } label: {
            Label(tr("保存失败，请重试"),systemImage:"arrow.clockwise")
          }.buttonStyle(ParkActionStyle(kind:.secondary)).padding(.horizontal).disabled(busy)
        }
        ParkFilterStrip {
          Group {
            choice(categoryName(active.category), charts.map(\.category), categoryName) { select(settings.board(in: charts, category: $0)) }
            let rows = charts.filter { $0.category == active.category }
            choice(sectionName(active.section), rows.map(\.section), sectionName) { select(settings.board(in: charts, category: active.category, section: $0)) }
            let group = rows.filter { $0.section == active.section }
            choice(kindName(active.kind), group.map(\.kind), kindName) { select(settings.board(in: charts, category: active.category, section: active.section, kind: $0)) }
            Menu(boardLabel(active)) {
              ForEach(group.filter { $0.kind == active.kind }) { board in
                Button(boardLabel(board)) { select(board) }
              }
            }
          }.disabled(busy)
        }
        ChartResults(session: session, library: library, chart: active, charts: charts,
                     locale: locale, incognito: incognito, tr: tr, settings: settings) { self.settings = $0 }
          .id(active.id)
      } else { ParkLoading(fullPage:true) }
    }
    .task(id: attempt) {
      guard charts == nil else { return }
      error = nil
      do {
        guard let library = InstalledSources.library else { throw SiteReadError.malformed }
        async let preferences = session.chartSettings()
        let boards = try await session.charts(library, locale: locale)
        let saved = try await preferences
        try Task.checkCancellation()
        charts = boards; settings = saved; active = saved.board(in: boards); error = nil
      } catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }
  }

  private func select(_ board: SiteChart?) {
    guard let board, !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do { settings = try await session.rememberChart(board); active = board; failedBoard = nil }
      catch { failedBoard = board }
    }
  }
  private func boardLabel(_ board: SiteChart) -> String { (board.site.name ?? board.site.key) + " · " + board.label }
  private func choice(_ title: String, _ keys: [String], _ label: @escaping (String) -> String,
                      _ change: @escaping (String) -> Void) -> some View {
    var seen = Set<String>()
    let values = keys.filter { seen.insert($0).inserted }
    return Menu(title) { ForEach(values, id: \.self) { key in Button(label(key)) { change(key) } } }
  }
  private func sectionName(_ id: String) -> String { tr(id == "market" ? "市场排行榜" : "站点排行榜") }
  private func kindName(_ id: String) -> String { tr(["work":"作品榜","seller":"卖家榜","actress":"女优榜","genre":"分类榜"][id] ?? id) }
  private func categoryName(_ id: String) -> String {
    tr(["feed":"吃瓜","gallery":"三次元美图","illustration":"二次元美图","doujin":"本子","anime":"里番",
        "jav":"JAV","adult":"成人视频","shortvideo":"短视频","aiDrama":"AI短剧","recording":"录播",
        "live":"直播","asmr":"音声","novel":"小说","tavern":"酒馆","onlineGame":"在线游戏","game":"游戏资源","other":"创作社区"][id] ?? id)
  }
}

@MainActor private struct WebsiteDirectory: View {
  let session: ProgressSession
  let locale: String
  let tr: (String) -> String
  let close: () -> Void
  @State private var adult = true

  var body: some View {
    VStack(spacing: 12) {
      ParkSheetTitle(title: tr("网站统计"), closeLabel: tr("完成"), close: close).padding(.horizontal)
      Picker(tr("分类"), selection: $adult) {
        Text(tr("成人网站")).tag(true)
        Text(tr("其他行业")).tag(false)
      }.pickerStyle(.segmented).padding(.horizontal)
      WebsiteSection(session: session, adult: adult, locale: locale, tr: tr).id(adult)
    }
  }
}

@MainActor private struct WebsiteSection: View {
  let session: ProgressSession
  let adult: Bool
  let locale: String
  let tr: (String) -> String
  @State private var page: WebsitePage?
  @State private var rows: [WebsiteRank] = []
  @State private var sites: [InstalledSite] = []
  @State private var endpoint = ""
  @State private var approved = false
  @State private var importing = false
  @State private var clearing = false
  @State private var editing = false
  @State private var error: String?
  @State private var job: Task<Void, Never>?

  var body: some View {
    VStack(spacing: 8) {
      if let page, !page.options.isEmpty {
        ParkFilterStrip {
          filter(page, "分类", \.category, category)
          filter(page, "地区", \.region, region)
          filter(page, "统计月份", \.period, { $0 })
          filter(page, "来源", \.provider, { $0 })
        }.disabled(job != nil)
      }
      if job != nil {
        HStack {
          ProgressView()
          Button(tr("取消")) { job?.cancel() }.buttonStyle(ParkActionStyle(kind:.quiet))
        }.frame(maxWidth:.infinity)
      }
      List {
        Section {
          DisclosureGroup(isExpanded: $editing) {
            controls
          } label: {
            Label(tr("导入") + " / " + tr("刷新"), systemImage: "arrow.triangle.2.circlepath")
          }
          if let error {
            Text(tr(error)).foregroundColor(.orange)
          } else if let code = page?.last, ["network","parse","storage","rejected"].contains(code) {
            Text(tr("最近同步失败")).foregroundColor(.orange)
          }
          if let updated = rows.map(\.date).max() {
            Text(tr("已缓存") + " · " + tr("最近更新") + " " + updated.formatted(date: .abbreviated, time: .shortened))
              .font(.caption).foregroundColor(.secondary)
          }
        }
        if rows.isEmpty && job == nil {
          if error == nil { ParkEmpty(title:tr("没有匹配的统计数据"),symbol:"chart.bar") }
          if page == nil { Button(tr("重试")) { start() } }
          else if page?.options.isEmpty == false { Button(tr("全部")) { start(filters: WebsiteFilters()) } }
        }
        ForEach(rows) { item in rankRow(item) }
        if page?.more == true {
          Button(tr("加载更多")) { start(filters: page?.filters, more: true) }.disabled(job != nil)
        }
        if page?.options.isEmpty == false || page?.last != nil {
          Button(tr("清空"), role: .destructive) { clearing = true }.disabled(job != nil)
        }
      }.parkList().parkDismissKeyboard()
    }
    .onAppear { if page == nil { start() } }
    .task(id: rows.isEmpty) {
      // Manifest discovery may be slow on first launch. Keep filtering and paging independent.
      guard !rows.isEmpty, sites.isEmpty, let library = InstalledSources.library,
            let installed = try? await session.installedSites(library), !Task.isCancelled else { return }
      sites = installed
    }
    .onDisappear { job?.cancel() }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .html]) { result in
      switch result {
      case .success(let url): start(input: .file(url))
      case .failure(let failure): error = siteMessage(failure)
      }
    }
    .confirmationDialog(tr("清空当前分区的快照、历史和筛选偏好？"), isPresented: $clearing, titleVisibility: .visible) {
      Button(tr("清空"), role: .destructive) { start(clear: true) }
      Button(tr("取消"), role: .cancel) {}
    }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("仅导入已获展示和本地保存许可的统计快照。")).font(.footnote).foregroundColor(.secondary)
      Toggle(tr("我有权获取、展示并在本机保留历史快照"), isOn: $approved).font(.subheadline)
      Button(tr("本地导入") + " · JSON / HTML") { importing = true }.disabled(!approved)
      TextField(tr("授权快照地址（不含凭据）"), text: $endpoint)
        .textFieldStyle(.roundedBorder).disableAutocorrection(true)
        #if os(iOS)
        .keyboardType(.URL).textInputAutocapitalization(.never)
        #endif
      Button(tr("刷新")) {
        guard let library = InstalledSources.library else { error = "站点加载失败"; return }
        start(input: .remote(endpoint.trimmingCharacters(in: .whitespacesAndNewlines), library))
      }.disabled(!approved || endpoint.isEmpty)
    }.disabled(job != nil).buttonStyle(.bordered)
  }

  private func filter(_ page: WebsitePage, _ title: String, _ key: WritableKeyPath<WebsiteFilters, String>,
                      _ name: @escaping (String) -> String) -> some View {
    let values = Set(page.options.map { $0[keyPath: key] }).sorted()
    let current = page.filters[keyPath: key]
    let fallback = tr(title == "统计月份" ? "最新" : "全部")
    return Menu(tr(title) + " · " + (current.isEmpty ? fallback : name(current))) {
      ForEach([""] + values, id: \.self) { value in
        Button {
          var next = page.filters
          next[keyPath: key] = value
          start(filters: next)
        } label: {
          let text = value.isEmpty ? fallback : name(value)
          if value == current { Label(text, systemImage: "checkmark") } else { Text(text) }
        }
      }
    }
  }

  private func region(_ value: String) -> String {
    value == "global" ? tr("全球") : Locale(identifier: locale).localizedString(forRegionCode: value) ?? value
  }

  private func category(_ value: String) -> String {
    tr(["adult":"成人网站", "adult_video":"成人视频", "adult_audio":"成人音频", "adult_comics":"成人漫画",
        "adult_fiction":"成人小说", "science":"科学", "education":"教育", "reference":"参考资料"][value] ?? value)
  }

  private func rankRow(_ row: WebsiteRank) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        Text("#" + String(row.rank)).font(.headline.monospacedDigit()).foregroundColor(.accentColor)
        Text(verbatim: row.domain).font(.headline)
        Spacer(minLength: 4)
        if let delta = row.change {
          Text(delta == 0 ? "–" : (delta > 0 ? "↑ " : "↓ ") + String(abs(delta)))
            .font(.subheadline.monospacedDigit()).foregroundColor(.secondary)
        }
      }
      Text([category(row.category), region(row.region), row.period, row.provider].joined(separator: " · "))
        .font(.caption).foregroundColor(.secondary)
      if row.stale(at: Date()) {
        Label(tr("数据可能已过期"), systemImage: "clock").font(.caption).foregroundColor(.orange)
      }
      if let site = sites.first(where: { $0.matchesWebsite(row.domain) }) {
        Label(site.name ?? site.key, systemImage: "puzzlepiece.extension").font(.caption)
      }
    }.padding(.vertical, 3)
  }

  private func start(filters: WebsiteFilters? = nil, more: Bool = false,
                     input: ProgressSession.StatisticsInput? = nil, clear: Bool = false) {
    guard job == nil else { return }
    error = nil
    job = Task {
      defer { job = nil }
      do {
        if clear {
          try await session.clearStatistics(adult: adult)
          rows = []; page = nil; endpoint = ""; approved = false
        }
        if let input {
          try await session.syncStatistics(adult: adult, input: input, approved: approved)
          editing = false
        }
        let next = try await session.websitePage(adult: adult, filters: filters, offset: more ? UInt32(rows.count) : 0)
        try Task.checkCancellation()
        page = next
        if more {
          let known = Set(rows.map(\.id))
          rows += next.rows.filter { !known.contains($0.id) }
        } else { rows = next.rows }
        if next.options.isEmpty { editing = true }
      } catch {
        guard !Task.isCancelled else { return }
        switch error {
        case SourceFailure.Parse: self.error = "快照格式或分类不匹配"
        case SourceFailure.Configuration: self.error = "地址不可用"
        default: self.error = siteMessage(error)
        }
      }
    }
  }
}

@MainActor private struct ChartResults: View {
  @Environment(\.openURL) private var openURL
  let session: ProgressSession
  let library: SourceLibrary
  let chart: SiteChart
  let charts: [SiteChart]
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let settings: ChartSettings
  let saved: (ChartSettings) -> Void
  @StateObject private var prompt = SitePrompt()
  @State private var definitions: [PluginOption]?
  @State private var values: [String: PluginOptionValue] = [:]
  @State private var rows = [SiteWork]()
  @State private var candidates = [InstalledSite]()
  @State private var searchSites = [InstalledSite]()
  @State private var checks = [String:ChartCheck]()
  @State private var checking:SiteWork?
  @State private var remaining=[SiteWork]()
  @State private var verifyPlayback=false
  @State private var playableOnly=false
  @AppStorage("park.verified.v1") private var verifiedData=Data()
  @AppStorage("park.search.aliases") private var aliasData=Data()
  @Environment(\.scenePhase) private var phase
  private func cancelCheck() { remaining=[]; checking=nil }
  private func beginBatch() {
    let batch=Array(rows.filter { row in
      checks[row.id] == nil || (verifyPlayback && checks[row.id]?.verified == false)
    }.prefix(5))
    remaining=Array(batch.dropFirst()); checking=batch.first
  }
  @State private var resolved:ChartSource?
  @State private var resolvedOnly = false
  @State private var localOnly = false
  @State private var offline = Set<String>()
  private var videoSites:[InstalledSite] { searchSites.filter { $0.nativeVideo && $0.detail } }
  private func downloaded(_ row:SiteWork)->Bool {
    offline.contains(resourceIdentity(row.rankingKeyword)) || offline.contains(resourceIdentity(row.title))
  }
  private var matchingRows:[SiteWork] {
    rows.filter { (!playableOnly || checks[$0.id]?.found.contains(where:{$0.playable})==true) && (!resolvedOnly || checks[$0.id]?.found.isEmpty == false) && (!localOnly || downloaded($0)) }
  }
  @State private var cursor: String?
  @State private var offset = 0
  @State private var page = 1
  @State private var more = true
  @State private var loading = true
  @State private var error: String?
  @State private var revision = 0
  @State private var saveData = true
  @State private var automatic = true
  @StateObject private var pull = ParkPull()
  @State private var refreshing = false
  @State private var expanded=Set<String>()
  @State private var revealBlocked=false
  @State private var confirmReveal=false
  @State private var search: String?
  @State private var work: String?
  @State private var info: SiteWork?
  @State private var filters = false
  @Environment(\.parkStack) private var nativeBar
  @State private var deliveredRevision: Int?
  @State private var configuring = false
  @State private var committing = false

  var body: some View {
    ParkDrill(presented: search != nil || work != nil || info != nil || resolved != nil,
              pop: { search = nil; work = nil; info = nil; resolved = nil },
              destinationTitle: search == nil ? tr("详情") : tr("搜索")) {
      List {
        if !incognito && chart.kind=="work" {
          VerifiedChart(session:session,locale:locale,tr:tr,data:$verifiedData)
        }
        if !chart.metric.isEmpty { Text(chart.metric) }
        Button(tr(revealBlocked ? "隐藏已屏蔽内容":"显示已屏蔽内容")) {
          if revealBlocked { setReveal(false) } else { confirmReveal=true }
        }.disabled(loading)
        HStack {
          if let definitions, !definitions.isEmpty { Button(tr("筛选")) { filters = true } }
          Spacer()
          Button { configuring = true } label: { Label(tr("排行榜配置"), systemImage: "slider.horizontal.3") }
        }.buttonStyle(.borderless)
        if chart.kind == "work" {
          if !videoSites.isEmpty {
            Toggle(tr("仅看已解析"),isOn:$resolvedOnly)
            Toggle(tr("播放验证"),isOn:$verifyPlayback).disabled(checking != nil)
            if verifyPlayback {
              Toggle(tr("播放验证")+" · "+tr("已完成"),isOn:$playableOnly)
            } else {
              Text(tr("检查首集，未验证播放和下载。")).font(.caption).foregroundColor(.secondary)
            }
            if checking != nil {
              HStack {
                ProgressView()
                Text(checking?.title ?? "").lineLimit(1)
                Spacer()
                Button(tr("停止")) { cancelCheck() }.buttonStyle(.borderless)
              }
            } else {
              Button(tr("批量检查")+" · "+tr("仅检查前五项")) { beginBatch() }
                .disabled(!rows.contains { checks[$0.id]==nil || (verifyPlayback && checks[$0.id]?.verified == false) })
            }
          }
          if !incognito && !offline.isEmpty { Toggle(tr("仅显示已下载"),isOn:$localOnly) }
          if matchingRows.isEmpty && !rows.isEmpty { Text(tr("没有结果")) }
        }
        ForEach(matchingRows) { row in
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment:.top,spacing:12) {
              if let rank = row.rankingPosition { Text(String(rank)).font(.headline.monospacedDigit()).foregroundColor(.accentColor)
                .frame(minWidth: 32, minHeight: 32).background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9)) }
              if let own = chart.workID(for: row) { Button(row.title) { work = own } }
              else if chart.kind == "seller" { Text(row.title) }
              else { Button(row.title) { search = row.rankingKeyword } }
            }.font(.headline).buttonStyle(.plain).frame(minHeight:44)
            if let description = row.description, !description.isEmpty {
              Button(description) {
                if !expanded.insert(row.id).inserted { expanded.remove(row.id) }
              }.buttonStyle(.plain).lineLimit(expanded.contains(row.id) ? nil : 2)
            }
            if let authors = row.authors, !authors.isEmpty {
              Label(authors.prefix(3).joined(separator:" · "),systemImage:"person").font(.caption).foregroundColor(.secondary)
            }
            if chart.kind == "work" {
              if downloaded(row) { Label(tr("已下载")+" · "+tr("匹配结果"),systemImage:"arrow.down.circle").font(.caption) }
              if !videoSites.isEmpty { checkActions(row) }
              else if !chart.site.isBrowsableSite { Text(tr("仅资料")).font(.caption).foregroundColor(.secondary) }
            }
            ParkFilterStrip {
            if chart.kind == "work" {
              Button { search = row.rankingKeyword } label: { Label(tr("查找资源"),systemImage:"magnifyingglass") }.buttonStyle(.borderless)
            }
            if chart.kind == "work" && !candidates.isEmpty { Button(tr("详情")) { info = row }.buttonStyle(.borderless) }
            if let url = row.rankingLink {
              ParkWebLink(title:tr("打开原站"),url:url,site:chart.owns(url) && !incognito ? chart.site.key : nil,tr:tr)
            }
          }
          }.padding(.vertical, 5)
        }
        if let error { Text(tr(error)); Button(tr("重试")) { revision += 1 } }
        else if loading {
          if rows.isEmpty { ParkPlaceholder(label:tr("加载中…")).listRowBackground(Color.clear) }
          else if pull.ticket == nil { ParkLoading() }
        }
        else if more {
          ParkNextPage(tr:tr,automatic:automatic && !resolvedOnly && !localOnly && !saveData && !rows.isEmpty && search == nil && info == nil && work == nil) {
            guard !loading else { return }
            loading = true
            revision += 1
          }.id(page)
        }
        else if rows.isEmpty { ParkEmpty(title:tr("暂无内容"),symbol:"chart.bar") }
      }.parkList().refreshable {
        guard !loading else { return }
        refreshing = true; loading = true; revision += 1
        await pull.wait(for: revision)
      }
    } next: {
      if let resolved {
        SiteDetails(session:session,library:library,site:resolved.site,workId:resolved.item.id,
                    preview:resolved.item,locale:locale,incognito:incognito,tr:tr) { self.resolved = nil }
      } else if let search {
        AggregateSearchPage(session: session, locale: locale, incognito: incognito, tr: tr, back: { self.search = nil },
                            initialKeyword: search, category: chart.category, preferred: settings.searchSources?[chart.category])
      } else if let work {
        SiteDetails(session: session, library: library, site: chart.site, workId: work, preview: nil,
                    locale: locale, incognito: incognito, tr: tr) { self.work = nil }
      } else if let info {
        ChartInformation(session: session, library: library, chart: chart, row: info, sites: candidates,
                         preferred: settings.detailSources?[chart.category], locale: locale,
                         incognito: incognito, tr: tr) { self.info = nil }
      }
    }.onChange(of:phase) { if $0 != .active { cancelCheck() } }
     .onChange(of:verifyPlayback) { if !$0 { playableOnly=false } }
     .onDisappear { pull.finish(); cancelCheck() }
     .task(id:checking?.id) {
      guard let row = checking else { return }
      let aliases = incognito ? [] : QueryAlias.find(row.rankingKeyword,in:aliasData) + QueryAlias.find(row.title,in:aliasData)
      let value = await ChartCheck.probe(row,sites:videoSites,session:session,library:library,aliases:aliases,verify:verifyPlayback)
      guard !Task.isCancelled, checking?.id == row.id else { return }
      if !incognito && value.verified {
        var saved=VerifiedRecord.read(verifiedData)
        saved.removeAll { $0.chart==chart.id && $0.row==row.id }
        let rank=(rows.firstIndex(where:{$0.id==row.id}) ?? 0)+1
        for hit in value.found where hit.playable {
          saved.insert(VerifiedRecord(chart:chart.id,label:chart.localized(chart.label),row:row.id,rank:rank,
            source:hit.site.key,work:hit.item.id,title:hit.item.title,time:Date()),at:0)
        }
        if let bytes=try? JSONEncoder().encode(Array(saved.prefix(200))) { verifiedData=bytes }
      }
      checks[row.id] = value; checking = remaining.isEmpty ? nil : remaining.removeFirst()
    }.task {
      guard !incognito, chart.kind == "work", let items = try? await session.libraryWorks() else { return }
      offline = Set(items.filter { $0.downloaded && !$0.invalidDownload && !$0.chapters.isEmpty && $0.pendingDeletion == nil }
        .flatMap { [resourceIdentity($0.title),resourceIdentity($0.workId)] }.filter { $0.count >= 4 })
    }.task(id: revision) { [revision] in
      defer { pull.finish(revision) }
      guard self.revision == revision, deliveredRevision != revision else { return }
      loading = true; error = nil
      defer { if !Task.isCancelled { loading = false } }
      do {
        if definitions == nil {
          async let available = session.searchScope(library, category: chart.category)
          candidates = try await session.chartDetailSites(library, chart: chart, charts: charts).filter { $0.enabled }
          let scope = try await available
          searchSites = scope.sites.filter { !scope.excluded.contains($0.key) }
          let defs = try await prompt.perform { try await session.chartOptions(library, chart: chart, confirmation: $0) }
          let resolved = settings.values(for: chart, definitions: defs)
          if settings.selected != chart.id || settings.options?[chart.id] != resolved {
            saved(try await session.rememberChart(chart, values: resolved))
          }
          try Task.checkCancellation()
          let privacy = try? await session.privacySettings()
          try Task.checkCancellation()
          saveData = privacy == nil || (privacy?.dataSavingMode ?? "off") != "off"
          definitions = defs; values = resolved
        }
        let reset = refreshing
        let result = try await prompt.perform {
          try await session.chartPage(library, chart: chart, page: reset ? 1 : page, offset: reset ? 0 : offset, cursor: reset ? nil : cursor, values: values, confirmation: $0, revealBlocked: revealBlocked)
        }
        try Task.checkCancellation()
        guard self.revision == revision else { return }
        if reset { cancelCheck(); playableOnly = false; checks = [:]; resolvedOnly = false; localOnly = false; rows = []; offset = 0; page = 1; refreshing = false }
        let before = rows.count
        var ids = Set(rows.map(\.id))
        rows.append(contentsOf: result.items.filter { ids.insert($0.id).inserted })
        automatic = rows.count > before && page % 5 != 0
        deliveredRevision = revision
        cursor = result.cursor; more = result.hasNext; offset += result.receivedCount; page += 1
      } catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }.siteConfirmation(prompt, tr: tr)
    .alert(tr("内容已屏蔽"), isPresented:$confirmReveal) {
      Button(tr("取消"), role:.cancel) {}
      Button(tr("继续")) { setReveal(true) }
    }
    .parkPanel(isPresented: $filters) {
      PluginFilterForm(localize: chart.localized, definitions: definitions ?? [], values: values, tr: tr) { next, _, _, _ in
        let state = try await session.rememberChart(chart, values: next)
        saved(state); checks = [:]; cancelCheck(); playableOnly = false; resolvedOnly = false; localOnly = false; refreshing = false; values = next; page = 1; offset = 0; cursor = nil; rows = []; more = true; revision += 1
      }
    }
    .parkPanel(isPresented: $configuring) {
      VStack(alignment: .leading, spacing: 0) {
        ParkSheetTitle(title: tr("排行榜配置"), closeLabel: tr("完成")) { configuring = false }.padding(.horizontal)
        Form {
        Section {
        Menu(tr("详情站点")) {
          Button(tr("源站优先")) { configure(detail: "") }
          ForEach(candidates) { site in Button(site.name ?? site.key) { configure(detail: site.key) } }
        }
        Text(candidates.first { $0.key == settings.detailSources?[chart.category] }?.name ?? tr("源站优先"))
        }
        Section {
        Menu(tr("搜索站点")) {
          Button(tr("全部")) { configure(search: "") }
          Button(tr("域首选项")) { configure(search: "preferred") }
          ForEach(searchSites) { site in Button(site.name ?? site.key) { configure(search: site.key) } }
        }
        let chosen = settings.searchSources?[chart.category]
        Text(searchSites.first { $0.key == chosen }?.name ?? tr(chosen == "preferred" ? "域首选项" : "全部"))
        if let error { Text(tr(error)) }
        }
        }
      }.padding(.top).disabled(committing).interactiveDismissDisabled(committing).parkSheet(compact: true)
    }
  }

  @ViewBuilder private func checkActions(_ row:SiteWork)->some View {
    HStack {
      if checking?.id == row.id {
        ProgressView()
        Button(tr("取消")) { cancelCheck() }.buttonStyle(.borderless)
      } else {
        Button(tr(checks[row.id] == nil ? "检查线路" : "重试")) { checking = row }
          .buttonStyle(.borderless).disabled(checking != nil)
      }
      if let result = checks[row.id] {
        if result.found.isEmpty && result.errors.isEmpty { Text(tr("没有结果")).foregroundColor(.secondary) }
        if !result.found.isEmpty { Text(tr("已解析线路")+" · \(result.found.count)").foregroundColor(.green) }
      }
    }.font(.subheadline)
    if let result = checks[row.id] {
      ForEach(result.found,id:\.site.key) { hit in
        Button { resolved = hit } label: {
          Label((hit.site.name ?? hit.site.key)+" · "+hit.item.title,systemImage:hit.playable ? "checkmark.circle.fill" : "play.rectangle")
        }.buttonStyle(.borderless).font(.subheadline)
      }
      ForEach(result.errors.keys.sorted(),id:\.self) { name in
        Text(name+" · "+tr(result.errors[name] ?? "未验证")).font(.caption).foregroundColor(.secondary)
      }
    }
  }

  private func setReveal(_ value:Bool){
    revealBlocked=value;rows=[];expanded=[];page=1;offset=0;cursor=nil;more=true;refreshing=true;revision+=1
  }

  private func configure(search: String? = nil, detail: String? = nil) {
    guard !committing else { return }
    committing = true
    Task {
      defer { committing = false }
      do {
        saved(try await session.rememberChart(chart, searchSite: search, detailSite: detail))
        configuring = false
      } catch { self.error = "保存失败，请重试" }
    }
  }
}

@MainActor struct PluginFilterForm: View {
  let localize: (String) -> String
  let definitions: [PluginOption]
  @State var values: [String: PluginOptionValue]
  let tr: (String) -> String
  var query: ((PluginOption, [String: PluginOptionValue]) -> SiteFilterQuery?)? = nil
  var load: ((SiteFilterQuery) async throws -> [PluginOption.Choice])? = nil
  var commonRules: [String: SiteCommonRule] = [:]
  var sharedDimensions: Set<String> = []
  @State var limits: [String: [String: String]] = [:]
  var allowsDates = false
  @State var dates: ClosedRange<Date>? = nil
  @State var remember: Bool? = nil
  let apply: ([String: PluginOptionValue], [String: [String: String]], ClosedRange<Date>?, Bool?) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var active: String?
  @State private var choices: [SiteFilterQuery: [PluginOption.Choice]] = [:]
  @State private var expiry: [SiteFilterQuery: Date] = [:]
  @State private var busy = false
  @State private var failed = false

  private func change(_ option: PluginOption, _ value: PluginOptionValue) {
    guard values[option.key] != value else { return }
    SiteBrowseOptions.reset([option.key], in: definitions, values: &values)
    values[option.key] = value
  }

  private func pick(_ option: PluginOption, _ choice: PluginOption.Choice, remote: Bool) -> some View {
    let selected = values[option.key]
    let members: [PluginOptionValue] = { if case .list(let group) = selected { return group }; return [] }()
    return Button {
      if option.type == "multi" {
        change(option, .list(members.contains(choice.value) ? members.filter { $0 != choice.value } : members + [choice.value]))
      } else { change(option, choice.value) }
    } label: {
      HStack {
        Text(remote ? choice.label : localize(choice.label)); Spacer()
        if selected == choice.value || members.contains(choice.value) { Image(systemName: "checkmark") }
      }
    }
  }

  @ViewBuilder private func commonFields(_ dimensions: [String]) -> some View {
    let labels = ["pages": "页数", "likes": "点赞数", "duration": "时长", "score": "评分", "favorites": "收藏数"]
    ForEach(dimensions, id: \.self) { dimension in
      if let rule = commonRules[dimension], let label = labels[dimension] {
        VStack(alignment: .leading) {
          Text(tr(label)).font(.headline)
          ForEach(["min", "max"].filter(rule.range.contains), id: \.self) { key in
            TextField(tr(key == "min" ? "最小值" : "最大值"), text: Binding(
              get: { limits[dimension]?[key] ?? "" },
              set: { limits[dimension, default: [:]][key] = $0 }))
          }
          if !rule.sort.isEmpty {
            Picker(tr("排序"), selection: Binding(get: { limits[dimension]?["order"] ?? "" }, set: { order in
              if !order.isEmpty {
                for other in SiteCommonRule.dimensions where other != dimension { limits[other]?["order"] = nil }
              }
              limits[dimension, default: [:]]["order"] = order
            })) {
              Text(tr("不限")).tag("")
              if rule.sort.contains("asc") { Text(tr("升序")).tag("asc") }
              if rule.sort.contains("desc") { Text(tr("降序")).tag("desc") }
            }
          }
        }
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      ParkSheetTitle(title: tr("筛选"), closeLabel: tr("取消")) { dismiss() }.padding(.horizontal)
      List {
        if allowsDates {
          if let dates {
            DatePicker(tr("开始日期"), selection: Binding(get: { dates.lowerBound }, set: {
              self.dates = Calendar(identifier: .gregorian).startOfDay(for: $0)...dates.upperBound
            }), in: ...dates.upperBound, displayedComponents: .date)
            DatePicker(tr("结束日期"), selection: Binding(get: { dates.upperBound }, set: {
              self.dates = dates.lowerBound...Calendar(identifier: .gregorian).startOfDay(for: $0)
            }), in: dates.lowerBound..., displayedComponents: .date)
            Button(tr("清除日期")) { self.dates = nil }
          } else {
            Button(tr("日期范围")) {
              let today = Calendar(identifier: .gregorian).startOfDay(for: Date())
              dates = today...today
            }
          }
        }
        ForEach(definitions) { option in
          let label = localize(option.label ?? option.key)
          Section(header: Text(label)) {
            if option.dynamic == true, let query, let load {
              let request = query(option, values)
              Button(label) { active = active == option.key ? nil : option.key }.disabled(request == nil)
              if active == option.key, let request {
                RemoteFilterChoices(load: {
                  if let cached = choices[request], let end = expiry[request], end > Date() { return cached }
                  let rows = try await load(request)
                  try Task.checkCancellation()
                  choices[request] = rows
                  expiry[request] = Date().addingTimeInterval(120)
                  return rows
                }, tr: tr) { row in pick(option, row, remote: true) }.id(request)
              }
            } else if let options = option.values, !options.isEmpty {
              ForEach(options, id: \.value) { pick(option, $0, remote: false) }
            } else if option.type == "switch" {
              Toggle(label, isOn: Binding(get: { values[option.key] == .flag(true) }, set: { change(option, .flag($0)) }))
            } else if option.type != "select" && option.type != "multi" {
              let text = Binding<String>(get: {
                switch values[option.key] {
                case .text(let s): return s
                case .number(let n): return NSDecimalNumber(decimal: n).stringValue
                default: return ""
                }
              }, set: { change(option, .text($0)) })
              if option.type == "password" || option.secret == true { SecureField(label, text: text) }
              else { TextField(label, text: text) }
            }
          }
        }
        let dimensions = SiteCommonRule.dimensions.filter { commonRules[$0] != nil }
        commonFields(dimensions.filter { !sharedDimensions.contains($0) })
        let shared = dimensions.filter(sharedDimensions.contains)
        if !shared.isEmpty { Section(header: Text(tr("通用筛选"))) { commonFields(shared) } }
        if remember != nil {
          Toggle(tr("记住筛选项"), isOn: Binding(get: { remember == true }, set: { remember = $0 }))
        }
      }
      if failed { Text(tr("保存失败，请重试")) }
      Divider()
      HStack {
        Button(tr("取消")) { dismiss() }
        Button(tr("重置")) {
          active = nil
          values = SiteBrowseOptions.defaults(definitions)
          dates = nil
          limits = [:]
          if remember != nil { remember = false }
          failed = false
        }
        Button(tr("应用")) {
          busy = true
          Task {
            defer { busy = false }
            do {
              var next = values
              for option in definitions where option.type == "number" {
                if case .text(let input) = next[option.key] {
                  if input.isEmpty { next[option.key] = option.defaultValue; continue }
                  let n = try SiteCommonRule.number(input)
                  guard option.min.map({ n >= $0 }) ?? true,
                        option.max.map({ n <= $0 }) ?? true else { throw SiteReadError.malformed }
                  next[option.key] = .number(n)
                }
              }
              _ = try SiteCommonRule.validated(limits, rules: commonRules)
              try await apply(next, limits, dates, remember); dismiss()
            } catch { failed = true }
          }
        }.buttonStyle(.borderedProminent).controlSize(.large)
      }.padding(.horizontal).padding(.vertical, 8)
    }.padding(.top).disabled(busy).interactiveDismissDisabled(busy).parkSheet()
  }
}

@MainActor private struct RemoteFilterChoices<Choice: View>: View {
  let load: () async throws -> [PluginOption.Choice]
  let tr: (String) -> String
  @ViewBuilder let choice: (PluginOption.Choice) -> Choice
  @State private var rows: [PluginOption.Choice]?
  @State private var failed = false
  @State private var attempt = 0

  var body: some View {
    Group {
      if let rows {
        if rows.isEmpty { Text(tr("暂无内容")) }
        ForEach(rows, id: \.value) { choice($0) }
      } else if failed { Button(tr("重试")) { attempt += 1 } }
      else { ParkLoading() }
    }.task(id: attempt) {
      failed = false
      do {
        let found = try await load()
        try Task.checkCancellation()
        rows = found
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

@MainActor private struct ChartInformation: View {
  let session: ProgressSession
  let library: SourceLibrary
  let chart: SiteChart
  let row: SiteWork
  let sites: [InstalledSite]
  let preferred: String?
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  @StateObject private var prompt = SitePrompt()
  @State private var choice: String?
  @State private var references = [ChartReference]()
  @State private var works = [SiteWork]()
  @State private var detail: ChartReference?
  @State private var work: String?
  @State private var selectedID: String?
  @State private var automatic = false
  @State private var loading = true
  @State private var error: String?
  @State private var attempt = 0

  private var ordered: [InstalledSite] {
    sites.filter { $0.key == chart.site.key } + sites.filter { $0.key != chart.site.key }
  }
  private var site: InstalledSite? {
    ordered.first { $0.key == choice } ?? ordered.first { $0.key == preferred } ?? ordered.first
  }
  private func closeDetail() {
    if automatic { back() }
    else { selectedID = nil; detail = nil; work = nil }
  }

  var body: some View {
    Group {
      if let work, let site {
        SiteDetails(session: session, library: library, site: site, workId: work,
                    preview: works.first { $0.id == work }, locale: locale, incognito: incognito, tr: tr, close: closeDetail)
      } else {
        List {
          Button(tr("返回"), action: detail != nil || selectedID != nil ? closeDetail : back)
          if let detail {
            Text(detail.title).font(.headline)
            ReferenceCodeActions(session:session,code:detail.code,domain:chart.category,locale:locale,incognito:incognito,tr:tr)
            if let description = detail.description { Text(description) }
            if let site {ReferenceResources(session:session,library:library,site:site,item:detail,tr:tr).id([site.key,detail.id])}
          } else {
            Text(row.title).font(.headline)
            if let error { Text(tr(error)); Button(tr("重试")) { attempt += 1 } }
            else if loading { ParkLoading() }
            else if references.isEmpty && works.isEmpty { Text(tr("未找到作品资料")) }
            else {
              Text(tr("选择作品"))
              ForEach(references) { item in Button(item.title) { automatic = false; selectedID = item.id; attempt += 1 } }
              ForEach(works) { item in Button(item.title) { automatic = false; work = item.id } }
            }
            if !loading && (error != nil || (references.isEmpty && works.isEmpty) || preferred.flatMap({ key in sites.first { $0.key == key } }) == nil) {
              ForEach(ordered.filter { $0.key != site?.key }) { other in Button(other.name ?? other.key) { switchSite(other) } }
            }
          }
        }
      }
    }.task(id: attempt) {
      guard let site else { loading = false; return }
      loading = true; error = nil
      defer { if !Task.isCancelled { loading = false } }
      do {
        if site.key == chart.site.key, let own = chart.workID(for: row) { automatic = true; work = own; return }
        if site.metadataDetail && (site.metadataSearch || site.key == chart.site.key) {
          if selectedID == nil && site.key == chart.site.key { selectedID = row.id; automatic = true }
          if selectedID == nil {
            let found = try await prompt.perform { try await session.chartReferences(library, site: site, chart: chart, row: row, confirmation: $0) }
            try Task.checkCancellation();guard self.site?.key==site.key else{return};references=found
            let exact = references.filter { $0.matches(row) }
            if exact.count == 1 { selectedID = exact[0].id; automatic = true }
          }
          if let selectedID {
            let found = try await prompt.perform { try await session.chartReference(library, site: site, chart: chart, row: row, referenceID: selectedID, confirmation: $0) }
            try Task.checkCancellation();guard self.site?.key==site.key && self.selectedID==selectedID else{return};detail=found
          }
        } else if site.search == true && site.detail {
          let found = try await prompt.perform {
            try await session.sitePage(library, site: site, keyword: row.rankingKeyword, page: 1, cursor: nil, confirmation: $0).items
          }
          try Task.checkCancellation();guard self.site?.key==site.key else{return};works=found
          let exact = works.filter { $0.matchesChartWork(row) }
          if exact.count == 1 { automatic = true; work = exact[0].id }
        }
        try Task.checkCancellation()
        if works.isEmpty && references.isEmpty && detail == nil && work == nil,
           !ordered.contains(where: { $0.key == preferred }), let index = ordered.firstIndex(where: { $0.key == site.key }),
           index + 1 < ordered.count { switchSite(ordered[index + 1]) }
      } catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }.siteConfirmation(prompt, tr: tr)
  }

  private func switchSite(_ next: InstalledSite) {
    choice = next.key; works = []; references = []; detail = nil; work = nil; selectedID = nil;automatic=false;attempt += 1
  }
}

func resourceIdentity(_ value:String)->String {
  value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
}

enum MediaPreflight {
  static func verify(_ stream:PlaybackSession) async throws {
    defer { stream.revoke() }
    guard let url=URL(string:stream.localUrl()),url.host=="127.0.0.1",url.scheme=="http" else { throw SiteReadError.malformed }
    let policy:AVAssetReferenceRestrictions = url.pathExtension=="m3u8"
      ? [.forbidCrossSiteReference,.forbidRemoteReferenceToLocal,.forbidLocalReferenceToRemote] : .forbidAll
    let asset=AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:NSNumber(value:policy.rawValue)])
    try await withTaskCancellationHandler {
      guard try await asset.load(.isPlayable) else { throw SourceFailure.Unsupported }
      _ = try await asset.load(.duration)
    } onCancel: { asset.cancelLoading() }
  }
}

private struct ChartSource {
  let site:InstalledSite
  let item:SiteWork
  var playable=false
}
private struct ChartCheck {
  var found = [ChartSource]()
  var errors = [String:String]()
  var verified=false
  static func probe(_ row:SiteWork,sites:[InstalledSite],session:ProgressSession,library:SourceLibrary,aliases:[String],verify:Bool) async -> Self {
    var result=Self()
    result.verified=verify
    let code=resourceIdentity(row.rankingKeyword)
    let names=Set(aliases.map(resourceIdentity).filter{$0.count>=4})
    let people=Set((row.authors ?? []).map(resourceIdentity))
    var terms=[row.rankingKeyword,row.title]+aliases.prefix(2)
    if let author=row.authors?.first { terms.append(author) }
    var seen=Set<String>()
    let queries=terms.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    for site in sites {
      do {
        var candidate:SiteWork?
        search: for term in queries {
          var cursor:String?
          for pageIndex in 1...2 {
            try Task.checkCancellation()
            let page=try await session.sitePage(library,site:site,keyword:term,page:pageIndex,cursor:cursor)
            let matches=page.items.filter { item in
              if let itemCode=item.workCode,!itemCode.isEmpty,row.rankingKeyword != row.title {
                return resourceIdentity(itemCode)==code
              }
              if item.matchesChartWork(row) { return true }
              let authors=Set((item.authors ?? []).map(resourceIdentity))
              return names.contains(resourceIdentity(item.title)) && !people.isDisjoint(with:authors)
            }
            if matches.count>1 { break search }
            if let match=matches.first { candidate=match; break search }
            if !page.hasNext || page.items.isEmpty { break }
            cursor=page.cursor
          }
        }
        guard let match=candidate else { continue }
        try Task.checkCancellation()
        let detail=try await session.siteDetail(library,site:site.key,id:match.id,preview:match)
        let chapter=detail.chapters?.first(where:{ !$0.id.isEmpty })?.id ?? detail.singleChapterId.flatMap { $0.isEmpty ? nil : $0 } ?? "_"
        try Task.checkCancellation()
        let lines=try await session.videoChoices(library,key:ChapterKey(source:site.key,workId:match.id,chapterId:chapter))
        let options=lines.options()
        guard !options.isEmpty else { result.errors[site.key]="此影片暂无可用播放地址"; continue }
        result.found.append(ChartSource(site:site,item:match))
        if verify {
          try Task.checkCancellation()
          let stream=try await session.stream(lines,index:Int32(options.firstIndex(where:{$0.preferred}) ?? 0))
          try await MediaPreflight.verify(stream)
          result.found[result.found.count-1].playable=true
        }
      } catch {
        if Task.isCancelled { return result }
        result.errors[site.key] = siteMessage(error)
      }
    }
    return result
  }
}

private struct VerifiedRecord:Codable,Identifiable {
  let chart,label,row:String
  let rank:Int
  let source,work,title:String
  let time:Date
  var id:[String] { [chart,row,source,work] }
  static func read(_ data:Data,now:Date=Date())->[Self] {
    ((try? JSONDecoder().decode([Self].self,from:data)) ?? []).filter {
      (0..<86400).contains(now.timeIntervalSince($0.time))
    }
  }
}

@MainActor private struct VerifiedChart:View {
  let session:ProgressSession
  let locale:String
  let tr:(String)->String
  @Binding var data:Data
  @State private var open=false
  @State private var selected:VerifiedRecord?
  @State private var query=""
  var body:some View {
    Button { open=true } label:{ Label(tr("可观看榜"),systemImage:"play.rectangle.fill") }
      .parkPanel(isPresented:$open,onDismiss:{selected=nil; query=""}) {
        if let item=selected {
          StoredSiteDetails(session:session,source:item.source,workId:item.work,title:item.title,locale:locale,
            incognito:false,tr:tr,back:{selected=nil})
        } else {
          VStack {
            ParkSheetTitle(title:tr("可观看榜")+" · 24 h",closeLabel:tr("完成")) { open=false }.padding(.horizontal)
            ParkLocalSearch(text:$query,prompt:tr("搜索"),tr:tr).padding(.horizontal)
            let rows=VerifiedRecord.read(data).filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
              .sorted { $0.chart==$1.chart ? $0.rank<$1.rank : $0.chart<$1.chart }
            List {
              if rows.isEmpty { Text(tr("播放验证")+" · "+tr("暂无内容")) }
              ForEach(rows) { item in
                Button { selected=item } label:{
                  VStack(alignment:.leading,spacing:5) {
                    Text(item.title).foregroundColor(.primary)
                    Text(item.label+" #\(item.rank) · "+item.source).font(.caption).foregroundColor(.secondary)
                    Text(item.time,style:.relative).font(.caption2)
                  }
                }
              }.onDelete { offsets in
                let ids=Set(offsets.map{rows[$0].id})
                if let bytes=try? JSONEncoder().encode(VerifiedRecord.read(data).filter{!ids.contains($0.id)}) { data=bytes }
              }
              if !data.isEmpty { Button(tr("清空"),role:.destructive) { data=Data() } }
            }.parkList()
          }
        }
      }
  }
}

func rankedTitles(_ titles:[String],query:String)->[String] {
    let needle=resourceIdentity(query)
    var exact=[String](),prefix=[String](),others=[String]()
    for title in titles.sorted() {
        let code=resourceIdentity(title)
        if !needle.isEmpty && code==needle { exact.append(title) }
        else if !needle.isEmpty && code.hasPrefix(needle) { prefix.append(title) }
        else { others.append(title) }
    }
    return exact+prefix+others
}

private struct UsageGateKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var usageAllowed: Bool {
        get { self[UsageGateKey.self] }
        set { self[UsageGateKey.self] = newValue }
    }
}
struct VisitMeter: ViewModifier {
    let id: String
    @Environment(\.usageAllowed) private var enabled
    @Environment(\.scenePhase) private var phase
    @Environment(\.privacyObscured) private var hidden
    func body(content: Content) -> some View {
        let active = enabled && phase == .active && !hidden ? id : ""
        content.task(id: active) {
            guard !active.isEmpty, !Task.isCancelled else { return }
            let token = UUID()
            let store = PersonalSites.shared
            await Task.yield()
            guard !Task.isCancelled, await store.begin(token,site:active) else { return }
            do {
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds:30_000_000_000)
                    await store.flush(token,site:active,end:false)
                }
            } catch {}
            await store.flush(token,site:active,end:true)
        }
    }
}

#if os(iOS)
@MainActor struct LocalSiteBoard: View {
    let session: ProgressSession
    let locale: String
    let tr: (String)->String
    let open: (InstalledSite)->Void
    let browse: ()->Void
    var embedded=false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usageAllowed) private var allowed
    @AppStorage("park.usage.disabled") private var disabled = false
    @AppStorage("park.custom.web.origins") private var custom = ""
    @AppStorage("park.favoriteSites") private var favorites = Data()
    @AppStorage("park.usage.pinned") private var pinned = ""
    @State private var details: SiteMetric?
    private var stars: Set<String> {
        (try? JSONDecoder().decode(Set<String>.self,from:favorites)) ?? []
    }
    @AppStorage("park.usage.hidden") private var hidden = ""
    @SceneStorage("park.rank.mode") private var mode = 0
    @SceneStorage("park.rank.days") private var days = 30
    @State private var kind = 0
    @State private var category = ""
    @State private var available = true
    @State private var legacy = false
    @State private var clearing = false
    @State private var failed = false
    @State private var revision = 0
    @State private var items: [SiteMetric]?
    @State private var previous = [String:Int]()
    @State private var sites = [String:InstalledSite]()
    @State private var selected: InstalledSite?
    private let metrics = ["综合排行","访问次数","浏览时长","收藏","下载","近期热门"]
    private var query: String { "\(mode)-\(days)-\(kind)-\(category)-\(available)-\(hidden)-\(allowed)-\(disabled)-\(custom)" }

    var body: some View {
        VStack {
            if !embedded { ParkSheetTitle(title:tr("网站排行"),closeLabel:tr("完成")) { dismiss() }.padding(.horizontal) }
            List {
                Toggle(tr("个人统计"),isOn:Binding(get:{ !disabled },set:{ disabled = !$0 }))
                if allowed && !disabled {
                    Picker(tr("排行"),selection:$mode) {
                        ForEach(metrics.indices,id:\.self) { Text(tr(metrics[$0])).tag($0) }
                    }
                    Picker(tr("时间"),selection:$days) {
                        Text(tr("今日")).tag(1)
                        ForEach([7,30,90],id:\.self) { Text(tr("近\($0)天")).tag($0) }
                        Text(tr("全部")).tag(0)
                    }.pickerStyle(.segmented)
                    DisclosureGroup(tr("筛选")) {
                        Picker(tr("类型"),selection:$kind) {
                            ForEach(0..<4,id:\.self) { Text(tr(["全部","插件","浏览器","自定义"][ $0 ])).tag($0) }
                        }
                        Picker(tr("分类"),selection:$category) {
                            Text(tr("全部")).tag("")
                            ForEach(Set(sites.values.compactMap(\.category)).sorted(),id:\.self) { Text($0).tag($0) }
                        }
                        Toggle(tr("仅可用站点"),isOn:$available)
                        if !hidden.isEmpty { Button(tr("重置")) { hidden = "" } }
                    }
                    if failed {
                        Button { revision += 1 } label: { Label(tr("加载失败")+" · "+tr("重试"), systemImage:"arrow.clockwise") }
                    }
                    if let items {
                        if items.isEmpty && !failed {
                            ParkEmptyState(icon:"chart.bar",title:tr("暂无内容"),actionTitle:tr("全部站点"),action:browse)
                        }
                        ForEach(SiteMetric.display(items,pin:pinned)) { item in
                            if item.id == pinned { Label(tr("置顶"), systemImage:"pin.fill").font(.caption) }
                            row(item)
                        }
                    } else if !failed { ParkLoading() }
                }
                Section(header:Text(tr("数据管理"))) {
                    ParkLink(title:tr("网站统计"),symbol:"chart.bar",tone:.indigo) { legacy = true }
                    Button(tr("清空"),role:.destructive) { clearing = true }
                }
            }.parkList().refreshable {
                if allowed && !disabled && !fetching { await load() }
            }
        }
        .confirmationDialog(tr("个人统计"),isPresented:$clearing) {
            Button(tr("清空"),role:.destructive) { Task {
                do { try await PersonalSites.shared.clear(); hidden = ""; pinned = ""; items = []; revision += 1 }
                catch { failed = true }
            } }
        }
        .parkPanel(item:$details) { item in
            VStack {
                ParkSheetTitle(title:tr("详情"),closeLabel:tr("完成")) { details = nil }
                if allowed {
                    Text(sites[item.id]?.name ?? item.id).font(.headline)
                    Text(tr("最近访问"))
                    Text(Date(timeIntervalSince1970:item.last),style:.date)
                    Text(tr("浏览时长")+" · "+String(Int(item.values[1]))+" s")
                    Text(tr("访问次数")+" · "+String(Int(item.values[0])))
                    Text(tr("收藏")+" · "+String(Int(item.values[2])))
                    Text(tr("下载")+" · "+String(Int(item.values[3])))
                }
            }.padding()
        }
        .parkPanel(isPresented:$legacy) {
            WebsiteDirectory(session:session,locale:locale,tr:tr) { legacy = false }
        }
        .parkPanel(item:$selected) { site in
            if let library = InstalledSources.library {
                SiteSettingsPage(session:session,library:library,site:site,locale:locale,tr:tr,
                                 changed:{ revision += 1 },signedIn:{ selected = nil })
            }
        }
        .onChange(of:allowed) { visible in
            if !visible { details=nil; selected=nil; items=nil; previous=[:]; sites=[:]; legacy=false }
        }
        .task(id:[query,String(revision)]) { await load() }
    }

    private func row(_ item: SiteMetric) -> some View {
        let site = sites[item.id]
        let host = String(item.id.dropFirst(item.id.hasPrefix("web:") ? 4 : 7))
        let difference = previous[item.id].map { $0 - item.rank }
        return VStack(alignment:.leading) {
            HStack {
                Image(systemName:stars.contains(item.id) ? "star.fill" : (site == nil ? "globe":"square.stack")).foregroundColor(.secondary)
                Text("#\(item.rank)").monospacedDigit()
                if let site {
                    Button(site.name ?? site.key) { open(site) }.fixedSize(horizontal:false,vertical:true).layoutPriority(1).disabled(!site.enabled || site.unavailable == true)
                } else if let url = ParkWebAddress.origin("https://" + host) {
                    ParkWebLink(title:host,url:url,site:item.id,tr:tr)
                }
                Spacer()
                Text(mode == 2 ? String(format:"%d:%02d",Int(item.score)/60,Int(item.score)%60) : String(format:mode == 0 || mode == 5 ? "%.2f" : "%.0f",item.score)).monospacedDigit()
                if let difference { Text(difference == 0 ? "–" : (difference > 0 ? "↑\(difference)" : "↓\(-difference)")) }
                else if !previous.isEmpty { Text(tr("新上榜")) }
            }
        }.contextMenu {
            Button(tr("详情")) { details = item }
            Button(tr(pinned == item.id ? "取消置顶":"置顶")) { pinned = pinned == item.id ? "" : item.id }
            Button(tr(stars.contains(item.id) ? "取消收藏":"加入收藏")) {
                var updated = stars
                if updated.contains(item.id) { updated.remove(item.id) } else { updated.insert(item.id) }
                if let data=try? JSONEncoder().encode(updated) { favorites = data }
            }
            if let site { Button(tr("站点设置")) { selected = site } }
            Button(tr("隐藏")) { hidden += item.id + "\n" }
        }
    }

    @State private var fetchedQuery: String?
    @State private var request = UUID()
    @State private var fetching = false

    private func load() async {
        let key = query
        let token = UUID()
        request = token
        fetching = true
        defer { if token == request { fetching = false } }
        failed = false
        if key != fetchedQuery { items = nil; previous = [:] }
        guard allowed, !disabled else { sites = [:]; fetchedQuery = nil; return }
        guard let library = InstalledSources.library else { failed = true; return }
        do {
            let catalog = try await session.sites(library)
            let map = Dictionary(catalog.map { ($0.key,$0) },uniquingKeysWith:{ first,_ in first })
            let web = Set(BrowserCatalog.hosts.map { "web:"+$0 })
            let saved = Set(custom.split(separator:"\n").compactMap { URL(string:String($0))?.host.map { "custom:"+$0 } })
            let excluded = Set(hidden.split(separator:"\n").map(String.init))
            let visible = Set(map.values.filter {
                (kind == 0 || kind == 1) && (category.isEmpty || $0.category == category) && (!available || ($0.enabled && $0.unavailable != true))
            }.map(\.key)).union(category.isEmpty && (kind == 0 || kind == 2) ? web : [])
                .union(category.isEmpty && (kind == 0 || kind == 3) ? saved : []).subtracting(excluded)
            let now = Date()
            let current = try await PersonalSites.shared.rows(days:days,date:now)
            let past = try await PersonalSites.shared.rows(days:days,previous:true,date:now)
            let noDownloads = Set(catalog.filter { $0.mediaType == "live" || $0.mediaType == "onlineGame" }.map(\.key))
            let noStars = Set(catalog.filter { !$0.detail && !$0.album && !$0.nativeVideo }.map(\.key))
            let mode = mode, days = days
            let result = await Task.detached {
                [SiteMetric.ranked(current.filter { visible.contains($0.id) },by:mode,now:now.timeIntervalSince1970,browser:web.union(saved),noStars:noStars,noDownloads:noDownloads),
                 SiteMetric.ranked(past.filter { visible.contains($0.id) },by:mode,now:(Calendar.current.date(byAdding:.day,value:-days,to:now) ?? now).timeIntervalSince1970,browser:web.union(saved),noStars:noStars,noDownloads:noDownloads)]
            }.value
            try Task.checkCancellation()
            guard key == query, request == token, allowed, !disabled else { return }
            fetchedQuery = key
            sites = map; items = result[0]; previous = Dictionary(uniqueKeysWithValues:result[1].map { ($0.id,$0.rank) })
        } catch { if !Task.isCancelled, key == query, request == token { failed = true } }
    }
}
#endif
