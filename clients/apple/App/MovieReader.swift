import AVKit
import ParkCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

@MainActor
private final class MoviePlayback: ObservableObject, PlaybackOwner {
  struct Line {
    let index: Int
    let label: String
  }
  @Published private(set) var player: AVPlayer?
  @Published private(set) var web: WebPlayback?
  @Published private(set) var webPaused = true
  @Published private(set) var failed = false
  private(set) var routeFailure = false
  @Published private(set) var saveFailed = false
  @Published private(set) var options: [VideoLine] = []
  @Published private(set) var selectedLine: Int?
  private(set) var session: ProgressSession?
  private var route: PlaybackSession?
  private var preparingAsset: AVURLAsset?
  private var preparingPlayer: AVPlayer?
  private var statusObservation: NSKeyValueObservation?
  private var identity = UUID()
  private var bundleKey: ChapterKey?
  private var key: ChapterKey?
  private var title = ""
  private var incognito = false
  @Published private(set) var temporarySpeed = false
  private var priorRate: Float = 1
  private var stamp: Int64 = 0
  private var lastPosition: Int64?
  private var duration: Int64?
  private var savedDuration: Int64?
  private var pending: Task<Bool, Never>?
  private var draining: Task<Void, Never>?

  func load(key: ChapterKey, title: String, incognito: Bool, library: SourceLibrary?, bundle: ChapterKey?,
            recording: RecordingVolume?, line: Line?)
    async
  {
    let closed = close()
    let generation = identity
    self.incognito = incognito
    failed = false
    routeFailure = false
    saveFailed = false
    var opened: ProgressSession?
    var acquired: PlaybackSession?
    do {
      await closed?.value
      try Task.checkCancellation()
      guard generation == identity else { throw CancellationError() }
      let session = try await ProgressSession.openApplicationLibrary()
      opened = session
      let previous = recording == nil ? try await session.read(key) : nil
      let route: PlaybackSession
      if let recording {
        route = try await session.recordingMedia(recording)
      } else if let bundle {
        route = try await session.bundleMedia(bundle, node: key.chapterId)
      } else if let library {
        let choices = try await session.videoChoices(library, key: key)
        if let web = choices.webPlayback() {
          try Task.checkCancellation()
          guard identity == generation else { throw CancellationError() }
          self.session = session
          self.web = web
          return
        }
        let lines = choices.options()
        guard !lines.isEmpty else { throw SourceFailure.Unsupported }
        let index =
          line.flatMap { saved in
            if lines.indices.contains(saved.index), lines[saved.index].label == saved.label {
              return saved.index
            }
            return lines.firstIndex { $0.label == saved.label }
          } ?? lines.firstIndex(where: { $0.preferred }) ?? 0
        try Task.checkCancellation()
        guard generation == identity else { throw CancellationError() }
        options = lines
        selectedLine = index
        route = try await session.stream(choices, index: Int32(index))
        acquired = route
        try Task.checkCancellation()
        guard identity == generation else { throw CancellationError() }
      } else {
        route = try await session.offlineVideo(key)
      }
      acquired = route
      try Task.checkCancellation()
      guard identity == generation else { throw CancellationError() }
      guard let url = URL(string: route.localUrl()), url.host == "127.0.0.1" else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let policy: AVAssetReferenceRestrictions =
        url.pathExtension == "m3u8"
        ? [.forbidCrossSiteReference, .forbidRemoteReferenceToLocal, .forbidLocalReferenceToRemote]
        : .forbidAll
      let asset = AVURLAsset(
        url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: policy.rawValue)])
      preparingAsset = asset
      let time = try await asset.load(.duration)
      try Task.checkCancellation()
      guard identity == generation else { throw CancellationError() }
      let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
      preparingPlayer = player
      let end = playbackSeconds(time.seconds).flatMap { $0 > 0 ? $0 : nil }
      let start = min(end ?? Int64.max, max(0, previous?.positionSeconds ?? 0))
      if start > 0 {
        let reached: Bool = await withCheckedContinuation { done in
          player.seek(
            to: CMTime(value: start, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero
          ) {
            done.resume(returning: $0)
          }
        }
        guard reached else { throw CancellationError() }
      }
      try Task.checkCancellation()
      guard identity == generation else { throw CancellationError() }
      self.session = session
      self.route = route
      self.key = recording == nil ? key : nil
      self.bundleKey = bundle
      self.title = title
      self.duration = end
      self.savedDuration = previous.flatMap { $0.durationSeconds > 0 ? $0.durationSeconds : nil }
      self.stamp = previous?.positionUpdatedMs ?? 0
      self.lastPosition = start
      self.player = player
      statusObservation = player.observe(\.timeControlStatus, options: [.new]) {
        [weak self] player, _ in
        Task { @MainActor [weak self, weak player] in
          guard let self, let player, self.player === player else { return }
          if player.timeControlStatus == .paused {
            PlaybackFocus.shared.release(self)
          } else {
            do { try PlaybackFocus.shared.claim(self, spoken: false) } catch {
              self.interrupt()
              self.failed = true
            }
          }
        }
      }
      preparingAsset = nil
      preparingPlayer = nil
    } catch {
      if identity == generation { cancelPreparation() }
      acquired?.revoke()
      await opened?.close()
      if identity == generation && !Task.isCancelled {
        switch error {
        case SourceFailure.Network, SourceFailure.Timeout: routeFailure = true
        default:
          let ns = error as NSError
          routeFailure = ns.domain == NSURLErrorDomain &&
            [NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
             NSURLErrorCannotFindHost].contains(ns.code)
        }
        failed = true
      }
    }
  }

  @discardableResult
  func checkpoint() -> Task<Bool, Never>? {
    guard let player, let session, let key, !incognito else { return nil }
    if let current = player.currentItem, let measured = playbackSeconds(current.duration.seconds), measured > 0 {
      duration = measured
    }
    guard let seconds = playbackSeconds(player.currentTime().seconds, duration: duration) else { return pending }
    if seconds == lastPosition && (duration == nil || duration == savedDuration) { return pending }
    stamp = max(stamp + 1, Int64(Date().timeIntervalSince1970 * 1000))
    let value = MediaPosition(
      key: key, chapterTitle: title, seconds: seconds, durationSeconds: duration, updatedMs: stamp)
    let earlier = pending
    let bundle = bundleKey
    let generation = identity
    lastPosition = seconds
    savedDuration = duration ?? savedDuration
    let save = Task { [weak self] in
      _ = await earlier?.value
      do {
        _ = try await session.savePosition(value, bundle: bundle)
        if self?.identity == generation { self?.saveFailed = false }
        return true
      } catch {
        if self?.identity == generation && self?.stamp == value.updatedMs {
          self?.lastPosition = nil
          self?.savedDuration = nil
          self?.saveFailed = true
        }
        return false
      }
    }
    pending = save
    return save
  }

  func holdSpeed(_ pressed: Bool) {
    if pressed {
      guard !temporarySpeed, let player, player.timeControlStatus == .playing, player.rate > 0 else { return }
      priorRate = player.rate
      player.rate = 2
      temporarySpeed = true
    } else if temporarySpeed {
      temporarySpeed = false
      if let player, player.rate == 2 { player.rate = priorRate }
    }
  }

  func interrupt() {
    holdSpeed(false)
    webPaused = true
    player?.pause()
    PlaybackFocus.shared.release(self)
    checkpoint()
  }

  func startWeb() {
    guard web != nil else { return }
    do {
      try PlaybackFocus.shared.claim(self, spoken: false)
      webPaused = false
    } catch { failed = true }
  }

  func setIncognito(_ enabled: Bool) {
    incognito = enabled
    if let time = player?.currentTime().seconds {
      lastPosition = playbackSeconds(time, duration: duration)
      savedDuration = duration
    }
  }

  func tick() {
    if player?.currentItem?.status == .failed {
      routeFailure = true
      interrupt()
      failed = true
    } else {
      checkpoint()
    }
  }

  @discardableResult func close() -> Task<Void, Never>? {
    interrupt()
    let saved = pending
    let opened = session
    identity = UUID()
    statusObservation?.invalidate()
    statusObservation = nil
    cancelPreparation()
    player?.replaceCurrentItem(with: nil)
    player = nil
    web = nil
    route?.revoke()
    route = nil
    session = nil
    pending = nil
    lastPosition = nil
    options = []
    selectedLine = nil
    if saved != nil || opened != nil {
      let earlier = draining
      draining = Task {
        await earlier?.value
        _ = await saved?.value
        await opened?.close()
      }
    }
    return draining
  }

  private func cancelPreparation() {
    preparingPlayer?.currentItem?.cancelPendingSeeks()
    preparingPlayer?.replaceCurrentItem(with: nil)
    preparingAsset?.cancelLoading()
    preparingPlayer = nil
    preparingAsset = nil
  }
}

