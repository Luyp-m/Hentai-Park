import ParkCore
import SwiftUI

@MainActor struct AggregateSearchPage: View {
  let session: ProgressSession
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  var embedded=false
  var initialKeyword = ""
  var category: String? = nil
  var preferred: String? = nil
  var metadataOnly = false
  @AppStorage("park.savedQueries") private var savedQueries = Data()
  private var saved:[String] { (try? JSONDecoder().decode([String].self,from:savedQueries)) ?? [] }
  @AppStorage("park.search.presets") private var presets = Data()
  @AppStorage("park.search.useCache") private var useCache = true
  @AppStorage("park.search.aliases") private var aliasData = Data()
  @State private var selectedPreset:QueryPreset?
  @State private var editAliases = false
  @State private var aliasDraft = ""
  @State private var cached = false
  @State private var memory = [QueryPreset:SearchSnapshot]()
  private var configurations:[String:QueryPreset] {
    (try? JSONDecoder().decode([String:QueryPreset].self,from:presets)) ?? [:]
  }
  private var aliases:[String] { incognito ? [] : QueryAlias.find(query,in:aliasData) }
  private var cacheKey:QueryPreset {
    QueryPreset(term:term,category:domain,sites:scope?.sites.filter { scope?.excluded.contains($0.key)==false }.map(\.key) ?? [],grouped:combine)
  }
  private func bookmark() {
    var next=saved.filter { $0 != term }
    var scopes=configurations
    if !saved.contains(term) { next.insert(term,at:0); scopes[term]=cacheKey }
    else { scopes[term]=nil }
    if let bytes=try? JSONEncoder().encode(next),let state=try? JSONEncoder().encode(scopes) {
      savedQueries=bytes; presets=state
    }
  }
  private func restore(_ key:String) {
    guard let item=configurations[key], category == nil || category==item.category else { query=key; submit(); return }
    selectedPreset=item; combine=item.grouped; query=key
    if category==nil && selectedDomain != (item.category ?? "") { selectedDomain=item.category ?? "" }
    else { scope=nil; rows=[]; term=""; revision+=1; reload+=1 }
  }
  @State private var expandedScope = false
  @State private var localItems = [LibraryWork]()
  @State private var offlineChapter:OfflineSelection?
  private struct OfflineSelection:Identifiable {
    let work:LibraryWork
    let key:ChapterKey
    let id = UUID()
  }
  @State private var history: [String] = []
  @State private var historyError = false
  @State private var historyEpoch=UUID()
  @State private var initialConsumed=false
  @State private var selectedDomain = ""
  @State private var availableDomains: [String] = []
  private var domain: String? { category ?? (selectedDomain.isEmpty ? nil : selectedDomain) }
  private var historyScope: [String] { domain.map { ["domain",$0] } ?? ["all"] }

  @State private var scope: SearchScope?
  @State private var query = ""
  @State private var returnKey:[String]?
  @State private var submitted:QueryPreset?
  @FocusState private var typing: Bool
  @State private var term = ""
  @State private var revision = 0
  @State private var reload = 0
  @State private var active: AggregateSearch?
  @State private var rows: [SiteSearchSection] = []
  @State private var group: String?
  @State private var selected: (site: InstalledSite, item: SiteWork)?
  @State private var suggestedRoute:(site:InstalledSite,word:String)?
  private struct WorkChoice:Identifiable{
    let site:InstalledSite
    let work:String
    var id:[String]{[site.key,work]}
  }
  @State private var direct:WorkChoice?
  @State private var choices:[WorkChoice]=[]
  @State private var choicesFor:[String]=[]
  @State private var referenceError=false
  private var referenceKey:[String]{
    let word=query.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !incognito,!metadataOnly,!word.isEmpty,group==nil,direct==nil,suggestedRoute==nil,selected==nil else{return []}
    return [word,domain ?? "",locale]
  }
  @State private var suggestions:[String:[SiteQuerySuggestion]]=[:]
  @State private var suggestionsFor:[String]=[]
  private var suggestionSites:[InstalledSite]{
    guard let scope,!metadataOnly else{return []}
    return scope.sites.filter{$0.searchSuggestions && !scope.excluded.contains($0.key)}
  }
  private var suggestionKey:[String]{
    guard !incognito,typing,suggestedRoute==nil,selected==nil,group==nil else{return []}
    let word=query.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !word.isEmpty else{return []}
    return [word,locale]+suggestionSites.map(\.key)
  }
  @State private var choosing = false
  @State private var excluded = Set<String>()
  @State private var saving = false
  @State private var revealBlocked=false
  @State private var hidePreviews=false
  @State private var translatePrompt=false
  @State private var translatedWords:[String]=[]
  @State private var confirmReveal=false
  @State private var status: String?

