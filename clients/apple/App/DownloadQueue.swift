import Network
import CryptoKit
import ParkCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
  import UIKit
#endif

@MainActor final class DownloadQueue: ObservableObject {
  let exports = ComicExportJobs()
  let recordings = BroadcastRecorder()
  @Published private(set) var revision = 0
  @Published private(set) var failed = false
  private var windows = Set<UUID>()
  private var monitor: NWPathMonitor?
  @Published private(set) var wifiOnly = false
  @Published private(set) var wifi: Bool?
  private var foreground = true
  private var requested = false
  private var worker: Task<Void, Never>?
  @Published private(set) var failures: [LibraryWorkID: String] = [:]
  private let failureStore = "park.transfer.reasons.v1"
  private var retryOnce = Set<LibraryWorkID>()
  @Published private(set) var priority:LibraryWorkID?
  private var constrained=false
  func prioritize(_ id:LibraryWorkID) {
    priority = priority == id ? nil : id
    refresh()
  }
  private func scheduling()->(LibraryWorkID?,Bool) {
    (priority,constrained && !UserDefaults.standard.bool(forKey:"park.download.fullSpeed"))
  }
  private var rememberFailures = false
  private var privateMode = true
  private var attempts = TransferAttempts()
  private func beginAttempt(_ id: LibraryWorkID, _ token:UUID) {
    attempts[id] = token
  }
  func updatePrivacy(_ incognito: Bool) {
    guard privateMode != incognito else { return }
    attempts.removeAll()
    retryOnce.removeAll()
    privateMode = incognito
    failures.removeAll()
    rememberFailures = !incognito
    revision += 1
  }

