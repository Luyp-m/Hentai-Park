import ParkCore
import SwiftUI

@MainActor struct HistoryRowMenu: ViewModifier {
    @EnvironmentObject private var undo:HistoryUndo
    let enabled: Bool
    let work: LibraryWork
    let session: ProgressSession?
    let offersInteractions: Bool
    let tr: (String) -> String
    let detail: () -> Void
    @State private var removing = false
    @State private var categories = false
    @State private var authors = false
    @State private var interactions = false
    @State private var failed = false
    @State private var busy = false
    @ViewBuilder func body(content: Content) -> some View {
        if enabled, let session {
            content.contextMenu {
                Button(tr("详情"), action: detail)
                if offersInteractions { Button(tr("原站互动")) { interactions = true } }
                Button(tr(work.favorite ? "取消应用内收藏" : "应用内收藏")) {
                    run { try await session.setStoredFavorite(work, enabled: !work.favorite) }
                }
                if work.favorite { Button(tr("设置分类")) { categories = true } }
                Button(tr("屏蔽作品")) { run { try await session.blockHistoryWork(work) } }
                Button(tr("屏蔽作者")) { authors = true }
                Button(tr("移除记录"), role: .destructive) { removing = true }
            }.disabled(busy)
            .alert(tr("移除记录"), isPresented: $removing) {
                Button(tr("取消"), role: .cancel) {}
                Button(tr("移除记录"), role: .destructive) { undo.stage([work],session:session) }
            } message: { Text(work.title + "\n" + tr("从继续阅读与历史中移除，章节的已读状态会保留。")) }
            .alert(tr("操作失败，请重试"), isPresented: $failed) { Button(tr("确定")) {} }
            .parkPanel(isPresented: $categories) { DownloadCategorySheet(work: work, session: session, tr: tr, favoriteOnly: true) }
            .parkPanel(isPresented: $authors) { HistoryAuthors(work: work,session: session,tr: tr) }
            .parkPanel(isPresented: $interactions) {
                if let library = InstalledSources.library { HistorySiteInteractions(work: work,session: session,library: library,tr: tr) }
            }
        } else { content }
    }
    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { failed = true }
        }
    }
}

@MainActor private struct HistoryAuthors: View {
    let work: LibraryWork
    let session: ProgressSession
    let tr: (String)->String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var prompt = SitePrompt()
    @State private var authors: [String]?
    @State private var chosen: String?
    @State private var failed = false
    @State private var busy = false
    @State private var revision = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("屏蔽作者")).font(.headline)
            Text(work.title)
            if let authors {
                if authors.isEmpty { Text(tr("本站未提供作者信息")) }
                else {
                    Picker(tr("作者"), selection: $chosen) {
                        ForEach(authors,id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
            } else if !failed { ParkLoading() }
            if failed { Button(tr("操作失败，请重试")) { revision += 1 } }
            HStack {
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(tr("确定")) {
                    guard let chosen else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await session.blockHistoryWork(work, author: chosen); dismiss() } catch { failed = true }
                    }
                }.keyboardShortcut(.defaultAction).disabled(chosen == nil)
            }
        }.padding().disabled(busy).interactiveDismissDisabled(busy)
        .task(id: revision) {
            failed = false
            do {
                var values = try await session.storedAuthors(work)
                if values.isEmpty, let library = InstalledSources.library,
                   let site = try await session.installedSites(library).first(where: { $0.key == work.source }), site.detail {
                    let item = try await prompt.perform { try await session.siteDetail(library,site:work.source,id:work.workId,confirmation:$0) }
                    values = item.authors ?? []
                }
                try Task.checkCancellation()
                var seen = Set<String>()
                authors = values.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
                chosen = authors?.first
            } catch { if !Task.isCancelled { failed = true } }
        }.siteConfirmation(prompt,tr:tr)
    }
}