@MainActor
struct MovieReader: View {
  let key: ChapterKey
  let title: String
  let incognito: Bool
  let showBack: Bool
  let tr: (String) -> String
  let back: () -> Void
  var library: SourceLibrary? = nil
  var bundle: ChapterKey? = nil
  var recording: RecordingVolume? = nil
  var captions: [VoiceNode] = []
  var tracks: [VoiceNode] = []
  var playOnOpen = true
  var selectTrack: ((VoiceNode, Bool) -> Void)? = nil
  var immersive = false
  var episodes: [OfflineChapter] = []
  var selectEpisode: ((ChapterKey) -> Void)? = nil
  var queueEnd:(()->Void)? = nil
  #if os(iOS)
  @StateObject private var picture = CinemaPicture()
  #endif
  @State private var transitioned = false
  @State private var caption: VoiceNode?
  @StateObject private var playback = MoviePlayback()
  @State private var retry = 0
  @State private var line: MoviePlayback.Line?
  @AppStorage("park.movie.advance") private var advance = false
  @AppStorage("park.movie.failover") private var failover = true
  @State private var attempted = Set<Int>()
  @State private var changing = false
  @State private var webReady = false
  @State private var webFailed = false
  @Environment(\.scenePhase) private var phase
  @Environment(\.privacyObscured) private var obscured
  private func leave() {
    guard !changing && !transitioned else { return }
    changing = true
    playback.interrupt()
    Task {
      defer { changing = false }
      if await playback.checkpoint()?.value != false { back() }
    }
  }