  #if os(iOS)
  @Environment(\.parkStack) private var nativeBar
  #else
  private var nativeBar: Bool { false }
  #endif

  @State private var siteFilter = ""
  @State private var pendingSearch = false
  @State private var expandHistory = false
  @State private var saveData = true
  private var localSuggestions:[String] {
    let value = query.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !incognito, typing, !value.isEmpty, !metadataOnly else { return [] }
    var seen = Set<String>()
    return Array((following + history).filter { $0 != value && $0.localizedCaseInsensitiveContains(value) && seen.insert($0).inserted }.prefix(6))
  }
  @AppStorage("park.following") private var savedAuthors = Data()
  @AppStorage("park.groupTitles") private var combine = false
  private var following: [String] {
    incognito ? [] : (try? JSONDecoder().decode([String].self, from: savedAuthors)) ?? []
  }

  private var filteredSites: [InstalledSite] {
    let sites = scope?.sites ?? []
    guard !siteFilter.isEmpty else { return sites }
    return sites.filter { ($0.name ?? $0.key).localizedCaseInsensitiveContains(siteFilter) ||
      $0.key.localizedCaseInsensitiveContains(siteFilter) }
  }

  @ViewBuilder private var siteHints: some View {
    if !incognito, typing, !query.isEmpty, !metadataOnly {
      ParkFilterStrip {
        if choicesFor == referenceKey {
          ForEach(choices) { hit in
            Button((hit.site.name ?? hit.site.key)+" · "+hit.work) { typing=false; direct=hit }
          }
        }
        if suggestionsFor == suggestionKey {
          ForEach(suggestionSites) { source in
            if let matches=suggestions[source.key], !matches.isEmpty {
              Menu(source.name ?? source.key) {
                ForEach(matches,id:\.keyword) { match in
                  Button(match.label) { typing=false; suggestedRoute=(source,match.keyword) }
                }
              }
            }
          }
        }
      }
    }
  }

