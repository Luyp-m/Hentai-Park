#if os(iOS)
import AVKit
import ParkCore
import SwiftUI
import UIKit

private struct ParkPictureKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var parkAllowsPicture: Bool {
        get { self[ParkPictureKey.self] }
        set { self[ParkPictureKey.self] = newValue }
    }
}

@MainActor final class CinemaPicture: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?
    @Published private(set) var available = false
    @Published private(set) var active = false

    func attach(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let pip = AVPictureInPictureController(playerLayer: layer) else { return }
        controller = pip
        pip.delegate = self
        observation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] pip, _ in
            Task { @MainActor [weak self, weak pip] in
                guard let self, let pip, self.controller === pip else { return }
                self.available = pip.isPictureInPicturePossible
            }
        }
    }

    func toggle() {
        if active { stop() } else if available { controller?.startPictureInPicture() }
    }
    func stop() { controller?.stopPictureInPicture() }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        let id = ObjectIdentifier(controller)
        Task { @MainActor [weak self] in
            if let self, let current = self.controller, ObjectIdentifier(current) == id { active = true }
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        let id = ObjectIdentifier(controller)
        Task { @MainActor [weak self] in
            if let self, let current = self.controller, ObjectIdentifier(current) == id { active = false }
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        let id = ObjectIdentifier(controller)
        Task { @MainActor [weak self] in
            completionHandler(self?.controller.map { ObjectIdentifier($0) == id } ?? false)
        }
    }
}

private struct CinemaSurface: UIViewRepresentable {
    let player: AVPlayer
    let picture: CinemaPicture
    let fill: Bool
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.player = player
        picture.attach(view.video)
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        view.video.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.video.player = nil }
}

enum CinemaRules {
    static func stamp(_ value: Double) -> String {
        guard value.isFinite else { return "--:--" }
        let s = Int(max(0, min(3599999, value)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s/3600, s/60%60, s%60)
                         : String(format: "%02d:%02d", s/60, s%60)
    }

    static func target(start: Double, fraction: Double, duration: Double) -> Double? {
        guard start.isFinite, duration.isFinite, duration > 0, fraction.isFinite else { return nil }
        return max(0, min(duration, start + fraction * min(duration, 180)))
    }

    static func exitAllowed(dx: CGFloat, dy: CGFloat, height: CGFloat, locked: Bool) -> Bool {
        !locked && dy > max(80, height * 0.2) && dy > abs(dx)
    }
}

@MainActor struct CinemaStage<Options: View>: View {
    let player: AVPlayer
    @ObservedObject var picture: CinemaPicture
    let title: String
    let source:String?
    let tr: (String) -> String
    let temporarySpeed: Bool
    let hold: (Bool) -> Void
    let exit: () -> Void
    let canExit: Bool
    let saveFailed: Bool
    let retrySave: () -> Void
    @ViewBuilder let options: () -> Options

    @Environment(\.parkAllowsPicture) private var allowsPicture
    @Environment(\.scenePhase) private var phase
    @Environment(\.privacyObscured) private var obscure
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var controls = true
    @State private var locked = false
    @State private var fill = false
    @State private var orientation = "auto"
    @State private var oriented = false
    @State private var dim = 0.0
    @AppStorage("park.movie.rate") private var preferredRate: Double = 1
    @AppStorage("park.movie.bySource") private var bySource = false
    @AppStorage("park.movie.bySource.rates") private var speeds = Data()
    private var savedRates:[String:Double] { (try? JSONDecoder().decode([String:Double].self,from:speeds)) ?? [:] }
    private var rate:Float {
        if bySource, let source, let speed=savedRates[source] { return Float(speed) }
        return Float(preferredRate)
    }
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var preview: Double?
    @State private var playing = false
    @State private var waiting = false
    @State private var deadline = Date().addingTimeInterval(3)
    @State private var adjustment: String?
    @State private var drag: Adjustment?
    @GestureState private var pressing = false
    @GestureState private var dragging = false
    private enum Adjustment {
        case seek(Double), brightness(Double), volume(Double), dismiss
    }

