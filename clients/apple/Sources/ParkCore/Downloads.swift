import Foundation

private actor ExportDirectories {
  static let shared = ExportDirectories()

  func roots(current: URL, library: URL, remember: Bool) throws -> Set<URL> {
    #if os(iOS)
      return [current]
    #else
      let registry = library.appendingPathComponent("export_directories.json")
      let saved = FileManager.default.fileExists(atPath: registry.path)
        ? try JSONDecoder().decode([String].self, from: Data(contentsOf: registry)) : []
      guard saved.allSatisfy({ $0.hasPrefix("/") }) else { throw SiteReadError.malformed }
      var roots = Set(saved.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL })
      let inserted = roots.insert(current.standardizedFileURL).inserted
      if remember && inserted {
        try JSONEncoder().encode(roots.map(\.path).sorted()).write(to: registry, options: .atomic)
      }
      return roots
    #endif
  }
}

private struct DownloadPreferences: Decodable, Sendable {
  let adultConfirmed: Bool?
  let downloadWifiOnly: Bool?
  let downloadSiteConcurrency: Int?
  let downloadTaskConcurrency: Int?
  let downloadConcurrency: Int?
  let downloadDirectory: String?
  let pdfPagesPerFile: Int32?
  let language: String?

  func limit(_ value: Int?, default fallback: Int) -> UInt32 {
    UInt32(max(1, min(8, value ?? fallback)))
  }
}

public struct LibraryWorkID: Hashable, Sendable, Encodable {
  let source: String
  let work: String
}

public extension LibraryWork {
  var libraryID: LibraryWorkID { LibraryWorkID(source: source, work: workId) }
}

public enum DownloadLimit: String, CaseIterable, Sendable {
  case sites = "downloadSiteConcurrency"
  case works = "downloadTaskConcurrency"
  case pages = "downloadConcurrency"
}

extension ProgressSession {
  public func downloadsOnlyOnWiFi() async throws -> Bool {
    try await preferences(DownloadPreferences.self).downloadWifiOnly ?? false
  }
  public func setDownloadsOnlyOnWiFi(_ enabled: Bool) async throws {
    try await run { store, _ in try store.savePreference(name:"downloadWifiOnly",json:String(enabled)) }
  }
  public func enqueueVoiceNode(site:String, work:SiteWork, node:VoiceNode, folder:VoiceFolder? = nil) async throws {
    let prefs=try await preferences(DownloadPreferences.self)
    guard prefs.adultConfirmed == true else { throw SiteReadError.malformed }
    let current:VoiceNode
    if let folder {
      guard let owned=folder.entries.first(where:{$0.id==node.id && $0.name==node.name && $0.type==node.type}) else { throw SiteReadError.malformed }
      current=owned
    } else { current=node }
    var obj:[String:Any]=["id":current.id,"name":current.name,"type":current.type]
    if current.playable {
      let subtitles=folder?.subtitles(for:current).map(\.id) ?? current.subtitleIds ?? []
      if !subtitles.isEmpty { obj["subtitleIds"]=subtitles }
    }
    let json=String(decoding:try JSONSerialization.data(withJSONObject:obj),as:UTF8.self)
    let book=DownloadBook(source:site,work:work.id,title:work.title,media:"voice",domain:"voice",cover:nil,singleChapterId:nil)
    let target=try downloadDirectory(configured:prefs.downloadDirectory)
    try await run { store,_ in try store.enqueueAttachmentBundle(book:book,node:json,scope:nil,directory:target.path) }
  }
  public func downloadLimits() async throws -> [DownloadLimit: Int] {
    let settings = try await preferences(DownloadPreferences.self)
    return [
      .sites: Int(settings.limit(settings.downloadSiteConcurrency, default: 3)),
      .works: Int(settings.limit(settings.downloadTaskConcurrency, default: 1)),
      .pages: Int(settings.limit(settings.downloadConcurrency, default: 3)),
    ]
  }