@MainActor struct HistorySiteInteractions: View {
    let work: LibraryWork
    let session: ProgressSession
    let library: SourceLibrary
    let tr: (String)->String
    @Environment(\.dismiss) private var dismiss
    @State private var interactions: [ProgressSession.Interaction]?
    @State private var error: String?
    @State private var busy = false
    @State private var rating = 3.0
    @State private var target: InstalledSite?
    @State private var folders: [ProgressSession.SiteFolder] = []
    @State private var choosing = false
    @State private var folderError = false
    @State private var reload = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("原站互动")).font(.headline); Text(work.title)
            if let interactions {
                ForEach(interactions) { item in
                    if item.type == "rating" {
                        Stepper(value:$rating,in:0.5...5,step:0.5) { Text(tr("原站评分") + " · " + String(rating)) }
                        Button(tr("原站评分")) { update(.rating(stars: rating)) }
                    } else if item.type == "favorite", let target {
                        Button { choosing = true } label: {
                            Label(tr("原站收藏"), systemImage: item.value == .flag(true) ? "heart.fill" : "heart")
                        }
                            .confirmationDialog(tr("选择原站收藏夹"), isPresented: $choosing, titleVisibility: .visible) {
                                ForEach(folders) { folder in
                                    Button(folder.name) { update(.favoriteIn(folder: folder.id)) }
                                }
                                if item.value == .flag(true) && item.canUnset != false {
                                    Button(tr("取消原站收藏"), role: .destructive) { update(.favorite(enabled: false)) }
                                }
                                Button(tr("取消"), role: .cancel) {}
                            }
                            .task(id: reload) {
                                folderError = false
                                do {
                                    let response = try await session.siteFavoriteFolders(library, site: target)
                                    try Task.checkCancellation()
                                    folders = response
                                    folderError = response.isEmpty
                                } catch { if !Task.isCancelled { folderError = true } }
                            }
                            .disabled(folders.isEmpty && (item.value != .flag(true) || item.canUnset == false))
                        if folderError {
                            Button(tr("操作失败，请重试")) { reload += 1 }
                        } else if folders.isEmpty { ProgressView() }
                    } else {
                        let active = item.value == .flag(true)
                        Toggle(tr(item.type == "like" ? "原站点赞" : "原站收藏"), isOn: Binding(get: { active },set: { on in
                            update(item.type == "like" ? .like(enabled:on) : .favorite(enabled:on))
                        })).disabled(active && item.canUnset == false)
                    }
                }
            } else if error == nil { ParkLoading() }
            if let error {
                Text(tr(error))
                if error != "本站未提供原站互动" { Button(tr("重试")) { reload += 1 } }
            }
            Button(tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding().disabled(busy).interactiveDismissDisabled(busy)
        .task(id: reload) { await perform(nil) }
        .onReceive(NotificationCenter.default.publisher(for: .parkSiteAccountChanged)) { event in
            if event.object as? String == work.source { dismiss() }
        }
    }
    private func update(_ change: SitePreference) { guard !busy else { return }; Task { await perform(change) } }
    private func perform(_ change: SitePreference?) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            if change == nil {
                let sites = try await session.installedSites(library)
                target = sites.first { $0.key == work.source && $0.favoriteTarget }
            }
            let next = try await session.siteInteractions(library,work:work,change:change)
            try Task.checkCancellation()
            interactions = next
            if case .number(let value) = next.first(where: { $0.type == "rating" })?.value { rating = NSDecimalNumber(decimal:value).doubleValue }
        } catch SourceFailure.Unsupported { self.error = "本站未提供原站互动" }
        catch SourceFailure.LoginRequired {
            folders = []
            interactions = nil
            self.error = "登录后可使用原站收藏"
        }
        catch { if !Task.isCancelled { self.error = "操作失败，请重试" } }
    }
}

@MainActor struct SiteFavoritesEntry: View {
    let session: ProgressSession
    let library: SourceLibrary
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    @State private var sites: [InstalledSite] = []
    @State private var selected: InstalledSite?
    @State private var revision = 0
    @State private var failed = false
    @State private var loaded = false

