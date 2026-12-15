import ParkCore
import SwiftUI

@MainActor struct AggregateSearchPage: View {
  let session: ProgressSession
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  var initialKeyword = ""
  var category: String? = nil
  var preferred: String? = nil
  var metadataOnly = false
  @State private var history: [String] = []
  @State private var historyError = false
  @State private var selectedDomain = ""
  @State private var availableDomains: [String] = []
  private var domain: String? { category ?? (selectedDomain.isEmpty ? nil : selectedDomain) }
  private var historyScope: [String] { domain.map { ["domain",$0] } ?? ["all"] }

  @State private var scope: SearchScope?
  @State private var query = ""
  @FocusState private var typing: Bool
  @State private var term = ""
  @State private var revision = 0
  @State private var reload = 0
  @State private var active: AggregateSearch?
  @State private var rows: [SiteSearchSection] = []
  @State private var group: String?
  @State private var selected: (site: InstalledSite, item: SiteWork)?
  @State private var choosing = false
  @State private var excluded = Set<String>()
  @State private var saving = false
  @State private var status: String?

  #if os(iOS)
  @Environment(\.parkStack) private var nativeBar
  #else
  private var nativeBar: Bool { false }
  #endif

  @State private var siteFilter = ""
  @State private var pendingSearch = false
  @State private var expandHistory = false

  private var filteredSites: [InstalledSite] {
    let sites = scope?.sites ?? []
    guard !siteFilter.isEmpty else { return sites }
    return sites.filter { ($0.name ?? $0.key).localizedCaseInsensitiveContains(siteFilter) ||
      $0.key.localizedCaseInsensitiveContains(siteFilter) }
  }

  private var searchHeader: some View {
    HStack(spacing: 8) {
      if !nativeBar { ParkBack(title: tr("返回"), action: back) }
      ParkSearchField(text: $query, focus: $typing, tr: tr, identifier: "aggregate-keyword",
                      submit: submit, clear: {
        term = ""; group = nil; rows = []; revision += 1; pendingSearch = false
      })
      Button(action: submit) {
        Image(systemName: "arrow.forward.circle.fill").font(.title)
          .frame(width: 44, height: 44)
      }.accessibilityLabel(Text(tr("搜索"))).accessibilityIdentifier("aggregate-submit")
        .disabled(scope == nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }.padding(.horizontal, 16).padding(.top, 4)
  }

  @ViewBuilder private var filters: some View {
    if !metadataOnly || category == nil {
      ParkFilterStrip {
        if category == nil && !metadataOnly && !availableDomains.isEmpty {
          Menu {
            Picker(tr("内容分类"), selection: $selectedDomain) {
              Text(tr("全部分类")).tag("")
              ForEach(availableDomains, id: \.self) { value in
                Text(tr(appleCategoryOptions.first { $0.id == value }?.label ?? value)).tag(value)
              }
            }
          } label: {
            Label(tr(appleCategoryOptions.first { $0.id == selectedDomain }?.label ?? "全部分类"),
                  systemImage: "square.grid.2x2")
          }.accessibilityIdentifier("aggregate-domain")
          .onChange(of: selectedDomain) { _ in
            scope = nil; rows = []; group = nil; term = ""; history = []
            pendingSearch = false; revision += 1; reload += 1
          }
        }
        if category == nil {
          Button {
            typing = false; siteFilter = ""; excluded = scope?.excluded ?? []; choosing = true
          } label: {
            Label(tr("站点") + (scope.map { scope in " · \(scope.sites.filter { !scope.excluded.contains($0.key) }.count)" } ?? ""),
                  systemImage: "slider.horizontal.3")
          }.disabled(scope == nil)
        }
        if !metadataOnly, #available(iOS 16.0, macOS 13.0, *) {
          PasteButton(payloadType: String.self) { values in
            guard let value = values.first?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            query = value
            submit()
          }.disabled(scope == nil)
        }
      }
    }
  }