  private func opaqueKey(_ id:LibraryWorkID)->String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let bytes = (try? encoder.encode(id)) ?? Data()
    return Data(SHA256.hash(data:bytes)).base64EncodedString()
  }
  func lastFailure(_ work:LibraryWork)->String? {
    guard work.downloadStatus == 4 else { return nil }
    guard !privateMode else { return nil }
    if let value = failures[work.libraryID] { return value }
    guard rememberFailures && !privateMode else { return nil }
    return UserDefaults.standard.dictionary(forKey:failureStore)?[opaqueKey(work.libraryID)] as? String
  }
  func clearResolvedFailure(_ id:LibraryWorkID) {
    if failures[id] != nil || (!privateMode && UserDefaults.standard.dictionary(forKey:failureStore)?[opaqueKey(id)] != nil) {
      forget(id)
    }
  }
  private func forget(_ id:LibraryWorkID) {
    failures[id] = nil
    var history = UserDefaults.standard.dictionary(forKey:failureStore) ?? [:]
    if history.removeValue(forKey:opaqueKey(id)) != nil { UserDefaults.standard.set(history,forKey:failureStore) }
  }

  func transfer(_ id: LibraryWorkID) async -> TransferSnapshot? {
    await session?.currentTransfer(id)
  }

  private func recordFailure(_ id: LibraryWorkID, _ token:UUID, _ reason: SourceFailure?, retry: Bool = false) async {
    guard attempts.accepts(id,token) else { return }
    if case .Cancelled? = reason { return }
    guard !Task.isCancelled else { return }
    // Re-read privacy settings: a transfer can outlive a settings change.
    let privacy = try? await session?.privacySettings()
    guard !Task.isCancelled, let item = try? await session?.libraryWorks().first(where: { $0.libraryID == id }),
          item.downloadStatus == 4, item.pendingDeletion == nil, !Task.isCancelled, attempts[id] == token else { return }
    attempts[id] = nil
    if retry { scheduleRetry(id, reason) }
    guard !privateMode, privacy?.incognito == false else { return }
    rememberFailures = privacy != nil && privacy?.incognito != true
    if failures.count >= 128 && failures[id] == nil, let first = failures.keys.first {
      failures.removeValue(forKey: first)
    }
    switch reason {
    case .Network, .Connection, .Dns: failures[id] = "网络连接失败"
    case .Timeout, .ReceiveTimeout: failures[id] = "下载超时"
    case .Storage: failures[id] = "下载存储错误"
    case .NotFound: failures[id] = "内容不存在或已被删除"
    case .AccessDenied: failures[id] = "访问受限，请在原站检查权限"
    case .FirewallBlocked: failures[id] = "站点拒绝了当前网络的访问，请更换网络或代理后重试"
    case .LoginRequired: failures[id] = "需要登录"
    case .Configuration: failures[id] = "站点设置无效"
    case .ConfirmationRequired: failures[id] = "需要确认访问"
    case .Parse: failures[id] = "站点返回了无效结果"
    case .Unavailable: failures[id] = "下载资源不可用"
    case .Unsupported: failures[id] = "不支持离线保存"
    default: failures[id] = "下载失败"
    }
    guard rememberFailures && !privateMode else { return }
    var history = UserDefaults.standard.dictionary(forKey:failureStore) ?? [:]
    let key = opaqueKey(id)
    if history.count >= 128 && history[key] == nil, let first = history.keys.first { history[first] = nil }
    history[key] = failures[id]
    UserDefaults.standard.set(history,forKey:failureStore)
  }
  private var queueChanges: AsyncStream<Void>.Continuation?
  private var session: ProgressSession?
  private var gameGrants: [[String]: GameLinks] = [:]
  #if os(iOS)
    @Published private(set) var systemExpirations = 0
    private var allowanceEpoch = UUID()
    private var allowance = UIBackgroundTaskIdentifier.invalid
  #endif

  func attach(_ window: UUID) {
    guard windows.insert(window).inserted, monitor == nil else { return }
    let monitor = NWPathMonitor()
    self.monitor = monitor
    monitor.pathUpdateHandler = { [weak self, weak monitor] path in
      let limited=path.isConstrained || path.isExpensive
      let network = path.status == .satisfied ? path.usesInterfaceType(.wifi) : nil
      Task { @MainActor in
        guard let self, let monitor, self.monitor === monitor else { return }
        let changed=self.constrained != limited
        self.constrained=limited
        guard self.wifi != network else { if changed { self.refresh() }; return }
        self.wifi = network
        self.worker?.cancel()
        self.refresh()
      }
    }
    monitor.start(queue: DispatchQueue(label: "park.download.network"))
  }

  func detach(_ window: UUID) {
    windows.remove(window)
    guard windows.isEmpty else { return }
    recordings.stopAll()
    monitor?.cancel()
    monitor = nil
    wifi = nil
    requested = false
    worker?.cancel()
  }

  func transition(_ phase: ScenePhase) {
    if phase == .active {
      foreground = true
      #if os(iOS)
      DownloadScheduler.shared.foreground()
      #endif
      refresh()
    } else if phase == .background {
      foreground = false
      #if os(iOS)
        if worker != nil || requested { DownloadScheduler.shared.schedule() }
        if allowance == .invalid { worker?.cancel() }
      #endif
    }
  }

  func toggle(_ work: LibraryWork, resume: Bool, fallback: ProgressSession) async {
    do {
      try await (session ?? fallback).setDownloadQueued(work, resume: resume)
      attempts[work.libraryID] = nil
      retryOnce.remove(work.libraryID)
      if resume { forget(work.libraryID) }
      revision += 1
      refresh()
    } catch { failed = true }
  }

  func change(_ works: [LibraryWork], resume: Bool, fallback: ProgressSession) async throws {
    try await (session ?? fallback).changeQueue(works, resume: resume)
    for work in works {
      attempts[work.libraryID] = nil
      retryOnce.remove(work.libraryID)
      if resume { forget(work.libraryID) }
    }
    revision += 1
    refresh()
  }

  func refresh() {
    requested = true
    queueChanges?.yield(())
    startIfNeeded()
  }

  private func changesWhileDownloading() -> AsyncStream<Void> {
    queueChanges?.finish()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { queueChanges = $0 }
  }

  func importComic(_ url: URL, chapterTitle: String, fallback: ProgressSession) async throws {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    try await (session ?? fallback).importComic(from: url, chapterTitle: chapterTitle)
    revision += 1
  }

  func remove(_ work: LibraryWork, fallback: ProgressSession) async throws {
    defer { revision += 1 }
    try await (session ?? fallback).removeDownload(work)
    attempts[work.libraryID] = nil
    retryOnce.remove(work.libraryID)
    forget(work.libraryID)
    refresh()
  }

  func recoverRecord(_ work: LibraryWork, remove: Bool, fallback: ProgressSession) async throws {
    let library = session ?? fallback
    defer { revision += 1 }
    if remove {
      try await library.removeInvalidDownloadRecord(work)
      attempts[work.libraryID] = nil
      retryOnce.remove(work.libraryID)
      forget(work.libraryID)
      refresh()
    }
    else {
      try await library.retryDownloadRecord(work)
      attempts[work.libraryID] = nil
      retryOnce.remove(work.libraryID)
      forget(work.libraryID)
      refresh()
    }
  }

  func removeRead(fallback: ProgressSession) async throws -> UInt64 {
    let count = try await (session ?? fallback).deleteReadDownloads()
    if count > 0 { revision += 1; refresh() }
    return count
  }

  func didEnqueue() {
    revision += 1
    refresh()
  }

  func changeWiFiRule() {
    // A worker that was admitted on cellular must stop before re-evaluating its new admission rule.
    worker?.cancel()
    refresh()
  }

  func enqueueGame(_ resolved: ResolvedGameResource, key: [String], title: String, fallback: ProgressSession) async throws {
    let grant = resolved.links
    gameGrants[key] = grant
    do { try await (session ?? fallback).enqueueGame(grant, title: title) }
    catch {
      if gameGrants[key] === grant { gameGrants.removeValue(forKey: key) }
      throw error
    }
    Task { [weak self, weak grant] in
      try? await Task.sleep(nanoseconds: 120_000_000_000)
      if let self, let grant, self.gameGrants[key] === grant { self.gameGrants.removeValue(forKey: key) }
    }
    didEnqueue()
  }

  func changeGame(_ item: GameDownloadRecord, action: String, fallback: ProgressSession) async throws {
    try await (session ?? fallback).changeGameDownload(item.key, action: action)
    if action != "resume" { gameGrants.removeValue(forKey: item.key) }
    didEnqueue()
  }

  private func startIfNeeded() {
    guard requested, !windows.isEmpty, foreground, let wifi, worker == nil,
      let library = InstalledSources.library else { return }
    requested = false
    failed = false
    #if os(iOS)
      let epoch = UUID()
      allowanceEpoch = epoch
      allowance = UIApplication.shared.beginBackgroundTask(withName: "Download") { [weak self] in
        guard self?.allowanceEpoch == epoch else { return }
        self?.systemExpirations += 1
        self?.worker?.cancel()
        self?.endAllowance()
      }
    #endif
    worker = Task {
      do {
        let opened = try await ProgressSession.openApplicationLibrary()
        session = opened
        // Only publish changes in ownership, not every chunk of each transfer.
        let monitor = Task { @MainActor in
          var last = Set<LibraryWorkID>()
          while !Task.isCancelled {
            do { try await Task.sleep(nanoseconds: 850_000_000) } catch { return }
            let running = await opened.runningTransferIDs()
            guard !Task.isCancelled else { return }
            if running != last {
              last = running
              revision += 1
            }
          }
        }
        defer { monitor.cancel() }
        let privacy = try? await opened.privacySettings()
        wifiOnly = privacy?.downloadWifiOnly == true
        rememberFailures = privacy != nil && privacy?.incognito != true
        if !UserDefaults.standard.bool(forKey:"park.retryOnce") { retryOnce.removeAll() }
        try await opened.processDownloads(library, wifi: wifi, gameGrant: { key in
          await self.takeGameGrant(key)
        }, scheduling:{ await self.scheduling() }, observeQueue: { await self.changesWhileDownloading() }, beginAttempt: { await self.beginAttempt($0,$1) }, currentAttempt: { await self.attempts.accepts($0,$1) }, reportFailure: { id, token, error in
          await self.recordFailure(id, token, error, retry: true)
        }) {
          await self.downloadChanged()
        }
        if !retryOnce.isEmpty && foreground && !Task.isCancelled {
          let retryIDs = retryOnce
          try await Task.sleep(nanoseconds:3_000_000_000)
          guardRetry: if foreground && (!wifiOnly || self.wifi==true) && UserDefaults.standard.bool(forKey:"park.retryOnce") {
            let works = try await opened.libraryWorks()
            let items = works.filter {
              retryIDs.contains($0.libraryID) && retryOnce.contains($0.libraryID) && $0.downloadStatus == 4 && !$0.invalidDownload && $0.pendingDeletion == nil
            }
            if items.isEmpty { retryOnce.subtract(retryIDs); break guardRetry }
            try Task.checkCancellation()
            guard foreground && (!wifiOnly || self.wifi==true) && UserDefaults.standard.bool(forKey:"park.retryOnce") else { break guardRetry }
            let resumed = try await opened.retryFailedDownloads(items)
            retryOnce.subtract(retryIDs)
            for id in resumed { forget(id) }
            if resumed.isEmpty { break guardRetry }
            revision += 1
            try await opened.processDownloads(library,wifi:wifi,gameGrant:{ key in await self.takeGameGrant(key) },
              scheduling:{ await self.scheduling() }, observeQueue:{ await self.changesWhileDownloading() },
              beginAttempt: { await self.beginAttempt($0,$1) }, currentAttempt: { await self.attempts.accepts($0,$1) }, reportFailure:{ id,token,error in await self.recordFailure(id,token,error) }) { await self.downloadChanged() }
          }
        }
      } catch { if !Task.isCancelled { failed = true } }
      await session?.close()
      queueChanges?.finish()
      queueChanges = nil
      session = nil
      worker = nil
      attempts.removeAll()
      retryOnce.removeAll()
      #if os(iOS)
        endAllowance()
      #endif
      startIfNeeded()
    }
  }

  private func scheduleRetry(_ id:LibraryWorkID,_ error:SourceFailure?) {
    retryOnce.remove(id)
    guard UserDefaults.standard.bool(forKey:"park.retryOnce"), !Task.isCancelled else { return }
    switch error { case .Network,.Timeout,.ReceiveTimeout,.Dns,.Connection: break; default: return }
    if retryOnce.count < 128 { retryOnce.insert(id) }
  }
  func downloadChanged() { revision += 1 }
  private func takeGameGrant(_ key: [String]) -> GameLinks? { gameGrants.removeValue(forKey: key) }

  #if os(iOS)
    private func endAllowance() {
      allowanceEpoch = UUID()
      if allowance != .invalid { UIApplication.shared.endBackgroundTask(allowance) }
      allowance = .invalid
    }
  #endif
}

@MainActor final class DownloadSelection: ObservableObject {
  @Published var offlineOnly = false
  @Published var bySize = false
  @Published private(set) var sizes: [LibraryWorkID:UInt64] = [:]
  @Published private(set) var measuring = false
  @Published private(set) var missingSizes = false

  func measure(_ works:[LibraryWork],session:ProgressSession) async {
    guard bySize else { sizes = [:]; measuring = false; return }
    measuring = true
    var result = [LibraryWorkID:UInt64]()
    var failed = false
    for work in works where work.downloaded && !work.invalidDownload && work.pendingDeletion == nil {
      guard !Task.isCancelled else { return }
      do { result[work.libraryID] = try await session.downloadInfo(work).bytes }
      catch { failed = true }
    }
    guard !Task.isCancelled else { return }
    sizes = result
    missingSizes = failed
    measuring = false
  }
  @Published var query = ""
  func matches(_ work: LibraryWork) -> Bool {
    query.isEmpty || work.title.localizedCaseInsensitiveContains(query) || work.source.localizedCaseInsensitiveContains(query)
  }
  @Published var status: Int32?
  @Published var kind: String?
  @Published private var siteKinds: [String: String] = [:]
  @Published var selecting = false
  @Published var selected = Set<LibraryWorkID>()