    var body: some View {
        Group {
            if failed {
                Button(tr("站点加载失败，请重试")) { revision += 1 }
            } else if !loaded {
                ProgressView()
            } else if !sites.isEmpty {
                Menu(tr("站点收藏")) {
                    ForEach(sites) { site in
                        Button(site.name ?? site.key) { selected = site }
                    }
                }
            } else { EmptyView() }
        }
        .sheet(item: $selected) { site in
            SiteFavoritesSheet(session: session, library: library, site: site,
                               locale: locale, incognito: incognito, tr: tr)
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkHomeSiteVisibilityChanged)) { _ in
            selected = nil
            revision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkSiteOrderChanged)) { _ in
            selected = nil
            revision += 1
        }
        .task(id: revision) {
            do {
                let result = try await session.installedSites(library)
                try Task.checkCancellation()
                sites = result.filter { $0.favorites && $0.detail }
                failed = false
                loaded = true
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

@MainActor private struct SiteFavoritesSheet: View {
    let session: ProgressSession
    let library: SourceLibrary
    let site: InstalledSite
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [ProgressSession.SiteFolder] = []
    @State private var folder: String?
    @State private var items: [SiteWork] = []
    @State private var selected: SiteWork?
    @State private var page = 0
    @State private var cursor: String?
    @State private var next = false
    @State private var revision = 0
    @State private var append = false
    @State private var loading = true
    @State private var error: String?
    @State private var login = false
    @StateObject private var translationPage = TranslationPage()

    var body: some View {
        VStack {
            HStack {
                Button(tr("返回")) { dismiss() }
                Text(site.name ?? site.key).font(.headline)
                Spacer()
                Button { request() } label: { Label(tr("刷新"), systemImage: "arrow.clockwise") }
                    .disabled(loading)
            }.padding(.horizontal)
            List {
                Picker(tr("站点收藏"), selection: $folder) {
                    Text(tr("全部收藏")).tag(String?.none)
                    ForEach(folders) { Text($0.name).tag(Optional($0.id)) }
                }.pickerStyle(.menu).disabled(folders.isEmpty)
                ForEach(items) { item in
                    Button { selected = item } label: {
                        RemoteText(original: item.title, dictionary: nil, session: session, library: library,
                                   locale: locale, page: translationPage)
                    }
                }
                if loading {
                    ProgressView()
                } else if let error {
                    Text(tr(error))
                    if error == "登录后可使用原站收藏" {
                        Button(tr("去登录")) { login = true }
                    }
                    Button(tr("重试")) { request(append: append) }
                } else if next {
                    Button(tr("加载更多")) { request(append: true) }
                } else if items.isEmpty { Text(tr("暂无内容")) }
            }
        }
        .onChange(of: folder) { _ in
            clearPage()
            request()
        }
        .sheet(item: $selected) { work in
            SiteDetails(session: session, library: library, site: site, workId: work.id, preview: work,
                        locale: locale, incognito: incognito, tr: tr, close: { selected = nil })
        }
        .sheet(isPresented: $login) {
            SiteSettingsPage(session: session, library: library, site: site, locale: locale,
                             tr: tr, signedIn: { login = false })
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkSiteAccountChanged)) { event in
            guard event.object as? String == site.key else { return }
            selected = nil
            folders = []
            folder = nil
            clearPage()
            request()
        }
        .task(id: revision) { await load() }
    }

    private func clearPage() {
        items = []
        page = 0
        next = false
        cursor = nil
    }

    private func request(append: Bool = false) {
        self.append = append
        loading = true
        error = nil
        revision += 1
    }

    private func load() async {
        let epoch = revision
        let number = append ? page + 1 : 1
        let current = folder
        defer { if epoch == revision { loading = false } }
        do {
            if !append {
                let result = try await session.siteFavoriteFolders(library, site: site)
                guard epoch == revision, !Task.isCancelled else { return }
                folders = result
                if let current, !result.contains(where: { $0.id == current }) {
                    folder = nil
                    return
                }
            }
            let result = try await session.siteFavorites(library, site: site, folder: current,
                                                        page: number, cursor: append ? cursor : nil)
            guard epoch == revision, !Task.isCancelled else { return }
            var merged = append ? items : []
            var seen = Set(merged.map(\.id))
            merged.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
            items = merged
            cursor = result.cursor
            next = result.hasNext
            page = number
        } catch {
            guard epoch == revision, !Task.isCancelled else { return }
            if case SourceFailure.LoginRequired = error { self.error = "登录后可使用原站收藏" }
            else { self.error = "站点加载失败，请重试" }
        }
    }
}

enum HistoryVisible {
    static func filter(_ works: [LibraryWork], source: String?, query: String) -> [LibraryWork] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return works.filter { (source == nil || $0.source == source) && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)) }
    }
    static func all(_ ids: Set<LibraryWorkID>, selected: Set<LibraryWorkID>) -> Bool {
        !ids.isEmpty && ids.isSubset(of: selected)
    }
    static func toggleAll(_ ids: Set<LibraryWorkID>, selected: Set<LibraryWorkID>) -> Set<LibraryWorkID> {
        all(ids, selected: selected) ? [] : ids
    }
}