  private func switchEpisode(_ id: String) {
    guard let selectEpisode, id != key.chapterId, !changing && !transitioned else { return }
    changing = true
    playback.interrupt()
    Task {
      defer { changing = false }
      if await playback.checkpoint()?.value != false {
        selectEpisode(ChapterKey(source: key.source, workId: key.workId, chapterId: id))
      }
    }
  }

  @ViewBuilder private var lines: some View {
    if playback.options.count > 1, let selected = playback.selectedLine {
      Menu(playback.options[selected].label) {
        Toggle(tr("自动切换播放线路"), isOn: $failover)
        ForEach(playback.options.indices, id: \.self) { index in
          Button(playback.options[index].label) {
            guard selected != index, !changing else { return }
            let choice = MoviePlayback.Line(index: index, label: playback.options[index].label)
            changing = true
            playback.interrupt()
            Task {
              defer { changing = false }
              if await playback.checkpoint()?.value != false {
                attempted.removeAll()
                line = choice
                retry += 1
              }
            }
          }
        }
      }.disabled(changing)
    }
  }

  @ViewBuilder private var episodeMenu: some View {
    if selectEpisode != nil, episodes.count > 1 {
      if let index = episodes.firstIndex(where: { $0.id == key.chapterId }) {
        if index > 0 { Button(tr("上一集")) { switchEpisode(episodes[index - 1].id) } }
        if index + 1 < episodes.count { Button(tr("下一集")) { switchEpisode(episodes[index + 1].id) } }
      }
      Menu(tr("播放列表")) {
        Toggle(tr("自动连播"),isOn:$advance)
        ForEach(episodes, id: \.id) { item in
          Button { switchEpisode(item.id) } label: {
            if item.id == key.chapterId { Label(item.title, systemImage: "checkmark") }
            else { Text(item.title) }
          }
        }
      }
    }
  }