  public func setDownloadLimit(_ limit: DownloadLimit, to value: Int) async throws {
    guard (1...8).contains(value) else { throw CocoaError(.coderInvalidValue) }
    try await run { store, _ in try store.savePreference(name: limit.rawValue, json: String(value)) }
  }

  public func comicPdfLimit() async throws -> Int32 {
    try await preferences(DownloadPreferences.self).pdfPagesPerFile ?? 300
  }

  public func importComic(from url: URL, chapterTitle: String) async throws {
    guard url.isFileURL, ["cbz", "zip"].contains(url.pathExtension.lowercased()) else {
      throw SiteReadError.malformed
    }
    let settings = try await preferences(DownloadPreferences.self)
    let destination = try downloadDirectory(configured: settings.downloadDirectory)
    try await run { store, request in
      _ = try store.importComic(archivePath: url.path, filename: url.lastPathComponent,
        directory: destination.path, chapterTitle: chapterTitle, request: request)
    }
  }

  public func exportComic(_ work: LibraryWork, pdfPages: Int32?) async throws -> [URL] {
    let settings = try await preferences(DownloadPreferences.self)
    guard work.downloaded, !work.invalidDownload, work.media == "comic", !work.chapters.isEmpty else {
      throw SiteReadError.malformed
    }
    let output = try downloadDirectory(configured: settings.downloadDirectory).appendingPathComponent("exports", isDirectory: true)
    _ = try await ExportDirectories.shared.roots(current: output, library: directory, remember: true)
    let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let locale = settings.language.flatMap { $0.isEmpty ? nil : $0 } ?? Locale.preferredLanguages.first ?? "en"
    return try await run { store, request in
      if let pages = pdfPages {
        guard (0...5000).contains(pages) else { throw SiteReadError.malformed }
        try store.savePreference(name: "pdfPagesPerFile", json: String(pages))
      }
      return try store.exportComic(source: work.source, workId: work.workId, format: pdfPages == nil ? .cbz : .pdf,
        maxPages: pdfPages ?? 0, directory: output.path, cacheDirectory: cache.path, locale: locale,
        request: request).map { output.appendingPathComponent($0) }
    }
  }