  func matchesKind(_ work:LibraryWork) -> Bool {
    kind == nil || kind == (work.itemKind ?? siteKinds[work.source])
  }
  func rows(_ works: [LibraryWork]) -> [LibraryWork] {
    let filtered = works.filter { work in
      (!offlineOnly || (!work.chapters.isEmpty && work.pendingDeletion == nil)) && matches(work) && work.downloaded && !work.invalidDownload && (status == nil || work.downloadStatus == status)
        && matchesKind(work)
    }
    guard bySize else { return filtered }
    return filtered.sorted { sizes[$0.libraryID,default:0] > sizes[$1.libraryID,default:0] }
  }

  func loadSiteKinds(_ session: ProgressSession, sources: Set<String>) async throws {
    guard let library = InstalledSources.library else { return }
    let kinds = try await session.librarySourceKinds(library, sources: sources)
    try Task.checkCancellation()
    siteKinds = sources.reduce(into: [:]) { $0[$1] = kinds[$1] ?? "comic" }
  }

  func finish() {
    selected.removeAll()
    selecting = false
  }
}

@MainActor struct DownloadRowSelectionMenu: ViewModifier {
  let enabled: Bool
  let work: LibraryWork
  @ObservedObject var selection: DownloadSelection
  let tr: (String) -> String

  @ViewBuilder func body(content: Content) -> some View {
    if enabled && !selection.selecting {
      content.contextMenu {
        Button(tr("批量选择")) {
          selection.selected = [work.libraryID]
          selection.selecting = true
        }
      }
    } else { content }
  }
}

@MainActor struct InvalidDownloadRow: View {
  let work: LibraryWork
  let session: ProgressSession
  let tr: (String) -> String
  @EnvironmentObject private var queue: DownloadQueue
  @State private var confirming = false
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(tr("下载记录恢复失败")).font(.headline)
      Text(work.source)
      Text(tr("原始记录和本地文件已保留，可以重试或仅移除记录。"))
      if let error { Text(tr(error)).foregroundStyle(.secondary) }
      HStack {
        Button(tr("重试")) { recover(remove: false) }
        Button(tr("移除记录"), role: .destructive) { confirming = true }
      }.buttonStyle(.borderless).disabled(busy)
    }
    .alert(tr("移除损坏的下载记录？"), isPresented: $confirming) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("移除记录"), role: .destructive) { recover(remove: true) }
    } message: { Text(tr("只移除无法恢复的下载记录，保留本地文件。")) }
  }

  private func recover(remove: Bool) {
    guard !busy else { return }
    busy = true
    error = nil
    Task {
      defer { busy = false }
      do {
        try await queue.recoverRecord(work, remove: remove, fallback: session)
      } catch { self.error = remove ? "删除失败，请重试" : "下载记录恢复失败，请前往下载页处理" }
    }
  }
}

@MainActor struct DownloadControls: View {
  @ObservedObject var selection: DownloadSelection
  @EnvironmentObject private var queue: DownloadQueue
  let works: [LibraryWork]
  let allWorks: [LibraryWork]
  let untypedSources: Set<String>
  let session: ProgressSession
  let tr: (String) -> String
  @State private var confirming = false
  @State private var targets: [LibraryWork] = []
  @State private var busy = false
  @State private var failed = false
  @State private var catalogFailed = false
  @State private var catalogRetry = 0
  @AppStorage("park.download.fullSpeed") private var fullSpeed=false
  @AppStorage("park.retryOnce") private var automaticRetry = false
  #if os(iOS)
  @AppStorage("park.backgroundDownloads") private var backgroundDownloads=false
  @ObservedObject private var scheduler=DownloadScheduler.shared
  #endif
  @State private var showLimits = false
  @State private var showImport = false
  @State private var importMessage: String?
  let showExports: () -> Void
  let manageCategories: () -> Void

  private struct SizeRequest: Equatable {
    let enabled: Bool
    let ids: [LibraryWorkID]
    let states: [Int32?]
    let retry: Int
  }
  @State private var sizeRetry = 0
  private var options: some View {
    let source = selection.bySize ? allWorks : []
    return HStack {
      Toggle(tr("按占用空间排序"),isOn:$selection.bySize)
      if selection.bySize {
        if selection.measuring { ProgressView() }
        else {
          Button { sizeRetry += 1 } label: {
            Label(tr(selection.missingSizes ? "重试":"刷新"), systemImage:selection.missingSizes ? "exclamationmark.arrow.circlepath":"arrow.clockwise")
          }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(minWidth:44,minHeight:44)
        }
      }
    }.task(id:SizeRequest(enabled:selection.bySize,ids:source.map(\.libraryID),states:source.map(\.downloadStatus),retry:sizeRetry)) {
      await selection.measure(source,session:session)
    }
  }