  private var searchHeader: some View {
    HStack(spacing: 8) {
      if !nativeBar && !embedded { ParkBack(title: tr("返回"), action: back) }
      ParkSearchField(text: $query, focus: $typing, tr: tr, identifier: "aggregate-keyword",
                      submit: { submit() }, clear: {
        term = ""; group = nil; rows = []; revision += 1; pendingSearch = false
      })
      Button(action: { submit() }) {
        Image(systemName: "arrow.forward.circle.fill").font(.title)
          .frame(width: 44, height: 44)
      }.accessibilityLabel(Text(tr("搜索"))).accessibilityIdentifier("aggregate-submit")
        .disabled(scope == nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }.padding(.horizontal, ParkGap.page).padding(.vertical, ParkGap.s)
  }

  @ViewBuilder private var filters: some View {
    if !metadataOnly || category == nil {
      ParkFilterStrip {
        if !metadataOnly {
          Menu(tr("更多")) {
            Button(tr("多语言搜索")) { typing=false; translatePrompt=true }.disabled(query.isEmpty)
            Button(tr(revealBlocked ? "隐藏被过滤内容":"显示被过滤内容")) {
              if revealBlocked { setReveal(false) } else { confirmReveal=true }
            }
            Button(tr(hidePreviews ? "显示预览内容":"隐藏预览内容")) { hidePreviews.toggle() }
          }
        }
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
        if !metadataOnly && !incognito {
          Menu {
            Toggle(tr("使用缓存结果"),isOn:$useCache)
            Button(tr("清空预览缓存")) { memory.removeAll(); cached=false }
            if !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
              Button(tr("搜索别名")) {
                aliasDraft=aliases.joined(separator:"\n"); editAliases=true
              }
            }
          } label: { Label(tr("更多"),systemImage:"ellipsis.circle") }
          .parkPanel(isPresented:$editAliases) {
            VStack {
              ParkSheetTitle(title:tr("搜索别名"),closeLabel:tr("保存")) {
                aliasData=QueryAlias.update(query,draft:aliasDraft,in:aliasData); editAliases=false
              }
              Text(query).font(.headline)
              Text("中文 / 日本語 / English").foregroundColor(.secondary)
              TextEditor(text:$aliasDraft).frame(minHeight:120)
              Button(tr("取消")) { editAliases=false }
            }.padding()
          }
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
    if !metadataOnly && query.isEmpty && !following.isEmpty {
      Section {
        DisclosureGroup(tr("已关注作者")) {
          ForEach(following, id: \.self) { name in
            HStack {
              Button(name) { query = name; submit() }.buttonStyle(.borderless)
              Spacer()
              FollowButton(name: name, tr: tr)
            }
          }
        }
      }
    }
    if !metadataOnly && !incognito && query.isEmpty && !history.isEmpty {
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

  private struct Match: Identifiable {
    let site: InstalledSite
    let item: SiteWork
    var id: [String] { [site.key, item.id] }
  }
  private func grouped(_ sections: [SiteSearchSection]) -> some View {
    let matches = sections.flatMap { row in row.items.map { Match(site: row.site, item: $0) } }
    let byTitle = Dictionary(grouping: matches) { entry in
      entry.item.title.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    let ranked=rankedTitles(Array(byTitle.keys),query:term)
    return ForEach(ranked, id: \.self) { key in
      if let entries = byTitle[key], let first = entries.first {
        DisclosureGroup(first.item.title + " · " + String(entries.count)) {
          ForEach(entries) { entry in
            Button(entry.site.name ?? entry.site.key) { selected = (entry.site, entry.item) }
              .buttonStyle(.borderless).disabled(!(metadataOnly ? entry.site.metadataDetail : entry.site.detail))
          }
        }
      }
    }
  }

  private var results: some View {
    let overview = group == nil && rows.count > 1
    let candidates = rows.filter { row in
      if let group { return row.id == group }
      return !row.items.isEmpty || row.error != nil || (!row.busy && row.hasNext)
    }
    // Keep each result attached to the source that actually returned it.
    let visible = candidates.filter { !$0.items.isEmpty } + candidates.filter { $0.items.isEmpty }
    let busy = rows.filter(\.busy).count
    return ScrollViewReader { proxy in
    List {
      if group == nil {
        if !incognito && !metadataOnly && !saved.isEmpty && term.isEmpty {
          Section(tr("应用内收藏")) {
            ForEach(saved,id:\.self) { value in
              Button { restore(value) } label: {
                VStack(alignment:.leading) {
                  Text(value)
                  if let preset=configurations[value] {
                    Text(tr("站点")+" · "+String(preset.sites.count)).font(.caption).foregroundColor(.secondary)
                  }
                }
              }
            }.onDelete { offsets in
              var values=saved; var conditions=configurations
              for i in offsets { conditions[values[i]]=nil }
              if let bytes=try? JSONEncoder().encode(conditions) { presets=bytes }
              values.remove(atOffsets:offsets)
              if let data=try? JSONEncoder().encode(values) { savedQueries=data }
            }
          }
        }
        historySection
      }
      if group == nil && !metadataOnly && !term.isEmpty {
        if !localItems.isEmpty {
          Section(tr("已下载")) {
            ForEach(localItems,id:\.libraryID) { item in
              DisclosureGroup(item.title) {
                Text(item.source).font(.caption)
                ForEach(item.chapters,id:\.id) { chapter in
                  Button(chapter.title) {
                    offlineChapter = OfflineSelection(work:item,key:ChapterKey(source:item.source,workId:item.workId,chapterId:chapter.id))
                  }.buttonStyle(.borderless)
                }
              }
            }
          }
        }
        if busy == 0 && !rows.isEmpty {
          let broken = rows.filter { $0.error != nil }
          HStack {
            Label(String(rows.filter { !$0.items.isEmpty }.count),systemImage:"checkmark.circle")
            Label(String(rows.filter { $0.error == nil && $0.items.isEmpty }.count),systemImage:"minus.circle")
            if !broken.isEmpty {
              Button(tr("重试失败站点")+" · "+String(broken.count)) {
                let batch = active
                Task { for row in broken { await batch?.more(site:row.id) } }
              }.buttonStyle(.borderless)
            }
          }.font(.subheadline)
        }
      }
      if group == nil && pendingSearch && visible.isEmpty { ParkPlaceholder(label:tr("加载中…")).listRowBackground(Color.clear) }
      if group == nil && (pendingSearch || busy > 0) {
        HStack {
          ProgressView().controlSize(.small)
          Text(tr("搜索")).font(.subheadline)
          Spacer()
          if !rows.isEmpty { Text("\(rows.count - busy) / \(rows.count)").monospacedDigit() }
        }.foregroundColor(.secondary).listRowBackground(Color.clear)
      }
      if overview { Toggle(tr("合并同名结果"), isOn: $combine) }
      if overview && combine { grouped(visible) }
      ForEach(visible) { row in
        Section {
          ForEach(row.items.prefix(overview ? (combine ? 0 : 3) : row.items.count)) { item in
            if metadataOnly ? row.site.metadataDetail : row.site.detail {
              Button { typing = false; returnKey = [row.site.key,item.id]; selected = (row.site, item) } label: {
                if hidePreviews { Text(item.title) }
                else { ParkResult(item: item, session: session, source: row.site.key) { Text(item.title) } }
              }.buttonStyle(.plain).id([row.site.key,item.id])
            } else { Text(item.title) }
          }
          if row.busy && group != nil { ParkLoading() }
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
            ParkNextPage(tr:tr,automatic:!saveData && row.page % 5 != 0 && !row.items.isEmpty && selected == nil && active != nil) {
              Task { await active?.more(site:row.id) }
            }.id(row.page)
          } else if row.items.isEmpty && !row.busy && row.error == nil {
            Label(tr("没有匹配的记录"),systemImage:"magnifyingglass").font(.subheadline).foregroundColor(.secondary)
          }
        } header: {
          ParkSiteHeading(name: row.site.name ?? row.site.key, count: row.items.count)
        }
      }
      if scope != nil && !term.isEmpty && !pendingSearch && visible.isEmpty && localItems.isEmpty && busy == 0 {
        Label(tr("暂无内容"), systemImage: "magnifyingglass").foregroundColor(.secondary)
          .frame(maxWidth: .infinity, minHeight: 90).listRowBackground(Color.clear)
      }
    }.parkList().parkDismissKeyboard().id(group ?? "")
    .onChange(of:selected == nil) { back in
      if back, let key = returnKey { proxy.scrollTo(key); returnKey=nil }
    }
    }
  }

  var body: some View {
    ParkDrill(presented: (selected != nil || suggestedRoute != nil || direct != nil) && InstalledSources.library != nil,
              pop: { selected = nil; suggestedRoute = nil; direct = nil }, destinationTitle: selected?.site.name ?? selected?.site.key ?? tr("详情")) {
      VStack(alignment: .leading, spacing: 8) {
        searchHeader
        siteHints
        if !metadataOnly && !query.isEmpty {
          let options = QueryAlias.variants(query,aliases:aliases)
          if !options.isEmpty {
            ParkFilterStrip {
              ForEach(options,id:\.self) { value in
                Button(value) { query=value; submit() }.lineLimit(1)
              }
            }
          }
          if cached {
            Button(tr("已缓存")+" · "+tr("刷新")) { memory[cacheKey]=nil; submit() }.font(.caption)
          }
        }
        if !localSuggestions.isEmpty {
          ParkFilterStrip {
            ForEach(localSuggestions,id:\.self) { word in
              Button { query = word; submit() } label: { Label(word,systemImage:"magnifyingglass").lineLimit(1) }
            }
          }
        }
        if group == nil {
          filters
          if !metadataOnly {
            HStack {
              #if os(iOS)
              ResourceWebSearch(keyword:query,incognito:incognito,tr:tr)
              if !incognito && !term.isEmpty {
                Button {
                  bookmark()
                } label: { Image(systemName:saved.contains(term) ? "star.fill" : "star").frame(width:44,height:44) }
                 .accessibilityLabel(tr(saved.contains(term) ? "取消收藏" : "加入收藏"))
              }
              #endif
              if preferred != nil && !expandedScope {
                Button(tr("搜索全部站点")) {
                  expandedScope = true; scope = nil; rows = []; term = ""; revision += 1; reload += 1
                }
              }
            }.font(.subheadline).padding(.horizontal)
          }
        }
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
        } else if scope == nil { ParkLoading() }
        results
      }.parkEdgeBack(enabled:!nativeBar) {
        if group != nil { group = nil } else { back() }
      }

    } next: {
      if let direct,let library=InstalledSources.library {
        SiteDetails(session:session,library:library,site:direct.site,workId:direct.work,preview:nil,locale:locale,incognito:incognito,tr:tr){self.direct=nil}
      }else if let target=suggestedRoute,let library=InstalledSources.library {
        SourceResults(session:session,library:library,site:target.site,locale:locale,incognito:incognito,tr:tr,
                      startingTag:DetailSearchTag(name:target.word),close:{suggestedRoute=nil})
          .id([target.site.key,target.word])
      }else if let selected, let library = InstalledSources.library {
        if metadataOnly {
          ReferenceDetailPage(session: session, library: library, site: selected.site, id: selected.item.id, locale:locale,incognito:incognito,domain:domain,tr: tr) { self.selected = nil }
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
    .task(id:referenceKey){
      let key=referenceKey;choices=[];choicesFor=[]
      guard let word=key.first,let lib=InstalledSources.library else{return}
      do{
        let matches=try await session.recognizedSearchWorks(lib,keyword:word,category:domain,linksOnly:false)
        try Task.checkCancellation();guard key==referenceKey else{return}
        choices=matches.map{WorkChoice(site:$0.0,work:$0.1)};choicesFor=key
      }catch{}
    }.task(id:suggestionKey){
      let key=suggestionKey;suggestions=[:];suggestionsFor=key
      guard key.count>2,let library=InstalledSources.library,let word=key.first else{return}
      do{try await Task.sleep(nanoseconds:300_000_000)}catch{return}
      let sites=suggestionSites
      // At most four active suggestion requests. One failing site does not remove another's rows.
      for i in stride(from:0,to:sites.count,by:4){
        await withTaskGroup(of:(String,[SiteQuerySuggestion]).self){g in
          for source in sites[i..<min(i+4,sites.count)]{
            g.addTask{[session,locale] in
              let value=(try? await session.querySuggestions(library,site:source,keyword:word,locale:locale)) ?? []
              return (source.key,value)
            }
          }
          for await (source,value) in g{
            guard !Task.isCancelled,key==suggestionKey else{g.cancelAll();return}
            suggestions[source]=value
          }
        }
        if Task.isCancelled || key != suggestionKey{return}
      }
    }.onChange(of:incognito){_ in
      returnKey=nil;submitted=nil
      memory.removeAll();cached=false;scope=nil;historyEpoch=UUID();history=[];historyError=false;initialConsumed=true
      typing=false;suggestions=[:];suggestedRoute=nil;selected=nil
      choices=[];choicesFor=[];direct=nil
      translatedWords=[];translatePrompt=false
      revealBlocked=false;hidePreviews=false
      query="";term="";rows=[];group=nil;revision+=1;reload+=1
    }
    .task(id: reload) {
      guard scope == nil else { return }
      do {
        guard let library = InstalledSources.library else { throw SiteReadError.malformed }
        let next = try await session.searchScope(library, category: domain, preferred: expandedScope ? nil : preferred, metadataOnly: metadataOnly)
        if category == nil && !metadataOnly && selectedDomain.isEmpty {
          let all = next
          try Task.checkCancellation()
          let available = Set(all.sites.compactMap(\.category))
          let known = appleCategoryOptions.map(\.id)
          availableDomains = known.filter(available.contains) + available.subtracting(known).sorted()
        }
        try Task.checkCancellation()
        let preset=selectedPreset
        selectedPreset=nil
        scope = preset.map { next.includeOnly(Set($0.sites)) } ?? next
        let privacy = try? await session.privacySettings()
        try Task.checkCancellation()
        saveData = privacy == nil || (privacy?.dataSavingMode ?? "off") != "off"
        if !metadataOnly && !incognito {
          let saved = try await session.searchHistory(historyScope)
          try Task.checkCancellation()
          history = saved
        }
        if preset != nil { submit() }
        else if expandedScope && !query.isEmpty { submit() }
        else if !initialConsumed && !initialKeyword.isEmpty && term.isEmpty { initialConsumed=true; query = initialKeyword; submit() }
        status = nil
      } catch { if !Task.isCancelled { status = "站点加载失败，请重试" } }
    }.task(id: term) {
      localItems = []
      guard !metadataOnly, !incognito, !term.isEmpty else { return }
      let key = term
      let matches = (try? await session.libraryWorks())?.filter {
        ["comic","novel","video","bundle"].contains($0.media) && $0.downloaded && !$0.invalidDownload && $0.pendingDeletion == nil && !$0.chapters.isEmpty &&
        ($0.title.localizedCaseInsensitiveContains(key) || $0.workId.caseInsensitiveCompare(key) == .orderedSame ||
          (resourceIdentity(key).count>=4 && resourceIdentity($0.workId)==resourceIdentity(key)))
      }
      if !Task.isCancelled && key == term { localItems = matches ?? [] }
    }.task(id: revision) { [revision] in
      guard let library = InstalledSources.library, let scope, !term.isEmpty else { return }
      let snapshotKey=cacheKey
      let cacheEnabled=useCache && !incognito && !metadataOnly && !revealBlocked && translatedWords.isEmpty
      if cacheEnabled && rows.isEmpty, let prior=memory[snapshotKey], Date().timeIntervalSince(prior.time)<180 {
        rows=prior.rows; cached=true; pendingSearch=false
      }
      let batch = AggregateSearch(session: session, library: library, keyword: term, scope: scope, revealBlocked: revealBlocked, translatedKeywords: translatedWords, resuming: rows)
      active = batch
      await batch.start()
      for await snapshot in batch.updates {
        guard !Task.isCancelled, active === batch, self.revision == revision else { break }
        pendingSearch = false
        rows = snapshot
        if cacheEnabled && useCache && !cached && !snapshot.isEmpty &&
          !snapshot.contains(where:{ $0.busy || $0.error != nil || $0.page>1 }) {
          if memory.count>=6,let oldest=memory.min(by:{ $0.value.time<$1.value.time })?.key { memory[oldest]=nil }
          memory[snapshotKey]=SearchSnapshot(rows:snapshot)
        }
      }
      await batch.close()
      if active === batch { active = nil }
    }
    .onReceive(NotificationCenter.default.publisher(for:.parkPreviewReset)) { _ in memory.removeAll(); cached=false }
    #if os(iOS)
    .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in memory.removeAll(); cached=false }
    #endif
    .onChange(of:useCache) { if !$0 { memory.removeAll(); cached=false } }
    .parkPanel(item:$offlineChapter) { entry in
      OfflineSearchReader(session:session,work:entry.work,initial:entry.key,locale:locale,tr:tr)
    }
    .alert(tr("内容已屏蔽"),isPresented:$confirmReveal){
      Button(tr("取消"),role:.cancel){};Button(tr("继续")){setReveal(true)}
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
        HStack(spacing: ParkGap.s) {
          Button(tr("全选")) { excluded.subtract(visibleKeys) }.buttonStyle(ParkActionStyle(kind:.secondary))
          Button(tr("取消全选")) { excluded.formUnion(visibleKeys) }.buttonStyle(ParkActionStyle(kind:.quiet))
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
    .sheet(isPresented:$translatePrompt){
      SearchTranslationPanel(session:session,library:InstalledSources.library,original:query.trimmingCharacters(in:.whitespacesAndNewlines),tr:tr,
                             close:{translatePrompt=false},accepted:{words in translatePrompt=false;submit(translations:words)})
    }
  }

  private func setReveal(_ flag:Bool){
    guard revealBlocked != flag else{return}
    revealBlocked=flag;active=nil;rows=[];revision+=1
  }

  private func editHistory(_ edit: KeywordHistoryEdit) {
    guard !incognito && !metadataOnly else{return}
    let key=historyScope, stamp=historyEpoch
    Task {
      do {
        let saved = try await session.searchHistory(key,edit: edit)
        if stamp==historyEpoch && key == historyScope { history = saved; historyError = false }
      } catch { if stamp==historyEpoch && key == historyScope { historyError = true } }
    }
  }

  private func submit(translations:[String]=[]) {
    guard scope != nil else { return }
    typing = false
    let input = query.trimmingCharacters(in:.whitespacesAndNewlines)
    if input == term, submitted == cacheKey, translatedWords == translations,
       pendingSearch || rows.contains(where:{ $0.busy }) { return }
    returnKey=nil
    statusReset();active=nil
    translatedWords=translations
    typing=false;suggestions=[:]
    group = nil
    cached=false
    term = input
    submitted=cacheKey
    pendingSearch = !term.isEmpty
    if !metadataOnly && !incognito && !term.isEmpty { editHistory(.remember(term: term)) }
    rows = []
    revision += 1
  }
  private func statusReset(){if referenceError{referenceError=false;status=nil}}
}

@MainActor struct SearchTranslationPanel:View {
  let session:ProgressSession
  let library:SourceLibrary?
  let original:String?
  let tr:(String)->String
  let close:()->Void
  let accepted:([String])->Void
  private let languages=[("zh-CN","简体中文"),("zh-TW","繁體中文"),("en","English"),("ja","日本語"),("ko","한국어"),("es","Español"),("ru","Русский"),("ar","العربية")]
  @State private var selected=Set<String>()
  @State private var ready=false
  @State private var error:String?
  @State private var loadID=0
  @State private var operation:Task<Void,Never>?
  @State private var generation=UUID()
  var body:some View {
    VStack(alignment:.leading){
      HStack{Text(tr(original==nil ? "目标语言":"多语言搜索")).font(.headline);Spacer();Button(tr("取消")){cancel();close()}}
      if let original{
        Text(original).textSelection(.enabled)
        Text(tr("将关键词翻译为所选语言，同时搜索原词和译词并合并结果。")).font(.caption)
        Text(tr("翻译时，所选标题、简介、标签、评论、正文、字幕、弹幕及搜索词会发送给 Google 翻译。已命中当前语言词包的内容不发送；账号凭据、Cookie 和阅读记录不作为翻译数据发送。")).font(.caption).foregroundStyle(.secondary)
      }
      if ready {
        List{
          ForEach(languages.indices,id:\.self){i in
            let opt=languages[i]
            Toggle(opt.1,isOn:Binding(get:{selected.contains(opt.0)},set:{on in if on{selected.insert(opt.0)}else{selected.remove(opt.0)}}))
          }
        }.disabled(operation != nil)
        if let error {Text(tr(error)).foregroundStyle(.secondary)}
        Button(tr(original==nil ? "保存":"多语言搜索")){apply()}
          .disabled(operation != nil || (original != nil && (selected.isEmpty || original?.isEmpty==true || library==nil)))
        if operation != nil {ProgressView()}
      }else if let error { Text(tr(error));Button(tr("重试")){self.error=nil;loadID+=1} }
      else{ProgressView()}
    }.padding().task(id:loadID){
      do{let words=try await session.searchTranslationTargets();try Task.checkCancellation();selected=Set(words);ready=true}
      catch{if !Task.isCancelled{self.error="保存失败，请重试"}}
    }.onDisappear{cancel()}
  }
  private func cancel(){generation=UUID();operation?.cancel();operation=nil}
  private func apply(){
    guard ready,operation==nil else{return}
    let targets=languages.map{$0.0}.filter(selected.contains)
    let ticket=UUID();generation=ticket;error=nil
    operation=Task{
      defer{if ticket==generation{operation=nil}}
      do{
        try await session.setSearchTranslationTargets(targets);try Task.checkCancellation()
        guard let original else{close();return}
        guard let library else{throw SiteReadError.malformed}
        var words:[String]=[]
        // A failed language does not discard other translations. Scope stays inside this sheet.
        for target in targets{
          try Task.checkCancellation()
          if let result=try? await session.translateTag(original,locale:target,library:library){
            let word=result.trimmingCharacters(in:.whitespacesAndNewlines)
            if !word.isEmpty{words.append(word)}
          }
        }
        try Task.checkCancellation()
        guard !words.isEmpty else{throw SiteReadError.malformed}
        var seen=Set([original.lowercased()])
        let unique=words.filter{seen.insert($0.lowercased()).inserted}
        if ticket==generation{accepted(unique)}
      }catch{if !Task.isCancelled,ticket==generation{self.error=original==nil ? "保存失败，请重试":"翻译失败，请重试"}}
    }
  }
}

@MainActor private struct OfflineSearchReader:View {
  let session:ProgressSession
  let work:LibraryWork
  let initial:ChapterKey
  let locale:String
  let tr:(String)->String
  @Environment(\.dismiss) private var dismiss
  @State private var current:ChapterKey?
  @State private var anchor:NovelReaderAnchor?
  var body:some View {
    let key = current ?? initial
    Group {
      if work.media == "video" {
        MovieReader(key:key,title:work.title,incognito:false,showBack:true,tr:tr,back:{ dismiss() },
                    immersive:true,episodes:work.chapters,selectEpisode:{ current = $0 })
      } else if work.media == "novel" {
        NovelReader(session:session,key:key,work:work,incognito:false,locale:locale,showBack:true,tr:tr,
                    back:{ dismiss() },changeChapter:{ current = $0 },navigationAnchor:$anchor)
      } else if work.media == "bundle" {
        BundleReaderPage(session:session,work:work,chapter:key.chapterId,incognito:false,tr:tr,back:{ dismiss() })
      } else {
        PageReader(incognito:false,tr:tr,session:session,key:key,work:work,showBack:true,back:{ dismiss() },changeChapter:{ current = $0 })
      }
    }.id(key)
  }
}

private struct QueryPreset:Codable,Hashable {
  let term:String
  let category:String?
  let sites:[String]
  let grouped:Bool
}
private struct SearchSnapshot {
  let rows:[SiteSearchSection]
  let time=Date()
}
enum QueryAlias {
  static func groups(_ data:Data)->[[String]] {
    (try? JSONDecoder().decode([[String]].self,from:data)) ?? []
  }
  static func find(_ term:String,in data:Data)->[String] {
    let value=term.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !value.isEmpty else { return [] }
    return groups(data).first { row in row.contains { $0.caseInsensitiveCompare(value) == .orderedSame } }?
      .filter { $0.caseInsensitiveCompare(value) != .orderedSame } ?? []
  }
  static func update(_ term:String,draft:String,in data:Data)->Data {
    var seen=Set<String>()
    let words=([term]+draft.components(separatedBy:.newlines)).map { String($0.trimmingCharacters(in:.whitespacesAndNewlines).prefix(180)) }
      .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(12)
    let edited=Set(words.map{$0.lowercased()})
    var rows=groups(data).map { $0.filter { !edited.contains($0.lowercased()) } }.filter{$0.count>1}
    if words.count>1 { rows.insert(Array(words),at:0) }
    return (try? JSONEncoder().encode(rows)) ?? data
  }
  static func variants(_ text:String, aliases:[String])->[String] {
    var output=aliases
    let candidate=text.folding(options:.widthInsensitive,locale:Locale(identifier:"en_US_POSIX"))
    if let range=candidate.range(of:#"(?i)\b[a-z]{2,9}[-_ ]?[0-9]{2,7}\b"#,options:.regularExpression) {
      let code=String(candidate[range]).uppercased()
      let letters=code.prefix(while:{$0.isLetter})
      let digits=code.filter{$0.isNumber}
      output.insert(String(letters)+"-"+digits,at:0)
      output.append(String(letters)+digits)
    }
    var seen=Set([text.lowercased()])
    return output.filter { seen.insert($0.lowercased()).inserted }
  }
}