  @State private var sleepDeadline: Date?
  private var timerMenu: some View {
    Menu {
      if let sleepDeadline {
        Text(sleepDeadline, style: .time)
        Button(tr("取消")) { self.sleepDeadline = nil }
      }
      ForEach([15,30,60], id: \.self) { minutes in
        Button(DateComponentsFormatter.localizedString(from:DateComponents(minute:minutes),unitsStyle:.full) ?? String(minutes)) {
          sleepDeadline = Date().addingTimeInterval(Double(minutes * 60))
        }
      }
    } label: { Label(tr("定时暂停"), systemImage: sleepDeadline == nil ? "moon" : "moon.fill") }
  }

  private var standard: some View {
    VStack {
      HStack {
        if showBack {
          ParkBack(title: tr("返回"), action: leave)
        }
        Text(title).font(.headline).lineLimit(2)
        Spacer()
        timerMenu.labelStyle(.iconOnly)
        lines
        if playback.web != nil && episodes.count > 1 {
          Menu(tr("播放列表")) { episodeMenu }
        }
      }.parkToolbar()
      if playback.failed {
        Spacer()
        Image(systemName: "play.slash").font(.largeTitle).foregroundColor(.secondary)
        Text(tr("媒体播放失败")).font(.headline)
        if let selected = playback.selectedLine, playback.options.indices.contains(selected) {
          Text(playback.options[selected].label).font(.subheadline).foregroundColor(.secondary)
        }
        Button(tr("重试")) { attempted.removeAll(); retry += 1 }.buttonStyle(.borderedProminent)
        #if os(iOS)
        if library != nil { ResourceWebSearch(keyword:title,incognito:incognito,tr:tr) }
        #endif
        Spacer()
      } else if let web = playback.web {
        IsolatedSitePage(
          policy: .video(web), suspended: playback.webPaused || obscured || phase != .active,
          ready: $webReady, failed: $webFailed
        )
        .allowsHitTesting(
          webReady && !webFailed && !playback.webPaused && !obscured && phase == .active)
        if webFailed {
          Button(tr("媒体播放失败") + " · " + tr("重试")) { retry += 1 }
        } else if !webReady {
          ProgressView()
        } else if playback.webPaused {
          Button(tr("播放")) { playback.startWeb() }.disabled(obscured || phase != .active)
        }
      } else if let player = playback.player {
        movieSurface(player)
          .overlay(alignment: .topTrailing) {
            if playback.temporarySpeed {
              Text("2×").monospacedDigit().padding(6).background(.regularMaterial, in: Capsule())
                .padding().allowsHitTesting(false)
            }
          }
          .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard !obscured, phase == .active, let item = event.object as? AVPlayerItem,
              item === player.currentItem, let index = tracks.firstIndex(where: { $0.id == key.chapterId }),
              index + 1 < tracks.count else { return }
            changeTrack(tracks[index + 1], play: true)
          }
        if tracks.count > 1 {
          Menu(tr("当前曲目")) {
            ForEach(tracks) { track in
              Button { changeTrack(track) } label: {
                if track.id == key.chapterId { Label(track.name, systemImage: "checkmark") }
                else { Text(track.name) }
              }.disabled(track.id == key.chapterId || transitioned)
            }
          }
        }
        if let session = playback.session, !captions.isEmpty {
          Menu(tr("字幕")) {
            ForEach(captions) { node in Button(node.name) { caption = node } }
          }.parkPanel(item: $caption) { node in
            VoiceCaptionPage(session: session, library: library, key: bundle ?? key, node: node, tr: tr,
              dismiss: { caption = nil }, seek: { milliseconds in
                player.seek(to: CMTime(value: milliseconds, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
              })
          }
        }
        if playback.saveFailed { Button(tr("保存失败，请重试")) { playback.checkpoint() } }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  var body: some View {
    ZStack {
      #if os(iOS)
      if immersive, !playback.failed, let player = playback.player {
        CinemaStage(player: player, picture: picture, title: title, source:incognito ? nil : key.source, tr: tr,
          temporarySpeed: playback.temporarySpeed, hold: playback.holdSpeed,
          exit: leave, canExit: showBack, saveFailed: playback.saveFailed,
          retrySave: { playback.checkpoint() }) {
            episodeMenu
            timerMenu
            lines
        }.id(ObjectIdentifier(player))
      } else { standard }
      #else
      standard
      #endif
    }
    .task(id: retry) {
      webReady = false
      webFailed = false
      await playback.load(
        key: key, title: title, incognito: incognito, library: library, bundle: bundle, recording: recording, line: line)
      while !Task.isCancelled && playback.player != nil && !playback.failed {
        do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        playback.tick()
      }
      guard !Task.isCancelled, playback.failed, playback.routeFailure, failover, !changing,
            phase == .active, !obscured, !transitioned, let selected = playback.selectedLine else { return }
      attempted.insert(selected)
      guard attempted.count < 3, let next = playback.options.indices.first(where: { !attempted.contains($0) }) else { return }
      let choice = MoviePlayback.Line(index: next, label: playback.options[next].label)
      guard await playback.checkpoint()?.value != false, !Task.isCancelled, !changing,
            phase == .active, !obscured, failover else { return }
      line = choice
      retry += 1
    }
    .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)) { event in
      guard phase == .active, !obscured, tracks.isEmpty, bundle == nil, recording == nil,
            let item = event.object as? AVPlayerItem, item === playback.player?.currentItem,
            let i = episodes.firstIndex(where:{$0.id == key.chapterId}) else { return }
      if i+1 == episodes.count {
        if !incognito { LaterButton.finished(key) }
        if sleepDeadline.map({ $0 > Date() }) ?? true { queueEnd?() }
      } else if (advance || queueEnd != nil) && (sleepDeadline.map({ $0 > Date() }) ?? true) {
        switchEpisode(episodes[i+1].id)
      }
    }
    .task(id: sleepDeadline) {
      guard let deadline = sleepDeadline else { return }
      do { try await Task.sleep(nanoseconds: UInt64(max(0, deadline.timeIntervalSinceNow) * 1_000_000_000)) }
      catch { return }
      guard !Task.isCancelled, sleepDeadline == deadline else { return }
      playback.interrupt()
      sleepDeadline = nil
    }
    .onChange(of: playback.player) { player in
      #if os(iOS)
      let shouldStart = immersive || !tracks.isEmpty
      #else
      let shouldStart = !tracks.isEmpty
      #endif
      if shouldStart && playOnOpen && !obscured && phase == .active { player?.play() }
    }
    .onChange(of: phase) { phase in
      #if os(iOS)
      if immersive && picture.active && !obscured { return }
      #endif
      if phase != .active { playback.interrupt() }
    }
    #if os(macOS)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in playback.interrupt() }
    #endif
    .onChange(of: obscured) { if $0 { playback.interrupt() } }
    .onChange(of: incognito) { playback.setIncognito($0) }
    #if os(iOS)
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
      { event in
        if (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
          == AVAudioSession.InterruptionType.began.rawValue
        {
          playback.interrupt()
        }
      }
    #endif
    .parkEdgeBack(enabled:showBack && !immersive && !changing && playback.web == nil,leave)
    .onDisappear { playback.close() }
  }
  @ViewBuilder private func movieSurface(_ player: AVPlayer) -> some View {
    #if os(iOS)
      MovieTouchPlayer(player: player, holdEnabled: phase == .active && !obscured, change: playback.holdSpeed)
        .accessibilityIdentifier("movie-player")
    #else
      VideoPlayer(player: player)
        .accessibilityIdentifier("movie-player")
        .background(MovieMouseHold(enabled: phase == .active && !obscured, change: playback.holdSpeed))
    #endif
  }

  private func changeTrack(_ track: VoiceNode, play: Bool? = nil) {
    guard !transitioned, let selectTrack else { return }
    let resume = play ?? (playback.player?.timeControlStatus != .paused && playback.player != nil)
    transitioned = true
    playback.interrupt()
    Task {
      defer { transitioned = false }
      if await playback.checkpoint()?.value != false { selectTrack(track, resume) }
    }
  }

}

#if os(iOS)
@MainActor private struct MovieTouchPlayer: UIViewControllerRepresentable {
  let player: AVPlayer
  let holdEnabled: Bool
  let change: (Bool) -> Void

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var change: ((Bool) -> Void)?
    lazy var hold: UILongPressGestureRecognizer = {
      let press = UILongPressGestureRecognizer(target: self, action: #selector(track(_:)))
      press.minimumPressDuration = 0.45
      press.cancelsTouchesInView = false
      press.delaysTouchesBegan = false
      press.delaysTouchesEnded = false
      press.delegate = self
      return press
    }()

    @objc private func track(_ gesture: UILongPressGestureRecognizer) {
      switch gesture.state {
      case .began: change?(true)
      case .cancelled, .ended, .failed: change?(false)
      default: break
      }
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      var view = touch.view
      while let current = view {
        if current is UIControl { return false }
        view = current.superview
      }
      return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let controller = AVPlayerViewController()
    controller.player = player
    controller.view.addGestureRecognizer(context.coordinator.hold)
    return controller
  }

  func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
    if controller.player !== player { controller.player = player }
    context.coordinator.change = change
    context.coordinator.hold.isEnabled = holdEnabled
  }

  static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
    controller.view.removeGestureRecognizer(coordinator.hold)
    coordinator.change?(false)
    coordinator.change = nil
    controller.player = nil
  }
}
#endif

#if os(macOS)
@MainActor private struct MovieMouseHold: NSViewRepresentable {
  let enabled: Bool
  let change: (Bool) -> Void

  func makeNSView(context: Context) -> Monitor { Monitor() }
  func updateNSView(_ view: Monitor, context: Context) {
    view.change = change
    view.enabled = enabled
    if !enabled { view.endHold() }
  }
  static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }

  final class Monitor: NSView {
    var change: ((Bool) -> Void)?
    var enabled = false
    private var events: Any?
    private var timer: Timer?
    private var start: CGPoint?
    private var held = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard let window else { return }
      NotificationCenter.default.addObserver(self, selector: #selector(resigned(_:)), name: NSWindow.didResignKeyNotification, object: window)
      events = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
        self?.handle(event)
        return event
      }
    }

    private func handle(_ event: NSEvent) {
      if event.type == .leftMouseUp { endHold(); return }
      guard enabled, let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil else { endHold(); return }
      let point = convert(event.locationInWindow, from: nil)
      guard visibleRect.contains(point) else { endHold(); return }
      if event.type == .leftMouseDragged {
        if let start, hypot(point.x - start.x, point.y - start.y) > 10 { endHold() }
        return
      }
      endHold()
      guard event.clickCount == 1, let content = window.contentView else { return }
      var hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
      while let view = hit {
        if view is NSControl { return }
        hit = view.superview
      }
      start = point
      let wait = Timer(timeInterval: 0.45, target: self, selector: #selector(beginHold(_:)), userInfo: nil, repeats: false)
      timer = wait
      RunLoop.main.add(wait, forMode: .common)
    }

    @objc private func beginHold(_ sender: Timer) {
      guard sender === timer, start != nil, enabled, window?.isKeyWindow == true, NSEvent.pressedMouseButtons & 1 != 0 else { return }
      held = true
      change?(true)
    }

    @objc private func resigned(_ note: Notification) { endHold() }

    func endHold() {
      timer?.invalidate()
      timer = nil
      start = nil
      if held { held = false; change?(false) }
    }

    func stop() {
      endHold()
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
      if let events { NSEvent.removeMonitor(events); self.events = nil }
    }
  }
}
#endif