  var body: some View {
    Section {
      #if os(iOS)
      FolderUsage(session: session, tr: tr)
      #endif
      ParkLocalSearch(text: $selection.query, prompt: tr("搜索"), tr: tr)
        .onChange(of: selection.query) { _ in selection.finish() }
      DisclosureGroup {
      options
      Toggle(tr("离线可用"), isOn: $selection.offlineOnly).onChange(of: selection.offlineOnly) { _ in
        selection.finish()
        if selection.offlineOnly { selection.status = nil }
      }
      Picker(tr("媒体类型"), selection: $selection.kind) {
        Text(tr("全部")).tag(nil as String?)
        ForEach([("comic", "漫画"), ("video", "视频"), ("voice", "音声"), ("novel", "小说"), ("tavern", "酒馆"),
                 ("game", "游戏"), ("article", "吃瓜"), ("mixed", "混合"), ("unknown", "未知")], id: \.0) { kind, label in
          Text(tr(label)).tag(Optional(kind))
        }
      }.pickerStyle(.menu).onChange(of: selection.kind) { _ in selection.finish() }
      } label: {
        Label(tr("筛选与排序"),systemImage: selection.kind != nil || selection.offlineOnly || selection.bySize ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
      }
      let counts = Dictionary(grouping: allWorks.filter {
        ($0.downloaded || $0.invalidDownload) && selection.matches($0) && selection.matchesKind($0)
        && (!selection.offlineOnly || (!$0.invalidDownload && !$0.chapters.isEmpty && $0.pendingDeletion == nil))
      }, by: { $0.invalidDownload ? Int32(4) : $0.downloadStatus ?? -1 }).mapValues { $0.count }
      Picker(tr("下载状态"), selection: $selection.status) {
        Text(tr("全部")).tag(nil as Int32?)
        ForEach(Array(["等待下载", "下载中", "已暂停", "下载完成", "下载失败"].enumerated()), id: \.offset) { pair in
          Text(tr(pair.element) + " · " + String(counts[Int32(pair.offset), default: 0])).tag(Optional(Int32(pair.offset)))
        }
      }.pickerStyle(.menu).onChange(of: selection.status) { _ in selection.finish() }
      if selection.selecting {
        HStack {
          let keys = Set(works.map(\.libraryID))
          let all = !keys.isEmpty && keys.isSubset(of:selection.selected)
          Button(tr(all ? "取消全选" : "全选")) { selection.selected = all ? [] : keys }.disabled(keys.isEmpty)
          Spacer()
          Text("\(selection.selected.count) / \(works.count)").monospacedDigit().foregroundColor(.secondary)
        }.buttonStyle(.borderless)
        queueButton(resume: false, selected: true)
        queueButton(resume: true, selected: true)
        Button(tr("删除下载")) {
          targets = works.filter { selection.selected.contains($0.libraryID) }
          confirming = !targets.isEmpty
        }.disabled(selection.selected.isEmpty)
        Button(tr("取消")) { selection.finish(); failed = false }
      } else {
        if !works.isEmpty {
        HStack {
          Button(tr("批量选择")) { selection.selecting = true }.disabled(works.isEmpty)
          Spacer()
          Text(tr("匹配的任务") + " · " + String(works.count)).font(.caption).foregroundColor(.secondary)
        }.buttonStyle(.borderless)
        }
        if works.contains(where: { $0.downloadStatus == 4 && $0.pendingDeletion == nil }) {
          queueButton(resume: true, selected: false, failuresOnly: true)
        }
        DisclosureGroup(tr("管理")) {
        queueButton(resume: false, selected: false)
        queueButton(resume: true, selected: false)
        Toggle(tr("自动重试一次"),isOn:$automaticRetry)
        #if os(iOS)
        Toggle(tr("正在下载，切到后台后继续")+" · Wi-Fi",isOn:$backgroundDownloads)
          .onChange(of:backgroundDownloads) { enabled in
            if !enabled { scheduler.disable() }
          }
        if backgroundDownloads && scheduler.failed { Text(tr("无法启动后台下载，请返回应用后重试")).font(.caption) }
        #endif
        Toggle(tr("受限网络降低并发"),isOn:Binding(get:{ !fullSpeed },set:{ fullSpeed = !$0; queue.refresh() }))
        ParkLink(title: tr("下载并发设置"), symbol: "slider.horizontal.3", tone: .indigo) { showLimits = true }
          .parkPanel(isPresented: $showLimits) {
            DownloadLimitSettings(session: session, tr: tr, changed: queue.refresh, wifiChanged: queue.changeWiFiRule)
          }
        ParkLink(title: tr("导出文件"), symbol: "square.and.arrow.up", tone: .blue, action: showExports)
        ParkLink(title: tr("导入本地漫画"), symbol: "square.and.arrow.down", tone: .teal) { showImport = true }
          .fileImporter(isPresented: $showImport, allowedContentTypes: [.zip, UTType(filenameExtension: "cbz") ?? .archive]) { result in
            switch result {
            case .failure(let error):
              if (error as NSError).domain != NSCocoaErrorDomain || (error as NSError).code != NSUserCancelledError {
                importMessage = "无法读取文件，请重试"
              }
            case .success(let url):
              busy = true
              importMessage = nil
              Task {
                defer { busy = false }
                do {
                  try await queue.importComic(url, chapterTitle: tr("全本"), fallback: session)
                  importMessage = "已导入"
                } catch { importMessage = "导入失败，请检查文件格式" }
              }
            }
          }
        if let importMessage { Text(tr(importMessage)) }
        Button(tr("管理分类"), action: manageCategories)
        }
      }
      if failed { Text(tr("操作失败，请重试")) }
      if catalogFailed {
        Text(tr("站点加载失败，请重试"))
        Button(tr("重试")) { catalogRetry += 1 }
      }
    }
    .task(id: CatalogRequest(sources: selection.kind == nil ? [] : untypedSources, retry: catalogRetry)) {
      catalogFailed = false
      guard selection.kind != nil, !untypedSources.isEmpty else { return }
      do { try await selection.loadSiteKinds(session, sources: untypedSources) }
      catch { if !Task.isCancelled { catalogFailed = true } }
    }
    .disabled(busy)
    .alert(tr("删除下载？"), isPresented: $confirming) {
      Button(tr("删除"), role: .destructive) {
        busy = true; failed = false
        Task {
          defer { busy = false }
          do {
            for work in targets {
              try await queue.remove(work, fallback: session)
              selection.selected.remove(work.libraryID)
            }
            selection.finish()
          } catch { failed = true }
        }
      }
      Button(tr("取消"), role: .cancel) {}
    } message: {
      Text(tr("从下载列表移除「{title}」并删除已下载内容？")
        .replacingOccurrences(of: "{title}", with: targets.map(\.title).joined(separator: "\n")))
    }
  }

  private func queueButton(resume: Bool, selected: Bool, failuresOnly: Bool = false) -> some View {
    let scope = failuresOnly ? works : selected ? works.filter { selection.selected.contains($0.libraryID) } : allWorks
    let eligible = scope.filter { work in
      guard work.downloaded, !work.invalidDownload, work.pendingDeletion == nil, let state = work.downloadStatus else { return false }
      if failuresOnly { return state == 4 }
      return resume ? state == 2 || state == 4 : state == 0 || state == 1
    }
    let label = selected ? (resume ? "继续下载" : "暂停下载") : (resume ? "全部继续" : "全部暂停")
    let title = failuresOnly ? tr("重试") + " · " + tr("下载失败") + " (\(eligible.count))" : tr(label)
    return Button(title) {
      guard !busy else { return }
      busy = true
      failed = false
      Task {
        defer { busy = false }
        do {
          try await queue.change(eligible, resume: resume, fallback: session)
          if selected { selection.finish() }
        } catch { failed = true }
      }
    }.disabled(busy || eligible.isEmpty)
  }

  private struct CatalogRequest: Equatable {
    let sources: Set<String>
    let retry: Int
  }
}

@MainActor struct DownloadRemovalMenu: View {
  let work: LibraryWork
  let session: ProgressSession
  let tr: (String) -> String
  @EnvironmentObject private var queue: DownloadQueue
  @State private var editing = false
  @State private var confirming = false
  @State private var working = false
  @State private var failed = false
  @State private var choosingLine = false
  @State private var videoInfo: DownloadRowInfo?
  @State private var shareEpisode: OfflineChapter?

  var body: some View {
    if let pending = work.pendingDeletion {
      Button(tr("重试")) { remove(pending) }.disabled(working)
    } else {
      Menu(tr("更多")) {
        if work.media == "video", videoInfo.map({ info in info.chapters.contains { !info.completed.contains($0.id) } }) ?? true {
          Button(tr("选择下载线路")) { choosingLine = true }
        }
        if let info = videoInfo, info.chapters.count == 1, let chapter = info.chapters.first, info.completed.contains(chapter.id) {
          Button(tr("导出视频文件")) { shareEpisode = chapter }
        }
        if !work.chapters.isEmpty && work.media != "bundle" {
          Button(tr("管理章节")) { editing = true }
        }
        Button(tr("删除下载"), role: .destructive) { confirming = true }
      }
      .accessibilityLabel(Text(tr("更多") + " · " + work.title))
      .disabled(working)
      .task(id: queue.revision) {
        if work.media == "video" { videoInfo = try? await session.videoDownloadInfo(work) }
      }
      .parkPanel(isPresented: $choosingLine) {
        DownloadLinePicker(session: session, work: work, tr: tr)
      }
      .parkPanel(isPresented: Binding(get: { shareEpisode != nil }, set: { if !$0 { shareEpisode = nil } })) {
        if let chapter = shareEpisode {
          VideoEpisodeShare(session: session, work: work, chapter: chapter, tr: tr)
        }
      }
      .parkPanel(isPresented: $editing) {
        ChapterRemovalSheet(work: work, session: session, tr: tr)
      }
      .alert(tr("删除下载？"), isPresented: $confirming) {
        Button(tr("取消"), role: .cancel) {}
        Button(tr("删除"), role: .destructive) { remove([]) }
      } message: {
        Text(work.title + "\n" + tr(work.source == "local" ? "将删除书库中的导入副本，原始归档会保留。" : "已下载的文件也会一并删除。"))
      }
    }
    if failed { Text(tr("删除失败，请重试")) }
  }