@MainActor struct HistoryShelf: View {
    enum Scope: Hashable, Identifiable {
        case all, domain(String)
        var id: Self { self }
    }
    let session: ProgressSession
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    let resume: (LibraryWork, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var works = [LibraryWork]()
    @State private var positions = [LibraryWorkID: HistoryPosition]()
    @State private var returnID:LibraryWorkID?
    @State private var scope: Scope
    @State private var source: String?
    @State private var sourceDomains = [String: String]()
    @State private var query = ""
    @StateObject private var pull = ParkPull()
    @State private var loadedRevision: Int?
    @State private var grid = false
    @State private var loading = true
    @State private var failed = false
    @State private var busy = false
    @State private var selecting = false
    @State private var selected = Set<LibraryWorkID>()
    @State private var target: LibraryWork?
    @EnvironmentObject private var undo:HistoryUndo
    @State private var removal = [LibraryWork]()
    @State private var confirming = false
    @State private var revision = 0

    init(session: ProgressSession, locale: String, incognito: Bool, tr: @escaping (String) -> String,
         scope: Scope = .all, resume: @escaping (LibraryWork, String) -> Void) {
        self.session = session
        self.locale = locale
        self.incognito = incognito
        self.tr = tr
        self._scope = State(initialValue: scope)
        self.resume = resume
    }

    private func domain(_ work: LibraryWork) -> String? {
        sourceDomains[work.source] ?? appleCategoryOptions.first(where: { $0.id == work.contentDomain })?.id
    }

    private var domainWorks: [LibraryWork] {
        works.filter { work in
            if undo.hides(work) { return false }
            switch scope {
            case .all: return true
            case .domain(let domain): return self.domain(work) == domain
            }
        }
    }

    private var scoped: [LibraryWork] {
        HistoryVisible.filter(domainWorks, source: source, query: "")
    }

    private var visible: [LibraryWork] {
        HistoryVisible.filter(domainWorks, source: source, query: query)
    }

    private func clearSelection() {
        selected.removeAll()
        selecting = false
    }

    private func mark(_ work: LibraryWork) {
        selecting = true
        if !selected.insert(work.libraryID).inserted { selected.remove(work.libraryID) }
    }

    private func propose(_ rows: [LibraryWork]) {
        guard !rows.isEmpty else { return }
        removal = rows
        confirming = true
    }

    var body: some View {
        ParkDrill(presented: target != nil, pop: { target = nil }, destinationTitle: target?.title ?? tr("详情")) {
            VStack(alignment: .leading, spacing: 12) {
                ParkHeader(title: tr("浏览历史"), backTitle: tr("返回"), back: {
                    if selecting { clearSelection() } else { dismiss() }
                }) {
                    if selecting {
                        Button(tr("全选")) { selected = Set(self.visible.map(\.libraryID)) }
                        Button(tr("取消选择"), action: clearSelection)
                        Button(tr("删除"), role: .destructive) { propose(scoped.filter { selected.contains($0.libraryID) }) }
                            .disabled(selected.isEmpty)
                    } else {
                        Menu(tr("更多")) {
                            Button(tr("批量选择")) { selecting = true }
                            Button(tr(grid ? "切换为列表" : "切换为网格")) {
                                busy = true
                                Task {
                                    defer { busy = false }
                                    do { try await session.setHistoryGrid(!grid); grid.toggle() }
                                    catch { failed = true }
                                }
                            }
                            Button(tr("清空历史"), role: .destructive) { propose(scoped) }.disabled(scoped.isEmpty)
                        }
                    }
                }
                ParkFilterStrip {
                Picker(tr("内容范围"), selection: $scope) {
                    Text(tr("全部")).tag(Scope.all)
                    ForEach(appleCategoryOptions.filter { option in
                        scope == .domain(option.id) || works.contains { domain($0) == option.id }
                    }) { option in
                        Text(tr(option.label)).tag(Scope.domain(option.id))
                    }
                }.pickerStyle(.menu).onChange(of: scope) { _ in source = nil; clearSelection() }
                Picker(tr("站点"), selection: $source) {
                    Text(tr("全部")).tag(String?.none)
                    ForEach(Array(Set(domainWorks.map(\.source))).sorted(), id: \.self) { key in
                        Text(key).tag(Optional(key))
                    }
                }.pickerStyle(.menu).onChange(of: source) { _ in clearSelection() }
                }
                let visible = self.visible
                ParkLocalSearch(text: $query, prompt: tr("搜索历史"), tr: tr).padding(.horizontal)
                    .onChange(of: query) { _ in clearSelection() }
                if failed { Button(tr("操作失败，请重试")) { revision += 1 } }
                if loading && visible.isEmpty { ParkLoading(fullPage:true) }
                else if visible.isEmpty {
                    if !failed { ParkEmpty(title:tr("没有匹配的记录"),symbol:"clock") }
                    Spacer()
                }
                else if grid {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 14) {
                            ForEach(visible, id: \.libraryID) { work in row(work) }
                        }
                    }.parkDismissKeyboard()
                } else {
                    historyList(visible)
                }
            }.padding()
        } next: {
            if let work = target {
                StoredSiteDetails(session: session, source: work.source, workId: work.workId, title: work.title,
                                  locale: locale, incognito: incognito, tr: tr, back: { target = nil })
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 560, minHeight: 320, idealHeight: 440)
        #endif
        .disabled(busy)
        .interactiveDismissDisabled(selecting || busy || target != nil)
        .onReceive(NotificationCenter.default.publisher(for: .parkHistoryChanged)) { _ in revision += 1 }
        .task(id: revision) {
            do {
                let requested = revision
                defer { pull.finish(requested) }
                guard loadedRevision != revision else { return }
                let rows = try await session.libraryWorks().filter { $0.historyMs != nil }
                let savedPositions = try await session.historyPositionsByWork()
                let layout = try await session.historyGrid()
                var domains = [String: String]()
                if let library = InstalledSources.library, let sites = try? await session.installedSites(library) {
                    for site in sites { domains[site.key] = site.category }
                }
                try Task.checkCancellation()
                loadedRevision = revision; sourceDomains = domains; positions = savedPositions; works = rows; grid = layout; failed = false
                selected.formIntersection(rows.map(\.libraryID))
            } catch { if !Task.isCancelled { failed = true } }
            if !Task.isCancelled { loading = false }
        }
        .alert(tr(selecting || removal.count == 1 ? "删除选中的历史记录？" : "清空历史记录？"), isPresented: $confirming) {
            Button(tr("取消"), role: .cancel) { removal.removeAll() }
            Button(tr("删除"), role: .destructive) {
                let snapshot = removal
                removal.removeAll()
                undo.stage(snapshot,session:session)
                clearSelection()
            }
        } message: {
            Text(tr("从继续阅读与历史中移除，章节的已读状态会保留。") + "\n" + String(removal.count))
        }
    }

