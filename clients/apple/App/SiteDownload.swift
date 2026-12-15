import ParkCore
import SwiftUI

@MainActor struct SiteDownload: View {
  let session: ProgressSession
  let library: SourceLibrary
  let detail: SiteWork
  let work: LibraryWork
  let tr: (String) -> String
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var queue: DownloadQueue
  @State private var selected: Set<String>
  @State private var chapterQuery = ""
  @State private var pickingLine = false
  @State private var preflight:Int?
  @State private var verified=Set<Int>()
  @State private var grant: VideoLines?
  @State private var options: [VideoLine] = []
  @State private var message: String?
  @State private var retry = 0
  @State private var saving = false
  @State private var destinationReady: Bool?
  @State private var destinationRetry = 0

  init(session: ProgressSession, library: SourceLibrary, detail: SiteWork, work: LibraryWork,
       tr: @escaping (String) -> String, initialSelection: Set<String> = []) {
    self.session = session; self.library = library; self.detail = detail; self.work = work; self.tr = tr
    _selected = State(initialValue: initialSelection)
  }

  private var chapters: [OfflineChapter] {
    work.chapters.count == 1 ? work.chapters : work.chapters.filter { selected.contains($0.id) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(pickingLine ? tr("选择下载线路") :
        tr("选择要下载的章节（{count}）").replacingOccurrences(of: "{count}", with: String(chapters.count)))
        .font(.headline)
      if pickingLine {
        if grant == nil && message == nil { ProgressView() }
        List(Array(options.enumerated()), id: \.offset) { index, line in
          VStack(alignment:.leading) {
            let eligible = grant?.downloadEligible(index: Int32(index)) == true
            Button(line.label) { save(index: UInt32(index)) }.buttonStyle(.borderless)
              .disabled(preflight != nil || !eligible || destinationReady != true)
            Text(tr(eligible ? "格式支持离线保存，实际可用性待确认" : "此线路不支持离线保存"))
              .font(.caption).foregroundStyle(.secondary)
            if preflight == index { ProgressView() }
            else {
              Button { preflight=index } label: {
                Label(tr("播放预检"),systemImage:verified.contains(index) ? "checkmark.circle.fill" : "stethoscope")
              }.buttonStyle(.borderless).font(.caption).disabled(preflight != nil)
            }
          }
        }
        Text(tr("播放预检通过不代表支持离线下载")).font(.caption).foregroundStyle(.secondary)
        if options.isEmpty && message != nil {
          Button(tr("重试")) { retry += 1 }
        }
      } else if work.chapters.count == 1 {
        Text(work.chapters[0].title)
      } else {
        Button(tr(selected.count == work.chapters.count ? "取消全选" : "全选")) {
          selected = selected.count == work.chapters.count ? [] : Set(work.chapters.map(\.id))
        }
        ParkLocalSearch(text: $chapterQuery, prompt: tr("搜索章节"), tr: tr)
        List(work.chapters.filter { chapterQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(chapterQuery) }, id: \.id) { row in
          Toggle(row.title, isOn: Binding(get: { selected.contains(row.id) }, set: { checked in
            if checked { selected.insert(row.id) } else { selected.remove(row.id) }
          }))
        }
      }
      HStack {
        if let destinationReady {
          Label(tr(destinationReady ? "本地存储基本检查通过，所需空间待确认" : "本地存储检查未通过"), systemImage: destinationReady ? "checkmark.circle" : "exclamationmark.triangle")
          if !destinationReady {
            Button(tr("重试")) { self.destinationReady = nil; destinationRetry += 1 }
          }
        } else {
          ProgressView()
          Text(tr("正在检查本地存储"))
        }
      }.font(.caption).foregroundStyle(.secondary)
      if let message { Text(tr(message)) }
      HStack {
        Button(tr("取消")) { dismiss() }
        if pickingLine {
          Button(tr("返回")) { grant=nil; options=[]; pickingLine = false; preflight = nil; verified.removeAll(); message = nil }
            .disabled(preflight != nil)
        }
        Spacer()
        if !pickingLine {
          Button(tr(work.media == "video" ? "选择下载线路" : "开始下载")) {
            if work.media == "video" { pickingLine = true } else { save(index: nil) }
          }.buttonStyle(.borderedProminent).disabled(chapters.isEmpty || (work.media != "video" && destinationReady != true))
        }
      }
    }
    .padding().disabled(saving).interactiveDismissDisabled(saving).parkSheet(compact: work.chapters.count == 1)
    .task(id: destinationRetry) {
      do {
        try await session.preflightDownloadDestination()
        try Task.checkCancellation()
        destinationReady = true
      } catch {
        if !Task.isCancelled { destinationReady = false }
      }
    }
    .task(id:preflight) {
      guard let i=preflight, let grant, options.indices.contains(i) else { return }
      message=nil
      defer { preflight=nil }
      do {
        let route=try await session.stream(grant,index:Int32(i))
        try await MediaPreflight.verify(route)
        try Task.checkCancellation()
        verified.insert(i)
      } catch { if !Task.isCancelled { verified.remove(i); message=siteMessage(error) } }
    }
    .task(id: pickingLine ? retry : -1) {
      guard pickingLine, let episode = chapters.first?.id else { return }
      grant = nil
      verified.removeAll()
      options = []
      message = nil
      do {
        let found = try await session.videoChoices(library,
          key: ChapterKey(source: work.source, workId: work.workId, chapterId: episode))
        try Task.checkCancellation()
        grant = found
        options = found.options()
        if options.isEmpty {
          message = found.webPlayback() != nil ? "仅支持网页播放，暂无离线下载线路" : "此影片暂无可用播放地址"
        }
      } catch { if !Task.isCancelled { message = siteMessage(error) } }
    }
  }