  private func remove(_ chapters: [String]) {
    guard !working else { return }
    working = true
    failed = false
    Task {
      defer { working = false }
      do {
        if chapters.isEmpty { try await queue.remove(work, fallback: session) }
        else {
          defer { queue.downloadChanged() }
          try await session.removeDownloadedChapters(Set(chapters), from: work)
        }
      } catch { failed = true }
    }
  }
}

@MainActor private struct VideoEpisodeShare: View {
  private final class ExportedEpisode {
    let url: URL
    init(_ url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
  }
  let session: ProgressSession
  let work: LibraryWork
  let chapter: OfflineChapter
  let tr: (String) -> String
  @Environment(\.dismiss) private var dismiss
  @State private var file: ExportedEpisode?
  @State private var failed = false
  @State private var attempt = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(work.title).font(.headline)
      Text(chapter.title)
      if let file {
        FileShareButton(url: file.url, label: tr("分享")).fixedSize()
      } else if failed {
        Text(tr("无法读取文件，请重试")); Button(tr("重试")) { attempt += 1 }
      } else { ProgressView() }
      Button(tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
    }
    .padding()
    #if os(macOS)
    .frame(minWidth: 300, minHeight: 160)
    #endif
    .task(id: attempt) {
      failed = false
      do {
        guard file == nil else { return }
        let url = try await session.exportedVideoEpisode(ChapterKey(source: work.source, workId: work.workId, chapterId: chapter.id))
        let copy = ExportedEpisode(url)
        try Task.checkCancellation()
        file = copy
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

@MainActor private struct DownloadLinePicker: View {
  let session: ProgressSession
  let work: LibraryWork
  let tr: (String) -> String
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var queue: DownloadQueue
  @State private var episode: OfflineChapter?
  @State private var grant: VideoLines?
  @State private var failed = false
  @State private var saving = false
  @State private var attempt = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("选择下载线路")).font(.headline)
      Text(work.title)
      if let episode { Text(episode.title) }
      if let grant, let episode {
        List(Array(grant.options().enumerated()), id: \.offset) { index, line in
          Button(line.label) {
            guard !saving else { return }
            saving = true
            Task {
              defer { saving = false }
              let key = ChapterKey(source: work.source, workId: work.workId, chapterId: episode.id)
              do {
                try await session.chooseVideoDownloadLine(key: key, lines: grant, index: UInt32(index))
                queue.didEnqueue()
                dismiss()
              } catch { self.grant = nil; failed = true }
            }
          }.disabled(!grant.downloadEligible(index: Int32(index)))
          if !grant.downloadEligible(index: Int32(index)) {
            Text(tr("此线路不支持离线保存")).font(.caption).foregroundStyle(.secondary)
          }
        }
      } else if failed {
        Text(tr("加载失败"))
        Button(tr("重试")) { attempt += 1 }
      } else { ProgressView() }
      Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
    }
    .padding().disabled(saving).interactiveDismissDisabled(saving).parkSheet(compact: true)
    #if os(macOS)
    .frame(minWidth: 320, minHeight: 260)
    #endif
    .task(id: attempt) {
      failed = false
      do {
        let info = try await session.videoDownloadInfo(work)
        guard let next = info.chapters.first(where: { !info.completed.contains($0.id) }),
              let library = InstalledSources.library else { throw SiteReadError.malformed }
        let lines = try await session.videoChoices(library, key: ChapterKey(source: work.source, workId: work.workId, chapterId: next.id))
        try Task.checkCancellation()
        guard !lines.options().isEmpty else { throw SiteReadError.malformed }
        episode = next
        grant = lines
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

@MainActor private struct ChapterRemovalSheet: View {
  let work: LibraryWork
  let session: ProgressSession
  let tr: (String) -> String
  @EnvironmentObject private var queue: DownloadQueue
  @Environment(\.dismiss) private var dismiss
  @State private var selected = Set<String>()
  @State private var confirming = false
  @State private var working = false
  @State private var failed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("管理章节")).font(.headline)
      Text(work.title)
      List(work.chapters, id: \.id) { chapter in
        Toggle(chapter.title, isOn: Binding(get: { selected.contains(chapter.id) }, set: { checked in
          if checked { selected.insert(chapter.id) } else { selected.remove(chapter.id) }
        }))
      }
      if failed { Text(tr("删除失败，请重试")) }
      HStack {
        Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(tr("删除下载"), role: .destructive) { confirming = true }.disabled(selected.isEmpty)
      }
    }
    #if os(macOS)
    .frame(minWidth: 320, minHeight: 260)
    #endif
    .padding().disabled(working).interactiveDismissDisabled(working).parkSheet()
    .alert(tr("删除下载？"), isPresented: $confirming) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("删除"), role: .destructive) {
        guard !working, !selected.isEmpty else { return }
        working = true
        failed = false
        Task {
          defer { working = false; queue.downloadChanged() }
          do { try await session.removeDownloadedChapters(selected, from: work); dismiss() }
          catch { failed = true }
        }
      }
    } message: {
      Text(work.chapters.filter { selected.contains($0.id) }.map(\.title).joined(separator: "\n"))
    }
  }
}

@MainActor struct DownloadCategoryButton: View {
  let work: LibraryWork
  let session: ProgressSession
  let tr: (String) -> String
  @State private var editing = false