  @ViewBuilder private var historySection: some View {
    if !metadataOnly && query.isEmpty && !history.isEmpty {
      Section {
        ForEach(history.prefix(expandHistory ? history.count : 5), id: \.self) { word in
          HStack(spacing: 8) {
            Button { query = word; submit() } label: {
              HStack {
                Image(systemName: "clock.arrow.circlepath").foregroundColor(.secondary)
                Text(word).foregroundColor(.primary).lineLimit(2)
                Spacer()
              }.frame(minHeight: 44).contentShape(Rectangle())
            }
            Button(role: .destructive) { editHistory(.remove(term: word)) } label: {
              Image(systemName: "xmark").font(.caption.bold()).foregroundColor(.secondary)
                .frame(width: 44, height: 44)
            }.accessibilityLabel(Text(tr("删除") + " " + word))
          }.buttonStyle(.plain)
        }
        if history.count > 5 {
          Button(tr(expandHistory ? "收起" : "展开")) { expandHistory.toggle() }
        }
      } header: {
        HStack {
          Text(tr("搜索历史")).font(.headline).foregroundColor(.primary)
          Spacer()
          Button(tr("清空"), role: .destructive) { editHistory(.clear) }
        }.textCase(nil)
      }
    }
  }

  private var results: some View {
    let overview = group == nil && rows.count > 1
    let visible = rows.filter { row in
      if let group { return row.id == group }
      return !row.items.isEmpty || row.error != nil || (!row.busy && row.hasNext)
    }
    let busy = rows.filter(\.busy).count
    return List {
      if group == nil { historySection }
      if group == nil && (pendingSearch || busy > 0) {
        HStack {
          ProgressView().controlSize(.small)
          Text(tr("搜索")).font(.subheadline)
          Spacer()
          if !rows.isEmpty { Text("\(rows.count - busy) / \(rows.count)").monospacedDigit() }
        }.foregroundColor(.secondary).listRowBackground(Color.clear)
      }
      ForEach(visible) { row in
        Section {
          ForEach(row.items.prefix(overview ? 3 : row.items.count)) { item in
            if metadataOnly ? row.site.metadataDetail : row.site.detail {
              Button { typing = false; selected = (row.site, item) } label: {
                ParkResult(item: item, session: session, source: row.site.key) { Text(item.title) }
              }.buttonStyle(.plain)
            } else { Text(item.title) }
          }
          if row.busy && group != nil { ProgressView().frame(maxWidth: .infinity) }
          if let error = row.error {
            HStack {
              Text(tr(siteMessage(error))).font(.subheadline).foregroundColor(.secondary)
              Spacer()
              Button(tr("重试")) { Task { await active?.more(site: row.id) } }
            }.buttonStyle(.borderless)
          }
          if overview && (row.hasNext || row.items.count > 3) {
            Button { group = row.id } label: {
              Label(tr("查看全部结果"), systemImage: "arrow.right.circle")
            }.accessibilityHint(row.site.name ?? row.id).accessibilityIdentifier("results:" + row.id)
          } else if row.hasNext && !row.busy && row.error == nil {
            Button(tr("加载更多")) { Task { await active?.more(site: row.id) } }
          } else if row.items.isEmpty && !row.busy && row.error == nil { Text(tr("暂无内容")) }
        } header: {
          ParkSiteHeading(name: row.site.name ?? row.site.key, count: row.items.count)
        }
      }
      if scope != nil && !term.isEmpty && !pendingSearch && visible.isEmpty && busy == 0 {
        Label(tr("暂无内容"), systemImage: "magnifyingglass").foregroundColor(.secondary)
          .frame(maxWidth: .infinity, minHeight: 90).listRowBackground(Color.clear)
      }
    }.parkList().parkDismissKeyboard().id(group ?? "")
  }