    private func reveal() {
        controls = true
        deadline = Date().addingTimeInterval(3.5)
    }
    private func playPause() {
        guard !locked, !obscure, phase == .active else { return }
        if player.timeControlStatus == .paused {
            if duration > 0 && position >= duration - 0.1 { seek(0) }
            player.playImmediately(atRate: rate)
        } else { player.pause() }
        reveal()
    }
    private func seek(_ target: Double) {
        guard duration > 0, target.isFinite else { return }
        position = min(duration, max(0, target))
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        reveal()
    }
    private func update() {
        let time = player.currentTime().seconds
        if time.isFinite { position = max(0, time) }
        let end = player.currentItem?.duration.seconds ?? 0
        duration = end.isFinite && end > 0 ? end : 0
        playing = player.timeControlStatus != .paused
        waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if !oriented, let size = player.currentItem?.presentationSize, size.width > 0, size.height > 0 {
            oriented = true
            if UIDevice.current.userInterfaceIdiom == .phone {
                orientation = size.width > size.height ? "landscape" : "portrait"
            }
        }
        if controls && (playing || locked) && Date() >= deadline && !voiceOver && preview == nil && drag == nil {
            controls = false
        }
    }

    private func pan(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($dragging) { _, value, _ in value = true }
            .onChanged { value in
                guard !locked, !pressing else { return }
                let dx = value.translation.width / max(1, size.width)
                let dy = value.translation.height / max(1, size.height)
                if drag == nil {
                    let x = value.startLocation.x / max(1, size.width)
                    if abs(value.translation.width) > abs(value.translation.height) {
                        guard duration > 0 else { return }
                        drag = .seek(position)
                    } else if x < 0.32 { drag = .brightness(dim) }
                    else if x > 0.68 { drag = .volume(Double(player.volume)) }
                    else { drag = .dismiss }
                }
                switch drag {
                case .seek(let base):
                    preview = CinemaRules.target(start: base, fraction: dx, duration: duration)
                    if let preview { adjustment = CinemaRules.stamp(preview) + " / " + CinemaRules.stamp(duration) }
                case .brightness(let base):
                    dim = min(0.86, max(0, base + dy))
                    adjustment = tr("亮度") + "  \(Int((1-dim)*100))%"
                case .volume(let base):
                    player.volume = Float(min(1, max(0, base - dy)))
                    adjustment = tr("音量") + "  \(Int(player.volume*100))%"
                default: break
                }
            }
            .onEnded { value in
                defer { resetDrag() }
                guard !locked else { return }
                if case .seek = drag, let preview { seek(preview) }
                if case .dismiss = drag, canExit,
                   CinemaRules.exitAllowed(dx: value.translation.width, dy: value.translation.height,
                                           height: size.height, locked: locked) { exit() }
            }
    }
    private func resetDrag() { drag = nil; preview = nil; adjustment = nil }