  var body: some View {
    Button(tr("分类")) { editing = true }.buttonStyle(.borderless)
      .accessibilityHint(Text(work.title))
      .accessibilityIdentifier("category:" + work.source + ":" + work.workId)
      .parkPanel(isPresented: $editing) { DownloadCategorySheet(work: work, session: session, tr: tr) }
  }
}

@MainActor struct DownloadCategorySheet: View {
  let work: LibraryWork
  let session: ProgressSession
  let tr: (String) -> String
  var favoriteOnly = false
  @Environment(\.dismiss) private var dismiss
  @State private var groups: [LibraryCategory]?
  @State private var selected = Set<Int64>()
  @State private var saving = false
  @State private var failed = false
  @State private var reload = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("分类")).font(.headline)
      Text(work.title)
      if let groups {
        if groups.isEmpty { Text(tr("还没有分类")) }
        ScrollView {
          VStack(alignment: .leading) {
            ForEach(groups, id: \.id) { row in
              Toggle(row.name, isOn: Binding(get: { selected.contains(row.id) }, set: { checked in
                if checked { selected.insert(row.id) } else { selected.remove(row.id) }
              }))
            }
          }
        }
      } else if !failed { ProgressView() }
      if failed {
        Text(tr("操作失败，请重试"))
        if groups == nil { Button(tr("重试")) { reload += 1 } }
      }
      HStack {
        Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(tr("确定")) {
          guard let groups, !saving else { return }
          let original = Set(groups.filter(\.selected).map(\.id))
          let added = Array(selected.subtracting(original)), removed = Array(original.subtracting(selected))
          if added.isEmpty && removed.isEmpty { dismiss(); return }
          saving = true
          Task {
            defer { saving = false }
            do {
              if favoriteOnly { try await session.editStoredFavoriteCategories(work, added: added, removed: removed) }
              else { try await session.editDownloadCategories(work, added: added, removed: removed) }
              dismiss()
            }
            catch { failed = true }
          }
        }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(groups?.isEmpty != false)
      }
    }
    .padding().disabled(saving).interactiveDismissDisabled(saving).parkSheet(compact: true)
    .task(id: reload) {
      do {
        let rows = try await session.downloadCategories(work)
        try Task.checkCancellation()
        selected = Set(rows.filter(\.selected).map(\.id)); groups = rows; failed = false
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

@MainActor private struct DownloadLimitSettings: View {
  let session: ProgressSession
  let tr: (String) -> String
  let changed: () -> Void
  let wifiChanged: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var values: [DownloadLimit: Int] = [:]
  @State private var wifiOnly: Bool?
  @State private var saving = false
  @State private var failed = false
  @State private var reload = 0

  private func label(_ limit: DownloadLimit) -> String {
    switch limit {
    case .sites: return tr("同时下载站点数")
    case .works: return tr("每站同时下载作品数")
    case .pages: return tr("每个下载任务的并发页数")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ParkSheetTitle(title: tr("下载并发设置"), closeLabel: tr("完成")) { dismiss() }.disabled(saving)
      Form {
      if values.isEmpty && !failed { ProgressView() }
      if let current=wifiOnly {
        Toggle(tr("仅在 Wi-Fi 下下载"),isOn:Binding(get:{current},set:{value in
          guard !saving, value != current else { return }
          saving=true
          Task {
            defer { saving=false }
            do { try await session.setDownloadsOnlyOnWiFi(value);wifiChanged();wifiOnly=value;failed=false }
            catch { failed=true }
          }
        })).disabled(saving)
      }
      ForEach(DownloadLimit.allCases, id: \.self) { limit in
        if let current = values[limit] {
          Picker(label(limit), selection: Binding(get: { current }, set: { value in
            guard value != current, !saving else { return }
            saving = true
            Task {
              defer { saving = false }
              do {
                try await session.setDownloadLimit(limit, to: value)
                changed()
                values = try await session.downloadLimits()
                failed = false
              } catch { failed = true }
            }
          })) {
            ForEach(1...8, id: \.self) { Text(String($0)).tag($0) }
          }.pickerStyle(.menu).disabled(saving)
        }
      }
      if failed {
        Text(tr("操作失败，请重试"))
        Button(tr("重试")) { reload += 1 }
      }
      }
    }
    .padding(.top).padding(.horizontal).parkSheet(compact: true)
    .interactiveDismissDisabled(saving)
    .task(id: reload) {
      do { values = try await session.downloadLimits(); wifiOnly=try await session.downloadsOnlyOnWiFi(); failed = false }
      catch { failed = true }
    }
  }
}

@MainActor final class ComicExportJobs: ObservableObject {
  struct Job: Identifiable {
    enum State { case running, done(Int), failed }
    let id = UUID()
    let work: LibraryWorkID
    let title: String
    let pdf: Bool
    var state: State = .running
  }
  @Published private(set) var jobs: [Job] = []
  @Published private(set) var revision = 0

  func running(_ work: LibraryWorkID, pdf: Bool) -> Bool {
    jobs.contains { job in
      guard job.work == work && job.pdf == pdf else { return false }
      if case .running = job.state { return true }
      return false
    }
  }

  func start(_ work: LibraryWork, pdfPages: Int32?) {
    let pdf = pdfPages != nil
    guard !running(work.libraryID, pdf: pdf) else { return }
    let job = Job(work: work.libraryID, title: work.title, pdf: pdf)
    jobs.insert(job, at: 0)
    let operation = Task {
      // 用户离开详情或关闭本窗口后，由独立会话完成已经接受的文件导出。
      let session = try await ProgressSession.openApplicationLibrary()
      do {
        let files = try await session.exportComic(work, pdfPages: pdfPages)
        await session.close()
        return files.count
      } catch {
        await session.close()
        throw error
      }
    }
    #if os(iOS)
    let allowance = UIApplication.shared.beginBackgroundTask(withName: "Comic export") { operation.cancel() }
    #endif
    Task {
      #if os(iOS)
      defer { if allowance != .invalid { UIApplication.shared.endBackgroundTask(allowance) } }
      #endif
      let result = await operation.result
      guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
      switch result {
      case .success(let count): jobs[index].state = .done(count)
      case .failure: jobs[index].state = .failed
      }
      revision += 1
    }
  }

  func dismiss(_ id: UUID) {
    jobs.removeAll { job in
      if case .running = job.state { return false }
      return job.id == id
    }
  }

  func fileRemoved() { revision += 1 }
}

@MainActor struct ComicExportActions: View {
  @ObservedObject var jobs: ComicExportJobs
  let work: LibraryWork
  let session: ProgressSession
  let tr: (String) -> String
  @State private var choosing = false
  @State private var limit: Int32 = 300
  @State private var failed = false
  private let choices: [Int32] = [100,300,1000,0]

  var body: some View {
    Menu(tr("导出")) {
      Button(tr("导出为 CBZ")) { jobs.start(work, pdfPages: nil) }.disabled(jobs.running(work.libraryID, pdf: false))
      Button(tr("导出为 PDF")) {
        Task {
          do {
            let saved = try await session.comicPdfLimit()
            limit = choices.contains(saved) ? saved : 300
            failed = false
            choosing = true
          } catch { failed = true }
        }
      }.disabled(jobs.running(work.libraryID, pdf: true))
    }
    .parkPanel(isPresented: $choosing) {
      VStack(alignment: .leading, spacing: 16) {
        Text(tr("导出 PDF")).font(.headline)
        Picker(tr("每个文件最多页数"), selection: $limit) {
          ForEach(choices, id: \.self) { value in
            Text(value == 0 ? tr("不限") : tr("{value0} 页").replacingOccurrences(of: "{value0}", with: String(value))).tag(value)
          }
        }
        Text(tr("超过页数或单个文件过大时自动分成多个文件；导出在后台进行。"))
        HStack {
          Button(tr("取消"), role: .cancel) { choosing = false }
          Button(tr("导出")) { choosing = false; jobs.start(work, pdfPages: limit) }
        }
      }.padding()
    }
    if jobs.running(work.libraryID, pdf: false) || jobs.running(work.libraryID, pdf: true) { ProgressView(tr("正在导出…")) }
    if failed { Text(tr("加载失败")) }
  }
}

@MainActor struct ComicExportShelf: View {
  private struct Removal: Identifiable {
    let id: URL
    let modified: Date
    let size: Int
  }
  @ObservedObject var jobs: ComicExportJobs
  let session: ProgressSession
  let tr: (String) -> String
  @Environment(\.dismiss) private var dismiss
  @State private var files: [URL] = []
  @State private var retry = 0
  @State private var failed = false
  @State private var removal: Removal?
  @State private var removeFailed = false
  var body: some View {
    let names = Dictionary(grouping: files, by: \.lastPathComponent)
    VStack(alignment: .leading) {
      HStack { Text(tr("导出文件")).font(.headline); Spacer(); Button(tr("完成")) { dismiss() } }.padding()
      List {
        if !jobs.jobs.isEmpty {
          Section(header: Text(tr("导出任务"))) {
            ForEach(jobs.jobs) { job in
              VStack(alignment: .leading) {
                Text(job.title + (job.pdf ? " · PDF" : " · CBZ"))
                switch job.state {
                case .running: ProgressView(tr("正在导出…"))
                case .failed:
                  Text(tr("导出失败，请重试"))
                  Button(tr("移除记录")) { jobs.dismiss(job.id) }
                case .done(let count):
                  Text(tr("已导出 {value0} 个文件").replacingOccurrences(of: "{value0}", with: String(count)))
                  Button(tr("移除记录")) { jobs.dismiss(job.id) }
                }
              }
            }
          }
        }
        Section(header: Text(tr("已导出"))) {
          if failed { Text(tr("加载失败")); Button(tr("重试")) { retry += 1 } }
          else if files.isEmpty && jobs.jobs.isEmpty { Text(tr("还没有导出文件")) }
          ForEach(files, id: \.self) { file in
            VStack(alignment: .leading) {
              SavedFileExportButton(url: file, filename: file.lastPathComponent, label: file.lastPathComponent, tr: tr)
              if (names[file.lastPathComponent]?.count ?? 0) > 1 { Text(verbatim: file.deletingLastPathComponent().path).font(.caption) }
              HStack {
                FileShareButton(url: file, label: tr("分享")).fixedSize()
                  .accessibilityHint(Text(verbatim: file.lastPathComponent))
                  .accessibilityIdentifier("export-share:" + file.lastPathComponent)
                if ["pdf", "cbz"].contains(file.pathExtension.lowercased()) {
                  Button(tr("删除"), role: .destructive) {
                    do {
                      let current = URL(fileURLWithPath: file.path)
                      let stat = try current.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                      guard let size = stat.fileSize, let modified = stat.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
                      removal = Removal(id: current, modified: modified, size: size)
                      removeFailed = false
                    } catch { removeFailed = true }
                  }
                  .accessibilityHint(Text(file.lastPathComponent))
                  .accessibilityIdentifier("export-delete:" + file.lastPathComponent)
                }
              }
            }
          }
          if removeFailed { Text(tr("操作失败，请重试")) }
        }
      }.buttonStyle(.borderless)
    }
    #if os(macOS)
    .frame(minWidth: 420, idealWidth: 500, minHeight: 320, idealHeight: 420)
    #endif
    .alert(item: $removal) { item in
      Alert(title: Text(tr("删除导出文件？")),
            message: Text(verbatim: (names[item.id.lastPathComponent]?.count ?? 0) > 1 ? item.id.path : item.id.lastPathComponent),
            primaryButton: .destructive(Text(tr("删除"))) {
              Task {
                do {
                  try await session.removeExportedComic(item.id, modified: item.modified, size: item.size)
                  jobs.fileRemoved()
                } catch { removeFailed = true; retry += 1 }
              }
            }, secondaryButton: .cancel(Text(tr("取消"))))
    }
    .task(id: jobs.revision + retry) {
      do { files = try await session.exportedComics(); failed = false }
      catch { if !Task.isCancelled { failed = true } }
    }
  }
}

struct DownloadSummary: View {
  let work: LibraryWork
  let tr: (String) -> String
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(work.title).font(.headline).foregroundColor(.primary)
      HStack {
        Text(work.source).lineLimit(1)
        if let status = work.downloadStatus, (0...4).contains(status) {
          let label = ["等待下载", "下载中", "已暂停", "下载完成", "下载失败"][Int(status)]
          Label(tr(label), systemImage: ["clock", "arrow.down.circle", "pause.circle", "checkmark.circle", "exclamationmark.triangle"][Int(status)])
            .foregroundColor(status == 4 ? Color.red : status == 3 ? Color.green : Color.accentColor)
        }
      }.font(.caption.weight(.medium)).foregroundColor(.secondary)
    }.padding(.vertical, 4)
  }
}