  var body: some View {
    ParkDrill(presented: selected != nil && InstalledSources.library != nil,
              pop: { selected = nil }, destinationTitle: selected?.site.name ?? selected?.site.key ?? tr("详情")) {
      VStack(alignment: .leading, spacing: 8) {
        searchHeader
        if group == nil { filters }
        else {
          Button { group = nil } label: {
            Label(tr("全部站点"), systemImage: "chevron.backward")
          }.buttonStyle(.bordered).padding(.horizontal)
        }
        if historyError { Text(tr("保存失败，请重试")).padding(.horizontal) }
        if let status {
          HStack {
            Text(tr(status)).foregroundColor(.secondary)
            if scope == nil { Button(tr("重试")) { reload += 1 } }
          }.padding(.horizontal)
        } else if scope == nil { ProgressView().frame(maxWidth: .infinity) }
        results
      }

    } next: {
      if let selected, let library = InstalledSources.library {
        if metadataOnly {
          ReferenceDetailPage(session: session, library: library, site: selected.site, id: selected.item.id, tr: tr) { self.selected = nil }
        } else { SiteDetails(session: session, library: library, site: selected.site, workId: selected.item.id,
                    preview: selected.item, locale: locale, incognito: incognito, tr: tr) {
          self.selected = nil
        } }
      }
    }
    #if os(iOS)
    .background(ParkFirstAppearance {
      if query.isEmpty && initialKeyword.isEmpty && term.isEmpty && selected == nil { typing = true }
    }.frame(width: 0, height: 0))
    #else
    .onAppear { if initialKeyword.isEmpty { typing = true } }
    #endif
    .task(id: reload) {
      guard scope == nil else { return }
      do {
        guard let library = InstalledSources.library else { throw SiteReadError.malformed }
        let next = try await session.searchScope(library, category: domain, preferred: preferred, metadataOnly: metadataOnly)
        if category == nil && !metadataOnly && selectedDomain.isEmpty {
          let all = next
          try Task.checkCancellation()
          let available = Set(all.sites.compactMap(\.category))
          let known = appleCategoryOptions.map(\.id)
          availableDomains = known.filter(available.contains) + available.subtracting(known).sorted()
        }
        try Task.checkCancellation()
        scope = next
        if !metadataOnly {
          let saved = try await session.searchHistory(historyScope)
          try Task.checkCancellation()
          history = saved
        }
        if !initialKeyword.isEmpty && term.isEmpty { query = initialKeyword; submit() }
        status = nil
      } catch { if !Task.isCancelled { status = "站点加载失败，请重试" } }
    }.task(id: revision) {
      guard let library = InstalledSources.library, let scope, !term.isEmpty else { return }
      let batch = AggregateSearch(session: session, library: library, keyword: term, scope: scope, resuming: rows)
      active = batch
      await batch.start()
      for await snapshot in batch.updates {
        guard !Task.isCancelled, active === batch else { break }
        pendingSearch = false
        rows = snapshot
      }
      await batch.close()
      if active === batch { active = nil }
    }
    .sheet(isPresented: $choosing) {
      VStack(alignment: .leading) {
        ParkSheetTitle(title: tr("站点"), closeLabel: tr("取消")) { choosing = false }
        HStack {
          Image(systemName: "magnifyingglass").foregroundColor(.secondary)
          TextField(tr("搜索站点"), text: $siteFilter).textFieldStyle(.plain)
          if !siteFilter.isEmpty {
            Button { siteFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
              .accessibilityLabel(Text(tr("清空")))
          }
        }.padding(.horizontal, 12).frame(minHeight: 46)
          .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        let visibleKeys = Set(filteredSites.map(\.key))
        HStack {
          Button(tr("全选")) { excluded.subtract(visibleKeys) }
          Button(tr("取消全选")) { excluded.formUnion(visibleKeys) }
          Spacer()
          Text(tr("已选 {count}").replacingOccurrences(of: "{count}", with: String(visibleKeys.subtracting(excluded).count)))
            .font(.caption).foregroundColor(.secondary)
        }.disabled(visibleKeys.isEmpty)
        List(filteredSites) { site in
          Toggle(site.name ?? site.key, isOn: Binding(get: { !excluded.contains(site.key) }, set: { include in
            if include { excluded.remove(site.key) } else { excluded.insert(site.key) }
          }))
        }
        if let status { Text(tr(status)) }
        HStack {
          Button(tr("取消")) { choosing = false }
          Spacer()
          Button(tr("应用")) {
            guard !saving else { return }
            saving = true
            Task {
              defer { saving = false }
              do {
                guard let library = InstalledSources.library else { throw SiteReadError.malformed }
                try await session.setSearchExcluded(excluded)
                scope = try await session.searchScope(library,category: domain,preferred: preferred,metadataOnly: metadataOnly)
                status = nil
                choosing = false
                group = nil
                pendingSearch = !term.isEmpty
                rows = []
                revision += 1
              } catch { status = "保存失败，请重试" }
            }
          }.buttonStyle(.borderedProminent).controlSize(.large)
        }
      }.padding().disabled(saving).interactiveDismissDisabled(saving).parkSheet()
    }
  }

  private func editHistory(_ edit: KeywordHistoryEdit) {
    let key = historyScope
    Task {
      do {
        let saved = try await session.searchHistory(key,edit: edit)
        if key == historyScope { history = saved; historyError = false }
      } catch { if key == historyScope { historyError = true } }
    }
  }

  private func submit() {
    guard scope != nil else { return }
    typing = false
    group = nil
    term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    pendingSearch = !term.isEmpty
    if !metadataOnly && !incognito && !term.isEmpty { editHistory(.remember(term: term)) }
    rows = []
    revision += 1
  }
}