    private func historyList(_ records: [LibraryWork]) -> some View {
        let calendar = Calendar.current
        let days = Dictionary(grouping: records) { work in
            calendar.startOfDay(for: Date(timeIntervalSince1970: Double(work.historyMs ?? 0) / 1000))
        }
        return ScrollViewReader { proxy in
        List {
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section(header: Text(day, style: .date)) {
                    ForEach(days[day] ?? [], id: \.libraryID) { work in row(work) }
                }
            }
        }.parkList().parkDismissKeyboard().refreshable {
            guard revision == loadedRevision else { return }
            revision += 1
            await pull.wait(for:revision)
        }.onDisappear { pull.finish() }
        .onChange(of:target?.libraryID) { id in
            if id == nil, let key=returnID, visible.contains(where:{ $0.libraryID == key }) {
                proxy.scrollTo(key)
                returnID=nil
            }
        }.onChange(of:incognito) { _ in returnID=nil; query=""; clearSelection() }
        }
    }

    private func row(_ work: LibraryWork) -> some View {
        let chapter = ProgressSession.historyResumeChapter(work, positions[work.libraryID])
        return HStack {
            Button {
                if selecting { mark(work) }
                else if (grid || work.source == "tavern-session"), let chapter { resume(work, chapter) }
                else { returnID = work.libraryID; target = work }
            } label: {
              HStack {
                if !selecting {
                    Image(systemName:ParkStyle.symbol(work.media)).font(.title3)
                        .frame(width:42,height:48).foregroundColor(.accentColor)
                        .background(Color.accentColor.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
                }
                if selecting { Image(systemName: selected.contains(work.libraryID) ? "checkmark.circle.fill" : "circle") }
                VStack(alignment: .leading) {
                    Text(work.title).font(.headline).foregroundColor(.primary)
                    Text(work.source).font(.caption.weight(.medium)).foregroundColor(.secondary)
                    if let chapter = work.chapters.first(where:{ $0.id == work.historyChapter }), !chapter.title.isEmpty, chapter.title != work.title {
                        Text(chapter.title).lineLimit(1).font(.subheadline).foregroundColor(.secondary)
                    }
                    if let ms = work.historyMs {
                        Text(Date(timeIntervalSince1970: Double(ms) / 1000), format: .dateTime.month().day().hour().minute())
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                Spacer()
            }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !grid && !selecting, let chapter {
                Button { resume(work,chapter) } label: { Image(systemName:"play.circle") }
                    .buttonStyle(.borderless).accessibilityLabel(Text(tr("继续")))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(work.title))
        .accessibilityAddTraits(selected.contains(work.libraryID) ? [.isSelected] : [])
        .contextMenu {
            Button(tr("批量选择")) { mark(work) }
            if !selecting { Button(tr("删除"),role:.destructive) { propose([work]) } }
        }
        .swipeActions(edge:.trailing,allowsFullSwipe:false) {
            if !selecting {
                Button(role:.destructive) { propose([work]) } label: { Label(tr("删除"),systemImage:"trash") }
                Button { mark(work) } label: { Label(tr("批量选择"),systemImage:"checkmark.circle") }.tint(.indigo)
            }
        }
    }
}

@MainActor final class HistoryUndo:ObservableObject {
    @Published private var rows=[LibraryWorkID:LibraryWork]()
    @Published var failed=false
    private var session:ProgressSession?
    private var timer:Task<Void,Never>?
    var count:Int { rows.count }
    func hides(_ work:LibraryWork)->Bool {
        guard let old=rows[work.libraryID] else { return false }
        return old.historyMs==work.historyMs
    }
    func stage(_ works:[LibraryWork],session:ProgressSession) {
        guard !works.isEmpty else { return }
        timer?.cancel()
        self.session=session
        var next=rows
        for work in works { next[work.libraryID]=work }
        rows=next
        timer=Task { [weak self] in
            do { try await Task.sleep(nanoseconds:6_000_000_000) } catch { return }
            self?.commit()
        }
    }
    func restore() {
        timer?.cancel(); timer=nil
        rows=[:]; session=nil
    }
    func commit() {
        guard let session,!rows.isEmpty else { return }
        let snapshot=Array(rows.values)
        restore()
        Task {
            do { try await session.removeHistory(snapshot) }
            catch { failed=true }
        }
    }
}

@MainActor struct HistoryUndoBar:View {
    let tr:(String)->String
    @EnvironmentObject private var undo:HistoryUndo
    var body:some View {
        if undo.count>0 || undo.failed {
            HStack {
                if undo.failed {
                    Button(tr("操作失败，请重试")) { undo.failed=false }
                } else {
                    Label(tr("移除记录")+" · \(undo.count)",systemImage:"clock")
                    Spacer()
                    Button(tr("撤销")) { undo.restore() }.buttonStyle(.borderedProminent)
                }
            }.padding(.horizontal).padding(.vertical,6).background(.regularMaterial)
        }
    }
}