  public func exportedComics() async throws -> [URL] {
    let settings = try await preferences(DownloadPreferences.self)
    let output = try downloadDirectory(configured: settings.downloadDirectory).appendingPathComponent("exports", isDirectory: true)
    let files = FileManager.default
    let roots = try await ExportDirectories.shared.roots(current: output, library: directory, remember: false)
    let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
    var entries: [URL] = []
    for root in roots where files.fileExists(atPath: root.path) {
      guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { continue }
      entries += try files.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
    }
    return try entries.compactMap { url -> (URL, Date)? in
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])
      guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
      return (url, values.contentModificationDate ?? .distantPast)
    }.sorted { $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1 }.map(\.0)
  }

  public func removeExportedComic(_ selected: URL, modified: Date, size: Int) async throws {
    guard ["pdf", "cbz"].contains(selected.pathExtension.lowercased()),
          try await exportedComics().contains(selected) else { throw SiteReadError.malformed }
    let current = URL(fileURLWithPath: selected.path)
    let values = try current.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isSymbolicLinkKey])
    guard values.isSymbolicLink != true, values.contentModificationDate == modified, values.fileSize == size else {
      throw SiteReadError.malformed
    }
    try FileManager.default.removeItem(at: current)
  }

  func downloadDirectory(configured: String?) throws -> URL {
    let owned = directory.appendingPathComponent("downloads", isDirectory: true)
    #if os(iOS)
      var root = owned
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try root.setResourceValues(values)
      return root
    #else
      guard let configured, !configured.isEmpty else { return owned }
      guard configured.hasPrefix("/") else { throw SiteReadError.malformed }
      return URL(fileURLWithPath: configured, isDirectory: true)
    #endif
  }

  /// Checks the local destination only; unknown remote size is not a capacity guarantee.
  static func checkDownloadDestination(_ root: URL) throws {
    let fm = FileManager.default
    var directory = root
    // A configured destination may not exist yet; inspect its nearest existing parent.
    while !fm.fileExists(atPath: directory.path) {
      let parent = directory.deletingLastPathComponent()
      guard parent.path != directory.path else { throw SourceFailure.Storage }
      directory = parent
    }
    let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .volumeAvailableCapacityKey])
    guard values.isDirectory == true, fm.isWritableFile(atPath: directory.path) else {
      throw SourceFailure.Storage
    }
    try checkDownloadCapacity(values.volumeAvailableCapacity)
  }

  static func checkDownloadCapacity(_ available: Int?) throws {
    if let available, available <= 0 {
      throw SourceFailure.Storage
    }
  }

  public func preflightDownloadDestination() async throws {
    let settings = try await preferences(DownloadPreferences.self)
    guard settings.adultConfirmed == true else { throw SiteReadError.malformed }
    do {
      let root = try downloadDirectory(configured: settings.downloadDirectory)
      try Self.checkDownloadDestination(root)
    } catch {
      throw SourceFailure.Storage
    }
  }

  public func enqueueDownload(
    work: LibraryWork, detail: SiteWork, chapters: [OfflineChapter],
    lines: VideoLines? = nil, index: UInt32? = nil
  ) async throws {
    guard work.workId == detail.id, !chapters.isEmpty,
      chapters.allSatisfy({ work.chapters.contains($0) }) else { throw SiteReadError.malformed }
    let settings = try await preferences(DownloadPreferences.self)
    guard settings.adultConfirmed == true else { throw SiteReadError.malformed }
    let root = try downloadDirectory(configured: settings.downloadDirectory)
    do { try Self.checkDownloadDestination(root) }
    catch { throw SourceFailure.Storage }
    let book = DownloadBook(
      source: work.source, work: work.workId, title: work.title, media: work.media,
      domain: work.contentDomain ?? "", cover: detail.cover,
      singleChapterId: detail.chapters?.isEmpty != false ? work.chapters.first?.id : nil)
    try await run { store, _ in
      try store.enqueueDownload(book: book, chapters: chapters, directory: root.path, lines: lines, index: index)
    }
  }

  public func enqueueGame(_ links: GameLinks, title: String) async throws {
    let settings = try await preferences(DownloadPreferences.self)
    guard settings.adultConfirmed == true else { throw SiteReadError.malformed }
    let root = try downloadDirectory(configured: settings.downloadDirectory)
    try await run { store, _ in
      _ = try links.enqueueDownload(store: store, directory: root.path, title: title)
    }
  }

  public func runningTransferIDs() -> Set<LibraryWorkID> {
    Set(downloadRequests.keys.filter { currentTransfer($0) != nil })
  }

  public func currentTransfer(_ id: LibraryWorkID) -> TransferSnapshot? {
    guard let requests = downloadRequests[id] else { return nil }
    for request in requests.values {
      if let snapshot = request.transferSnapshot() { return snapshot }
    }
    return nil
  }

  public func downloadInfo(_ work: LibraryWork) async throws -> DownloadRowInfo {
    guard work.downloaded && !work.invalidDownload else { throw SiteReadError.malformed }
    return try await run { store, _ in try store.downloadRowInfo(source: work.source, work: work.workId) }
  }

  #if os(iOS)
  public func downloadFolderBytes() async throws -> Int64 {
    let root = directory.appendingPathComponent("downloads", isDirectory: true)
    return try await run { _, request in
      let files = FileManager.default
      guard files.fileExists(atPath: root.path) else { return 0 }
      let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileAllocatedSizeKey]
      var failed = false
      guard let entries = files.enumerator(at: root, includingPropertiesForKeys: Array(keys),
          errorHandler: { _, _ in failed = true; return false }) else { throw SiteReadError.malformed }
      var size: Int64 = 0
      for case let url as URL in entries {
        try Task.checkCancellation()
        let values = try url.resourceValues(forKeys: keys)
        if values.isSymbolicLink != true && values.isRegularFile == true {
          size += Int64(values.fileAllocatedSize ?? 0)
        }
      }
      guard !failed else { throw SiteReadError.malformed }
      return size
    }
  }
  #endif

  public func videoDownloadInfo(_ work: LibraryWork) async throws -> DownloadRowInfo {
    guard work.media == "video", work.downloaded else { throw SiteReadError.malformed }
    return try await run { store, _ in try store.downloadRowInfo(source: work.source, work: work.workId) }
  }

  public func downloadRowInfo(_ work: LibraryWork) async throws -> DownloadRowInfo {
    guard work.downloaded, !work.invalidDownload else { throw SiteReadError.malformed }
    return try await run { store, _ in try store.downloadRowInfo(source: work.source, work: work.workId) }
  }

  public func offlineCoverAsset(_ work: LibraryWork) async throws -> PageImage? {
    guard work.downloaded, !work.invalidDownload, work.media == "comic", let first = work.chapters.first else {
      return nil
    }
    let key = ChapterKey(source: work.source, workId: work.workId, chapterId: first.id)
    let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return try await run { store, request in
      let images = try store.chapterImages(key: key, cacheDirectory: cache.path)
      guard images.count() > 0 else { return nil }
      return try images.image(index: 0, crop: false, preload: false, request: request)
    }
  }

  public func chooseVideoDownloadLine(key: ChapterKey, lines: VideoLines, index: UInt32) async throws {
    try await run { store, _ in try store.chooseVideoDownloadLine(key: key, lines: lines, index: index) }
  }

  public func exportedVideoEpisode(_ key: ChapterKey) async throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
      let file = try await run { store, request in
        try store.exportVideoEpisode(key: key, destination: folder.path, request: request)
      }
      try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file)
      return URL(fileURLWithPath: file)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }

  public func retryFailedDownloads(_ works: [LibraryWork]) async throws -> [LibraryWorkID] {
    let targets = works.map { DownloadTarget(source: $0.source, work: $0.workId) }
    let changed = try await run { store, _ in try store.retryFailedDownloads(targets: targets) }
    return changed.map { LibraryWorkID(source: $0.source, work: $0.work) }
  }

  public func changeQueue(_ works: [LibraryWork], resume: Bool) async throws {
    let targets = works.map { DownloadTarget(source: $0.source, work: $0.workId) }
    let changed = try await run { store, _ in try store.changeDownloadQueue(targets: targets, resume: resume) }
    if !resume {
      for target in changed {
        downloadRequests[LibraryWorkID(source: target.source, work: target.work)]?.values.forEach { $0.cancel() }
      }
    }
  }

  public func queueRepairs(_ work: LibraryWork, ids: Set<String>) async throws {
    let settings = try await preferences(DownloadPreferences.self)
    guard settings.adultConfirmed == true, !ids.isEmpty, work.downloaded, !work.invalidDownload,
          work.pendingDeletion == nil else { throw SiteReadError.malformed }
    try await run { store, _ in
      try store.queueRepairs(source: work.source, work: work.workId, ids: Array(ids))
    }
  }

  public func setDownloadQueued(_ work: LibraryWork, resume: Bool) async throws {
    try await run { store, _ in
      try store.setDownloadQueued(source: work.source, work: work.workId, resume: resume)
    }
    if !resume {
      let id = work.libraryID
      downloadRequests[id]?.values.forEach { $0.cancel() }
    }
  }

  public func removeDownload(_ work: LibraryWork) async throws {
    downloadRequests[work.libraryID]?.values.forEach { $0.cancel() }
    try await run { store, _ in
      _ = try store.deleteDownload(source: work.source, workId: work.workId, chapters: [])
    }
  }

  public func removeDownloadedChapters(_ ids: Set<String>, from work: LibraryWork) async throws {
    guard !ids.isEmpty, work.downloaded, !work.invalidDownload,
          ids.isSubset(of: Set(work.chapters.map(\.id)).union(work.pendingDeletion ?? [])) else {
      throw CocoaError(.coderInvalidValue)
    }
    let ordered = ids.sorted()
    try await run { store, _ in
      _ = try store.deleteDownload(source: work.source, workId: work.workId, chapters: ordered)
    }
  }

  public func retryDownloadRecord(_ work: LibraryWork) async throws {
    try await run { store, _ in
      _ = try store.downloadChapters(source: work.source, work: work.workId)
    }
  }

  public func removeInvalidDownloadRecord(_ work: LibraryWork) async throws {
    try await run { store, _ in
      try store.removeInvalidDownload(source: work.source, work: work.workId)
    }
  }

  private func download(
    _ library: SourceLibrary, id: LibraryWorkID, sites: UInt32, works: UInt32, pages: UInt32
  ) async throws -> Bool {
    let token = UUID(), request = Request(), root = directory
    downloadRequests[id, default: [:]][token] = request
    defer {
      downloadRequests[id]?.removeValue(forKey: token)
      if downloadRequests[id]?.isEmpty == true { downloadRequests.removeValue(forKey: id) }
    }
    return try await run(request: request) { store, request in
      try library.service(directory: root, request: request).runDownload(
        store: store, source: id.source, work: id.work, sites: sites, works: works, pages: pages,
        request: request)
    }
  }

  /// 一次唤醒持续到队列清空。下载文件、断点及跨窗口并发额度均由核心管理。
  public func processDownloads(
    _ library: SourceLibrary, wifi: Bool, gameGrant: @escaping @Sendable ([String]) async -> GameLinks? = { _ in nil },
    scheduling: @escaping @Sendable () async -> (LibraryWorkID?,Bool) = { (nil,false) },
    observeQueue: (@Sendable () async -> AsyncStream<Void>)? = nil,
    beginAttempt: @escaping @Sendable (LibraryWorkID, UUID) async -> Void = { _,_ in },
    currentAttempt: @escaping @Sendable (LibraryWorkID, UUID) async -> Bool = { _,_ in true },
    reportFailure: @escaping @Sendable (LibraryWorkID, UUID, SourceFailure?) async -> Void = { _,_,_ in },
    changed: @escaping @Sendable () async -> Void
  ) async throws {
    typealias Limits = (sites: UInt32, works: UInt32, pages: UInt32)
    func readLimits() async throws -> Limits? {
      let settings = try await preferences(DownloadPreferences.self)
      guard settings.adultConfirmed == true, wifi || settings.downloadWifiOnly != true else { return nil }
      if await scheduling().1 { return (1,1,1) }
      return (settings.limit(settings.downloadSiteConcurrency, default: 3),
              settings.limit(settings.downloadTaskConcurrency, default: 1),
              settings.limit(settings.downloadConcurrency, default: 3))
    }
    var failed = Set<LibraryWorkID>()
    var failedGames = Set<[String]>()
    func pendingWorks() async throws -> [LibraryWorkID] {
      let items = try await libraryWorks().compactMap { work -> LibraryWorkID? in
        guard !work.invalidDownload, work.pendingDeletion == nil,
          work.downloadStatus == 0 || work.downloadStatus == 1 else { return nil }
        return work.libraryID
      }
      let policy = await scheduling()
      guard let first=policy.0, items.contains(first) else { return items }
      return [first]+items.filter { $0 != first }
    }
    while true {
      try Task.checkCancellation()
      let changes = await observeQueue?()
      guard var limits = try await readLimits() else { return }
      let pending = try await pendingWorks()
      let ready = pending.filter { !failed.contains($0) }
      let games: [GameDownloadRecord]
      do { games = try await gameDownloads().filter { $0.status == "queued" && !failedGames.contains($0.key) } }
      catch {
        try Task.checkCancellation()
        if ready.isEmpty { throw error }
        games = []
      }
      if let game = games.first {
        do { try await transferGame(library, key: game.key, grant: await gameGrant(game.key)) }
        catch where Task.isCancelled { throw CancellationError() }
        catch { failedGames.insert(game.key) }
        await changed()
        if ready.isEmpty { continue }
        guard let latest = try await readLimits() else { return }
        limits = latest
      }
      guard !ready.isEmpty else {
        // Tasks deferred or failed in this pass are reconsidered on a later refresh.
        return
      }
      // 先轮询一次所有作品，让另一站点可以利用空闲的站点额度。
      var ran = false
      try await withThrowingTaskGroup(of: DownloadEvent.self) { group in
        var remaining = ready[...]
        var scheduled = Set(ready)
        var running = 0
        var admission: Limits? = limits
        func submit(_ id: LibraryWorkID, limits: Limits) {
          running += 1
          group.addTask {
            let attempt = UUID()
            do {
              await beginAttempt(id,attempt)
              try Task.checkCancellation()
              let ticket = await PersonalSites.shared.ticket()
              let done = try await self.download(library, id: id, sites: limits.sites, works: limits.works, pages: limits.pages)
              // runDownload returns true only after finish_chapter completes the selection.
              if done, let ticket, await currentAttempt(id,attempt) {
                try? await PersonalSites.shared.record(id.source,work:id.work,download:true,ticket:ticket)
              }
              return .finished(id, done)
            } catch where Task.isCancelled { throw CancellationError() }
            catch {
              // A cancelled transfer must not spin indefinitely in this scheduling pass.
              // A subsequent queue refresh may admit it again if still queued.
              if error is CancellationError { return .finished(id, nil) }
              if case .Cancelled? = error as? SourceFailure { return .finished(id, nil) }
              await reportFailure(id, attempt, error as? SourceFailure)
              return .finished(id, nil)
            }
          }
        }
        func listen() {
          guard let changes else { return }
          group.addTask {
            for await _ in changes { return .queueChanged }
            return .closed
          }
        }
        listen()
        while true {
          if let limits = admission {
            while running < Int(limits.sites * limits.works), let id = remaining.popFirst() {
              submit(id, limits: limits)
            }
          }
          guard running > 0, let event = try await group.next() else { break }
          try Task.checkCancellation()
          switch event {
          case .finished(let id, let result):
            running -= 1
            if result == nil { failed.insert(id) }
            if result != false { ran = true; await changed() }
          case .queueChanged:
            // 只限制下一次派发；已经运行的任务保留启动时的额度。
            admission = try await readLimits()
            let latestPending = try await pendingWorks()
            let pendingIDs = Set(latestPending)
            // Drop paused or deleted tasks that have not been dispatched yet.
            for id in remaining where !pendingIDs.contains(id) { scheduled.remove(id) }
            remaining = remaining.filter { pendingIDs.contains($0) }[...]
            for id in latestPending where !failed.contains(id) && scheduled.insert(id).inserted {
              remaining.append(id)
            }
            if let first=await scheduling().0, let index=remaining.firstIndex(of:first) {
              remaining.remove(at:index)
              remaining.insert(first,at:remaining.startIndex)
            }
            listen()
          case .closed: break
          }
        }
        group.cancelAll()
      }
      if !ran { try await Task.sleep(nanoseconds: 700_000_000) }
    }
  }
}

private enum DownloadEvent: Sendable {
  case queueChanged, closed
  case finished(LibraryWorkID, Bool?)
}

public struct TransferAttempts {
  private var tokens: [LibraryWorkID:UUID] = [:]
  public init() {}
  public subscript(_ id:LibraryWorkID) -> UUID? {
    get { tokens[id] }
    set { tokens[id] = newValue }
  }
  public func accepts(_ id:LibraryWorkID,_ token:UUID) -> Bool { tokens[id] == token }
  public mutating func removeAll() { tokens.removeAll() }
}