// Count the current chapter only once, even if its final snapshot overlaps a database update.
struct DownloadStats {
  let fraction: Double?
  let bytes: UInt64
  let complete: Int
  let count: Int
  let current: TransferSnapshot?
  init(info: DownloadRowInfo, transfer: TransferSnapshot?) {
    let finished = Set(info.completed)
    count = info.chapters.count
    complete = info.chapters.filter { finished.contains($0.id) }.count
    let live = transfer.flatMap { t in
      !finished.contains(t.chapter) && info.chapters.contains(where: { $0.id == t.chapter }) ? t : nil
    }
    current = live
    bytes = info.bytes.addingReportingOverflow(live?.written ?? 0).overflow ? UInt64.max : info.bytes + (live?.written ?? 0)
    if info.status == 3 { fraction = 1 }
    else if count == 0 || (count == 1 && (live?.expected ?? 0) == 0) { fraction = nil }
    else {
      let part = live.map { $0.expected > 0 ? min(1, Double($0.units) / Double($0.expected)) : 0 } ?? 0
      fraction = min(0.999, (Double(complete) + part) / Double(count))
    }
  }
}

struct DownloadRate {
  private var baseline: (time: Double, bytes: UInt64)?
  private var lastChange = 0.0
  private(set) var speed: Double?
  mutating func sample(_ bytes: UInt64, at time: Double) {
    guard let old = baseline, bytes >= old.bytes, time >= old.time else {
      baseline = (time, bytes); lastChange = time; speed = nil; return
    }
    if bytes == old.bytes {
      if time - lastChange >= 4 { speed = nil }
      return
    }
    let elapsed = time - old.time
    guard elapsed >= 0.65 else { return }
    let raw = Double(bytes - old.bytes) / elapsed
    speed = speed.map { $0 * 0.6 + raw * 0.4 } ?? raw
    baseline = (time, bytes)
    lastChange = time
  }
}

struct TransferReadout: View {
  let fraction: Double?
  let bytes: UInt64
  let total: UInt64?
  let speed: Double?
  let active: Bool
  let tr: (String) -> String

  private func size(_ n: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        if let fraction {
          ProgressView(value: fraction).progressViewStyle(.linear)
          Text("\(Int(fraction * 100))%").font(.subheadline.bold())
        } else if active {
          ProgressView().progressViewStyle(.linear)
        }
      }
      if bytes > 0 || total != nil {
        Text(size(bytes) + (total.map { " / " + size($0) } ?? ""))
      }
      if active, let speed, speed.isFinite, speed >= 1 {
        HStack {
          Text(size(UInt64(min(speed, 1e18))) + "/s").foregroundColor(.accentColor)
          if let total, total > bytes {
            let seconds = Double(total - bytes) / speed
            if seconds < 86400 {
              Text(tr("预计剩余") + " " + Self.duration(seconds))
            }
          }
        }
      }
    }.font(.caption).monospacedDigit().foregroundColor(.secondary)
  }
  private static func duration(_ seconds: Double) -> String {
    let format = DateComponentsFormatter()
    format.allowedUnits = [.hour, .minute, .second]
    format.maximumUnitCount = 2
    format.unitsStyle = .abbreviated
    return format.string(from: ceil(seconds)) ?? ""
  }
}

@MainActor struct WorkDownloadProgress: View {
  let work: LibraryWork
  let session: ProgressSession
  let tr: (String) -> String
  @EnvironmentObject private var queue: DownloadQueue
  @Environment(\.scenePhase) private var phase
  @State private var info: DownloadRowInfo?
  @State private var stats: DownloadStats?
  @State private var onlyMissing = false
  @State private var inspecting=false
  @State private var automaticRepair=false
  @State private var confirmRepair=false
  @State private var repairing=false
  @State private var repairFailed=false
  private func repair() async {
    guard !repairing,!problems.isEmpty,info?.status==3,!Task.isCancelled else { return }
    repairing=true
    defer { repairing=false }
    do {
      try await session.queueRepairs(work,ids:problems)
      problems=[]; checked=[]; repairFailed=false
      queue.refresh(); retry+=1
    } catch { repairFailed=true }
  }
  @ViewBuilder private var inspectionActions:some View {
    if info?.status==3 {
      Toggle(tr("检查后自动修复"),isOn:$automaticRepair).disabled(inspecting || repairing)
      if automaticRepair { Text(tr("将重新请求所选章节，可能消耗大量流量。")).font(.caption).foregroundColor(.secondary) }
    }
    Button(tr(inspecting ? "停止" : "检查本地文件")+" · "+String(checked.count)+"/"+String(info?.completed.count ?? 0)) {
      if inspecting { inspecting=false }
      else { repairFailed=false; inspecting=true }
    }.disabled(repairing)
    if !problems.isEmpty {
      Text(tr("无法读取文件，请重试")+" · "+String(problems.count)).foregroundColor(.orange)
      if !inspecting && info?.status==3 {
        Button(tr("修复异常章节")) { confirmRepair=true }.disabled(repairing)
          .confirmationDialog(tr("修复异常章节")+" · "+String(problems.count),isPresented:$confirmRepair,titleVisibility:.visible) {
            Button(tr("修复异常章节")) { Task { await repair() } }
          } message: { Text(tr("将重新请求所选章节，可能消耗大量流量。")) }
      }
    }
    if repairing { ProgressView() }
    if repairFailed { Text(tr("下载失败")).foregroundColor(.red) }
  }
  @State private var checked=Set<String>()
  @State private var problems=Set<String>()
  @State private var rate = DownloadRate()
  @State private var showing = false
  @State private var failed = false
  @State private var retry = 0
  private struct Refresh: Equatable {
    let id: LibraryWorkID
    let revision: Int
    let retry: Int
    let foreground: Bool
  }