    private var touchSurface: some View {
        GeometryReader { geo in
            Group {
                if #available(iOS 16.0, *) {
                    Color.clear.contentShape(Rectangle())
                        .gesture(SpatialTapGesture(count:2).onEnded { tap in
                            guard !locked, !obscure, phase == .active else { return }
                            let x = tap.location.x / max(geo.size.width,1)
                            if x < 0.33 { seek(position - 10) }
                            else if x > 0.67 { seek(position + 10) }
                            else { playPause() }
                        }.exclusively(before:TapGesture().onEnded {
                            if controls { controls = false } else { reveal() }
                        }))
                } else {
                    Color.clear.contentShape(Rectangle())
                        .gesture(TapGesture(count:2).onEnded { playPause() }
                          .exclusively(before:TapGesture().onEnded {
                            if controls { controls = false } else { reveal() }
                          }))
                }
            }
                .simultaneousGesture(pan(geo.size))
                .simultaneousGesture(MagnificationGesture().onEnded { scale in
                    if !locked && abs(scale - 1) > 0.08 { fill = scale > 1 }
                })
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 12)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($pressing) { value, state, _ in
                        if case .second(true, _) = value { state = true }
                    })
        }
        .onChange(of: pressing) { hold($0 && !locked && !obscure && phase == .active) }
        .onChange(of: dragging) { active in
            if !active && drag != nil { resetDrag() }
        }
        .accessibilityHidden(true)
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(Text(tr(label)))
    }

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if canExit { icon("chevron.down", "退出全屏", exit) }
                Text(title).font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if allowsPicture && (picture.available || picture.active) {
                    icon(picture.active ? "pip.exit" : "pip.enter", "画中画", picture.toggle)
                }
                Menu {
                    options()
                    if source != nil { Toggle(tr("按站点记住倍速"),isOn:$bySource) }
                    Button(tr("切换画面比例")) { fill.toggle() }
                    Button(tr("自动")) { orientation = "auto"; oriented = true }
                    Button(tr("横屏播放")) { orientation = "landscape"; oriented = true }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel(Text(tr("更多")))
            }.padding(.horizontal, 10)
            Spacer()
            HStack(spacing: 4) {
                icon("lock.open", "锁定控制栏") { locked = true; reveal() }
                Text(CinemaRules.stamp(preview ?? position)).monospacedDigit()
                if duration > 0 {
                    Slider(value: Binding(get: { min(duration, preview ?? position) },
                        set: { preview = $0 }), in: 0...duration, onEditingChanged: { editing in
                            if !editing, let preview { seek(preview); self.preview = nil }
                            reveal()
                        }).accessibilityLabel(Text(tr("视频进度")))
                    Text(CinemaRules.stamp(duration)).monospacedDigit()
                } else { Spacer() }
                Menu {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { speed in
                        Button {
                            if bySource,let source {
                                var values=savedRates; values[source]=Double(speed)
                                if let bytes=try? JSONEncoder().encode(values) { speeds=bytes }
                            } else { preferredRate=Double(speed) }
                            if playing && !temporarySpeed { player.rate = speed }
                            reveal()
                        } label: {
                            if speed == rate { Label("\(speed)×", systemImage: "checkmark") }
                            else { Text("\(speed)×") }
                        }
                    }
                } label: { Text("\(rate)×").font(.subheadline.bold()).frame(minWidth: 50, minHeight: 44) }
                .accessibilityLabel(Text(tr("播放速度")))
            }.font(.caption).padding(.horizontal, 8)
        }
        .background(LinearGradient(colors: [.black.opacity(0.8), .clear, .clear, .black.opacity(0.8)],
            startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CinemaSurface(player: player, picture: picture, fill: fill).ignoresSafeArea().allowsHitTesting(false)
            Color.black.opacity(dim).ignoresSafeArea().allowsHitTesting(false)
            touchSurface
            if controls || voiceOver {
                if locked {
                    icon("lock.fill", "解锁") { locked = false; reveal() }
                        .background(.ultraThinMaterial, in: Circle())
                } else {
                    chrome
                    HStack(spacing: 30) {
                        if duration > 0 { icon("gobackward.10", "后退 10 秒") { seek(position - 10) } }
                        icon(playing ? "pause.fill" : "play.fill", playing ? "暂停" : "播放", playPause)
                            .padding(9).background(.ultraThinMaterial, in: Circle())
                        if duration > 0 { icon("goforward.10", "前进 10 秒") { seek(position + 10) } }
                    }.shadow(radius: 4)
                }
            }
            if let adjustment {
                Text(adjustment).monospacedDigit().padding(12).background(.thinMaterial, in: Capsule()).allowsHitTesting(false)
            } else if temporarySpeed {
                Text("2×").bold().padding(12).background(.thinMaterial, in: Capsule()).allowsHitTesting(false)
            } else if waiting {
                ProgressView().allowsHitTesting(false).offset(y: -50)
            }
            if saveFailed {
                Button(tr("保存失败，请重试"), action: retrySave).buttonStyle(.borderedProminent).offset(y: 54)
            }
        }
        .foregroundColor(.white).tint(.white).environment(\.colorScheme, .dark)
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: controls)
        .statusBarHidden(true)
        .accessibilityIdentifier("movie-player")
        .background(ReaderSceneOrientation(preference: orientation) { denied in
            if denied { orientation = "auto" }
        })
        .task {
            if player.rate > 0 && !temporarySpeed { player.rate = rate }
            while !Task.isCancelled {
                update()
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            }
        }
        .onChange(of: allowsPicture) { allowed in if !allowed { picture.stop() } }
        .onChange(of: obscure) { hidden in if hidden { picture.stop(); hold(false) } }
        .onChange(of: phase) { if $0 != .active { hold(false); resetDrag() } }
        .onDisappear { hold(false); picture.stop() }
    }
}
#endif