  private func save(index: UInt32?) {
    guard !saving, destinationReady == true else { return }
    saving = true
    message = nil
    Task {
      defer { saving = false }
      do {
        try await session.enqueueDownload(work: work, detail: detail, chapters: chapters, lines: grant, index: index)
        queue.didEnqueue()
        dismiss()
      } catch {
        if case .Storage? = error as? SourceFailure { destinationReady=false }
        message = siteMessage(error)
      }
    }
  }
}

@MainActor struct SiteChapterDirectory: View {
  let session: ProgressSession
  let library: SourceLibrary
  let detail: SiteWork
  let work: LibraryWork
  let tr: (String) -> String
  let canDownload: Bool
  let open: (OfflineChapter) -> Void
  @State private var descending = false
  @State private var filter = ""
  @State private var hasReadState = false
  @State private var editing = false
  @State private var selected = Set<String>()
  @State private var readIDs = Set<String>()
  @State private var downloading = false
  @State private var saving = false
  @State private var saveFailed = false
  @State private var loadFailed = false
  @State private var revision = 0

  private var rows: [OfflineChapter] { descending ? Array(work.chapters.reversed()) : work.chapters }


  var body: some View {
    if !work.chapters.isEmpty {
      LazyVStack(alignment: .leading, spacing: 8) {
        HStack {
          Text(tr(work.media == "video" ? "选集" : "章节")).font(.headline)
          Text(String(work.chapters.count)).foregroundColor(.secondary).monospacedDigit()
          Spacer()
          Button(tr(descending ? "倒序" : "正序")) { descending.toggle() }
          Button(tr("管理章节")) { choose([]) }
        }.font(.subheadline).buttonStyle(.bordered).buttonBorderShape(.capsule)
        if loadFailed { Button(tr("重试")) { revision += 1 } }
        if work.chapters.count > 8 {
          ParkLocalSearch(text: $filter, prompt: tr("搜索章节"), tr: tr)
        }
        let shown = rows.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) }
        if shown.isEmpty { ParkEmpty(title:tr("没有结果")) }
        ForEach(shown, id: \.id) { row in
          Button { open(row) } label: {
            HStack {
              Text(row.title).foregroundColor(readIDs.contains(row.id) ? .secondary : .primary)
              Spacer()
              if readIDs.contains(row.id) {
                Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor).accessibilityLabel(tr("已读"))
              } else {
                Image(systemName: work.media == "video" ? "play.circle" : "chevron.forward")
                  .foregroundColor(.secondary).accessibilityHidden(true)
              }
            }.padding(.horizontal, 14).frame(minHeight: 48)
              .background(Color.secondary.opacity(0.075), in: RoundedRectangle(cornerRadius: 12))
              .contentShape(Rectangle())
          }.buttonStyle(.plain).contextMenu {
            Button(tr("管理章节")) { choose([row.id]) }
          }
        }
      }
      .task(id: revision) {
        guard work.media != "video" else { return }
        do {
          let saved = try await session.readChapterIDs(source: work.source, work: work.workId)
          try Task.checkCancellation()
          readIDs = saved; hasReadState = true; loadFailed = false
        } catch { if !Task.isCancelled { loadFailed = true } }
      }
      .parkPanel(isPresented: $editing) {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text(tr("已选 {count}").replacingOccurrences(of: "{count}", with: String(selected.count))).font(.headline)
            Spacer()
            Button(tr("取消")) { editing = false }
          }
          Button(tr(selected.count == rows.count ? "取消全选" : "全选")) {
            selected = selected.count == rows.count ? [] : Set(rows.map(\.id))
          }
          HStack {
            if hasReadState && !loadFailed {
              Button(tr("未读")) { selected = Set(rows.map(\.id)).subtracting(readIDs) }
            }
            if selected.count == 2 {
              Button(tr("范围")) {
                let ends = rows.indices.filter { selected.contains(rows[$0].id) }
                if let first = ends.first, let last = ends.last {
                  selected = Set(rows[first...last].map(\.id))
                }
              }
            }
          }.buttonStyle(.bordered)
          List(rows, id: \.id) { row in
            Toggle(row.title, isOn: Binding(get: { selected.contains(row.id) }, set: { checked in
              if checked { selected.insert(row.id) } else { selected.remove(row.id) }
            }))
          }
          if saveFailed { Text(tr("保存失败，请重试")) }
          HStack {
            if work.media != "video" {
              Menu(tr("管理")) {
                Button(tr("标为已读")) { mark(work.chapters.filter { selected.contains($0.id) }, read: true) }
                Button(tr("标为未读")) { mark(work.chapters.filter { selected.contains($0.id) }, read: false) }
                if selected.count == 1, let id = selected.first {
                  let earlier = Array(work.chapters.prefix { $0.id != id })
                  Button(tr("之前的章节标为已读")) { mark(earlier, read: true) }.disabled(earlier.isEmpty)
                }
              }.disabled(selected.isEmpty)
            }
            if canDownload {
              Button(tr("下载")) { downloading = true }.buttonStyle(.borderedProminent).disabled(selected.isEmpty)
            }
          }
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 320, minHeight: 300)
        #endif
        .disabled(saving).interactiveDismissDisabled(saving).parkSheet()
        .parkPanel(isPresented: $downloading) {
          SiteDownload(session: session, library: library, detail: detail, work: work, tr: tr, initialSelection: selected)
        }
      }
    }
  }

  private func choose(_ ids: Set<String>) {
    selected = ids; saveFailed = false; editing = true
  }

  private func mark(_ chapters: [OfflineChapter], read: Bool) {
    guard !saving, !chapters.isEmpty else { return }
    saving = true; saveFailed = false
    Task {
      defer { saving = false }
      do {
        try await session.markChapters(chapters, source: work.source, work: work.workId, read: read)
        revision += 1; editing = false
      } catch { saveFailed = true }
    }
  }
}