  private func probe() async {
    guard phase == .active else { return }
    failed = false
    do {
      var previous: String?
      var ticks = 0
      var record = try await session.downloadInfo(work)
      while !Task.isCancelled {
        let running = record.status == 0 || record.status == 1
        let live = running ? await queue.transfer(work.libraryID) : nil
        if ticks > 0 && (previous != live?.chapter || ticks % 4 == 0) {
          record = try await session.downloadInfo(work)
        }
        try Task.checkCancellation()
        let value = DownloadStats(info: record, transfer: live)
        if previous != live?.chapter || live == nil { rate = DownloadRate() }
        if let live { rate.sample(live.written, at: ProcessInfo.processInfo.systemUptime) }
        previous = live?.chapter
        if ticks == 0 && record.status != 4 { queue.clearResolvedFailure(work.libraryID) }
        if info != record { info = record }
        stats = value
        if record.status != 0 && record.status != 1 { return }
        ticks += 1
        try await Task.sleep(nanoseconds: live == nil ? 1_200_000_000 : 750_000_000)
      }
    } catch { if !Task.isCancelled { failed = true } }
  }

  @ViewBuilder private var meter: some View {
    if let info, let stats {
      let live = stats.current
      let active = info.status == 1 || live != nil
      VStack(alignment: .leading, spacing: 6) {
        if let live, let chapter = info.chapters.first(where: { $0.id == live.chapter }) {
          Text(chapter.title).font(.subheadline).lineLimit(2)
        }
        TransferReadout(fraction: stats.fraction, bytes: stats.bytes,
          total: live.flatMap { stats.count == 1 && $0.direct && $0.expected > 0 ? $0.expected : nil },
          speed: rate.speed, active: active, tr: tr)
        if let live, !live.direct, live.expected > 0 {
          Label("\(live.units) / \(live.expected)", systemImage: work.media == "comic" ? "photo.stack" : "film")
            .font(.caption.monospacedDigit())
        }
        if info.status == 0 {
          if queue.wifi == nil { Label(tr("等待网络"),systemImage:"wifi.slash").font(.caption) }
          else if queue.wifi == false && queue.wifiOnly { Label(tr("等待 Wi-Fi"),systemImage:"wifi").font(.caption) }
        }
        if info.status == 4, let key = queue.lastFailure(work) {
          Text(tr(key)).foregroundColor(.red).font(.caption)
        }
        HStack {
          Text(tr(work.media == "video" ? "选集" : "章节") + "  \(stats.complete) / \(stats.count)")
          Spacer()
          Text(tr("下载详情"))
          Image(systemName: "chevron.forward")
        }.font(.caption.weight(.medium)).foregroundColor(.accentColor)
      }.padding(.vertical, 6).contentShape(Rectangle())
    }
  }

  var body: some View {
    VStack(alignment: .leading) {
      if failed { Button(tr("重试")) { retry += 1 }.buttonStyle(.borderless) }
      else if info != nil {
        if info?.status == 0 {
          Button { queue.prioritize(work.libraryID) } label: {
            Label(tr(queue.priority==work.libraryID ? "取消置顶" : "优先下载"),systemImage:queue.priority==work.libraryID ? "pin.fill" : "pin")
          }.buttonStyle(.borderless).font(.caption)
        }
        Button { showing = true } label: { meter }.buttonStyle(.plain)
          .parkPanel(isPresented: $showing) {
            VStack(spacing: 10) {
              ParkSheetTitle(title: tr("下载详情"), closeLabel: tr("完成")) { showing = false }
              Text(work.title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
              if let info, let stats {
                TransferReadout(fraction: stats.fraction, bytes: stats.bytes,
                  total: stats.current.flatMap { stats.count == 1 && $0.direct && $0.expected > 0 ? $0.expected : nil },
                  speed: rate.speed, active: info.status == 1 || stats.current != nil, tr: tr)
              }
              let done = Set(info?.completed ?? [])
              let chapters = info?.chapters ?? []
              let missing = chapters.filter { !done.contains($0.id) || problems.contains($0.id) }
              Toggle(tr("待下载章节")+" · \(missing.count)",isOn:$onlyMissing)
              if ["comic","video","novel"].contains(work.media) && !done.isEmpty {
                inspectionActions
              } else { Text(tr("仅检查下载记录")).font(.caption).foregroundColor(.secondary) }
              if info?.status == 4 && !missing.isEmpty {
                Button(tr("重试")) { Task { await queue.toggle(work,resume:true,fallback:session) } }
              }
              if info?.status == 4, let key = queue.lastFailure(work) {
                Text(tr(key)).font(.callout).foregroundColor(.red)
              }
              List(onlyMissing ? missing : chapters, id: \.id) { chapter in
                let complete = done.contains(chapter.id) && !problems.contains(chapter.id)
                let current = stats?.current?.chapter == chapter.id
                let state = complete ? "下载完成" : current ? "下载中" : info?.status == 2 ? "已暂停" :
                  info?.status == 4 ? "待下载章节" : "等待下载"
                VStack(alignment: .leading, spacing: 5) {
                  Text(chapter.title)
                  if problems.contains(chapter.id) { Text(tr("无法读取文件，请重试")).foregroundColor(.red) }
                  else if checked.contains(chapter.id) { Label(tr("已完成"),systemImage:"checkmark.circle").font(.caption) }
                  Text(tr(state)).font(.caption).foregroundColor(complete ? Color.green : current ? Color.accentColor : .secondary)
                }
              }.parkList()
            }.padding().parkSheet()
              .task(id:inspecting) {
                guard inspecting else { return }
                defer { if !Task.isCancelled { inspecting=false } }
                checked=[]; problems=[]
                for id in info?.completed ?? [] {
                  guard !Task.isCancelled else { return }
                  do {
                    let key=ChapterKey(source:work.source,workId:work.workId,chapterId:id)
                    if work.media=="video" {
                      let stream=try await session.offlineVideo(key)
                      try await MediaPreflight.verify(stream)
                    } else if work.media=="novel" {
                      _ = try await session.offlineNovel(key,locale:Locale.current.identifier,engine:"google")
                    } else {
                      let url=try FileManager.default.url(for:.cachesDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
                      let images=try await session.chapterImages(key,cache:url)
                      let total=images.count()
                      guard total>0 else { throw SiteReadError.malformed }
                      for index in 0..<total {
                        try Task.checkCancellation()
                        _ = try await session.pageImage(images,index:index)
                      }
                    }
                  } catch { if Task.isCancelled { return }; problems.insert(id) }
                  checked.insert(id)
                }
                if automaticRepair && inspecting && phase == .active { await repair() }
              }.onDisappear { inspecting=false; automaticRepair=false }
          }
      } else { ProgressView() }
    }.task(id: Refresh(id: work.libraryID, revision: queue.revision, retry: retry, foreground: phase == .active)) {
      await probe()
    }
  }
}

#if os(iOS)
@MainActor private struct FolderUsage: View {
  let session: ProgressSession
  let tr: (String) -> String
  @State private var bytes: Int64?
  @State private var free: Int64?
  @State private var refresh = 0
  @State private var reading = false
  @State private var failed = false
  var body: some View {
    Button { refresh += 1 } label: {
      HStack {
        VStack(alignment:.leading,spacing:4) {
          Label(tr("下载目录占用"), systemImage: "internaldrive")
          if let free {
            Text(tr("可用空间") + " · " + ByteCountFormatter.string(fromByteCount:free,countStyle:.file))
              .font(.caption).foregroundColor(free < 536870912 ? .orange : .secondary)
          }
        }
        Spacer()
        if reading { ProgressView() }
        else if failed { Text(tr("重试")) }
        else if let bytes { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        if !reading { Image(systemName: "arrow.clockwise").foregroundColor(.accentColor).accessibilityHidden(true) }
      }.font(.subheadline).monospacedDigit().frame(minHeight: 44).contentShape(Rectangle())
       .accessibilityHint(tr("刷新"))
    }.buttonStyle(.plain).disabled(reading).task(id: refresh) {
      reading = true
      defer { reading = false }
      do {
        free = await Task.detached(priority:.utility) {
          let info = try? FileManager.default.attributesOfFileSystem(forPath:NSHomeDirectory())
          return (info?[.systemFreeSize] as? NSNumber)?.int64Value
        }.value
        bytes = try await session.downloadFolderBytes()
        failed = false
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}
#endif
