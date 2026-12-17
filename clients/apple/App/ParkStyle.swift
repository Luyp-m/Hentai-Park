import SwiftUI
import ParkCore
#if os(iOS)
import UIKit
#endif

enum ParkStyle {
    static func symbol(_ media: String) -> String {
        switch media {
        case "video": return "play.rectangle.fill"
        case "voice": return "headphones"
        case "game": return "gamecontroller.fill"
        case "novel": return "text.book.closed.fill"
        default: return "book.fill"
        }
    }

    static func feedback() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

extension View {
    func parkToolbar() -> some View {
        padding(.horizontal, 16).padding(.vertical, 6)
            .frame(minHeight: 54)
            .background(.thinMaterial)
    }

    @ViewBuilder func parkList() -> some View {
        modifier(ParkListMetrics())
    }

    func parkHeading() -> some View {
        font(.system(.largeTitle, design: .rounded).bold())
            .padding(.top, 6)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
            .parkHideSeparator()
    }
}

struct ParkBack: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.backward").font(.headline)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
        }.accessibilityLabel(Text(title)).buttonStyle(.plain)
    }
}

struct ParkLink: View {
    var metrics = ParkMetrics()
    @ScaledMetric(relativeTo:.body) private var iconEdge:CGFloat = 32
    let title: String
    let symbol: String
    let tone: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: metrics.inset) {
                Image(systemName: symbol).font(.body.weight(.semibold)).foregroundColor(.white)
                    .frame(width: iconEdge, height: iconEdge).background(tone, in: RoundedRectangle(cornerRadius: ParkRadii.small))
                    .accessibilityHidden(true)
                Text(title).foregroundColor(.primary).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:4)
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundColor(.secondary).accessibilityHidden(true)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct DiscoveryActions: View {
    @AppStorage("park.shortcuts.v1") private var shortcutData=Data()
    @ScaledMetric(relativeTo: .caption) private var shortcutWidth: CGFloat = 60
    @State private var available: CGFloat = 0
    var metrics = ParkMetrics()
    let tr: (String) -> String
    let search: () -> Void
    let history: (() -> Void)?
    let charts: () -> Void
    let board: (() -> Void)?
    let sites: () -> Void
    let subscriptions: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 16) {
            Button(action: search) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                    Text(tr("搜索"))
                    Spacer()
                }.foregroundColor(.secondary).padding(.horizontal).frame(minHeight: 48)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.secondary.opacity(0.15)))
            }
            let layout = ShortcutLayout.read(shortcutData)
            let visible = layout.order.filter {
                !layout.hidden.contains($0) && ($0 != "浏览历史" || history != nil) && ($0 != "网站排行" || board != nil)
            }
            let longest = visible.map { tr($0).count }.max() ?? 0
            let width = shortcutWidth * (longest > 8 ? 1.35 : 1)
            let capacity = available > 0 ? Int((available + ParkGap.xs) / (width + ParkGap.xs)) : 5
            let count = layout.gridCount(items: visible.count, capacity: size.isAccessibilitySize ? min(2, capacity) : capacity)
            if !visible.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ParkGap.xs, alignment: .top), count: count), spacing: metrics.inset) {
                ForEach(visible,id:\.self) { key in
                    switch key {
                    case "浏览历史": if let history { shortcut(key, "clock.arrow.circlepath", .indigo, history) }
                    case "作品排行": shortcut(key, "chart.bar.fill", .orange, charts)
                    case "网站排行": if let board { shortcut(key,"globe",.blue,board) }
                    case "全部站点": shortcut(key, "square.grid.2x2.fill", .teal, sites)
                    default: shortcut(key, "bell.fill", .pink, subscriptions)
                    }
                }
            }
            }
        }.background(GeometryReader { proxy in
            Color.clear.onAppear { available = proxy.size.width }
                .onChange(of: proxy.size.width) { available = $0 }
        }).buttonStyle(.plain).padding(.vertical, metrics.gap)
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).parkHideSeparator()
    }

    private func shortcut(_ key: String, _ symbol: String, _ tone: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundColor(tone)
                    .frame(minWidth: 48, minHeight: 48)
                    .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text(tr(key)).font(.caption.weight(.medium)).multilineTextAlignment(.center).fixedSize(horizontal:false, vertical:true)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }
    }
}

struct ResumeTile: View {
    let work: LibraryWork
    let featured: Bool
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: ParkStyle.symbol(work.media)).font(.title2)
                .frame(width: 48, height: 56)
                .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 5) {
                Text(work.title).font(featured ? .title3.bold() : .headline)
                if let chapter = work.chapters.first(where: { $0.id == work.historyChapter }),
                   !chapter.title.isEmpty, chapter.title != work.title {
                    Text(chapter.title).font(.subheadline).foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: work.media == "video" || work.media == "voice" ? "play.circle.fill" : "arrow.forward.circle.fill")
                .font(.title2).foregroundColor(.accentColor)
        }.padding(.vertical, featured ? 14 : 6).contentShape(Rectangle())
    }
}

struct ParkPlaceholder: View {
    let label: String
    var body: some View {
        VStack(spacing: 18) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 12).frame(width: 52, height: 64)
                    VStack(alignment: .leading, spacing: 10) {
                        Capsule().frame(height: 14)
                        Capsule().frame(width: 116, height: 10)
                    }
                }.foregroundColor(.secondary.opacity(0.14))
            }
        }.padding().modifier(ParkSkeletonPulse()).accessibilityElement(children:.ignore).accessibilityLabel(Text(label))
    }
}

struct ParkResult<Title: View>: View {
    let item: SiteWork
    let session: ProgressSession
    let source: String
    var interactive = true
    @Environment(\.blurCovers) private var privateCovers
    @ViewBuilder let title: () -> Title
    var body: some View {
        HStack(spacing: 12) {
            if !privateCovers, let cover = item.cover, !cover.isEmpty {
                ShelfCover(session: session, source: source, address: cover).frame(width: 60, height: 80)
            }
            VStack(alignment: .leading, spacing: 5) {
                title().font(.headline).foregroundColor(.primary)
                if let authors = item.authors, !authors.isEmpty {
                    Label(authors.prefix(3).joined(separator: " · "), systemImage: "person")
                        .font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
                if let subtitle = item.subtitle, !subtitle.isEmpty, subtitle != item.title {
                    Text(subtitle).font(.subheadline).foregroundColor(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if interactive { Image(systemName: "chevron.forward").font(.caption.bold()).foregroundColor(.secondary) }
        }.padding(.vertical, 6).frame(minHeight: 48).contentShape(Rectangle())
    }
}


// Native push destinations own the title, back button and interactive pop gesture.
// iOS 15, multi-column layouts and modal content keep their explicit close actions.
private struct ParkStackKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var parkStack: Bool {
        get { self[ParkStackKey.self] }
        set { self[ParkStackKey.self] = newValue }
    }
}

private struct RootHeadingKey: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    var parkRootHeading:String {
        get { self[RootHeadingKey.self] }
        set { self[RootHeadingKey.self]=newValue }
    }
}

struct ParkHeader<Actions: View>: View {
    @Environment(\.parkRootHeading) private var rootHeading
    let title: String
    let backTitle: String
    let back: () -> Void
    @ViewBuilder let actions: () -> Actions
    @Environment(\.parkStack) private var native

    var body: some View {
        #if os(iOS)
        if native, #available(iOS 16, *) {
            Color.clear.frame(height: 0)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) { actions() }
                }
        } else { inline }
        #else
        inline
        #endif
    }

    private var inline: some View {
        HStack {
            if rootHeading != title {
                ParkBack(title: backTitle, action: back)
                Text(title).font(.headline).lineLimit(1)
            }
            Spacer()
            actions()
        }.parkToolbar()
    }
}

struct ParkDrill<Root: View, Next: View>: View {
    let presented: Bool
    var pop: (() -> Void)? = nil
    var destinationTitle: String = ""
    @ViewBuilder let root: () -> Root
    @ViewBuilder let next: () -> Next
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.parkStack) private var stack

    var body: some View {
        #if os(iOS)
        if #available(iOS 16, *), stack, let pop {
            root().navigationDestination(isPresented: Binding(
                get: { presented },
                set: { if !$0 && presented { pop() } }
            )) {
                next()
                    .environment(\.parkStack, true)
                    .navigationTitle(destinationTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
            }
        } else {
            // Readers own their dismissal so that they can save progress before leaving.
            ZStack {
                root().allowsHitTesting(!presented).accessibilityHidden(presented)
                    .opacity(presented ? 0 : 1)
                if presented {
                    next()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
                        .environment(\.parkStack, false)
                        .transition(reduced ? .opacity : .move(edge: .trailing))
                        .zIndex(1)
                }
            }
            .animation(reduced ? nil : .easeOut(duration: 0.24), value: presented)
            .navigationBarHidden(!stack || presented)
        }
        #else
        if presented { next() } else { root() }
        #endif
    }
}


extension View {
    @ViewBuilder func parkEdgeBack(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        #if os(iOS)
        modifier(ParkEdgeBack(enabled:enabled,action:action))
        #else
        self
        #endif
    }

    @ViewBuilder func parkDismissKeyboard() -> some View {
        #if os(iOS)
        if #available(iOS 16, *) { scrollDismissesKeyboard(.interactively) }
        else { self }
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct ParkEdgeBack: ViewModifier {
    let enabled:Bool
    let action: () -> Void
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var offset: CGFloat = 0
    func body(content: Content) -> some View {
        let sign: CGFloat = direction == .rightToLeft ? -1 : 1
        GeometryReader { geometry in
            content.frame(width: geometry.size.width, height: geometry.size.height)
                .background(enabled ? Color(uiColor: .systemBackground) : Color.clear)
                .offset(x: reduced || !enabled ? 0 : offset * sign)
                .animation(reduced || offset > 0 ? nil : .easeOut(duration: 0.16), value: offset)
                .overlay(alignment: .leading) {
                    Color.clear.frame(width: enabled ? 18 : 0).contentShape(Rectangle()).allowsHitTesting(enabled)
                        .accessibilityHidden(true)
                        .gesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
                            .updating($offset) { value, state, _ in
                                let delta = value.translation.width * sign
                                if delta > abs(value.translation.height) { state = delta }
                            }.onEnded { value in
                                let delta = value.translation.width * sign
                                guard enabled, delta > max(36, abs(value.translation.height)),
                                      delta > geometry.size.width * 0.32 ||
                                      value.predictedEndTranslation.width * sign > geometry.size.width * 0.6 else { return }
                                action()
                            })
                }
        }
    }
}
#endif


// Keep text entry and actions visually stable while pages load.
struct ParkSearchField: View {
    @Binding var text: String
    let focus: FocusState<Bool>.Binding
    let tr: (String) -> String
    let identifier: String
    let submit: () -> Void
    let clear: () -> Void
    var prompt: String? = nil

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(prompt ?? tr("搜索"), text: $text)
                .textFieldStyle(.plain).focused(focus).submitLabel(.search)
                .disableAutocorrection(true).onSubmit(submit)
                .accessibilityIdentifier(identifier)
            if !text.isEmpty {
                Button {
                    text = ""
                    clear()
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel(Text(tr("清空")))
            }
        }
        .padding(.leading, 14).padding(.trailing, text.isEmpty ? 12 : 0)
        .frame(minHeight: 46)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
            .strokeBorder(focus.wrappedValue ? Color.accentColor.opacity(0.55) : .clear))
    }
}

struct ParkFilterStrip<Content: View>: View {
    var metrics = ParkMetrics()
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: metrics.gap) { content() }.frame(minHeight: metrics.row)
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered).controlSize(.large)
                .padding(.horizontal, ParkGap.page)
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct ParkSiteHeading: View {
    let name: String
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 10) {
            Text(String(name.prefix(1))).font(.subheadline.bold()).foregroundColor(.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(name).font(.headline).foregroundColor(.primary)
            Spacer(minLength: 4)
            if let count { Text(String(count)).font(.caption.monospacedDigit()).foregroundColor(.secondary) }
        }.textCase(nil).padding(.vertical, 3)
    }
}

#if os(iOS)
// Present the keyboard only after UIKit has completed the push transition.
struct ParkFirstAppearance: UIViewControllerRepresentable {
    let perform: () -> Void
    final class Observer: UIViewController {
        var perform: (() -> Void)?
        var appeared = false
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !appeared else { return }
            appeared = true
            perform?()
        }
    }
    func makeUIViewController(context: Context) -> Observer {
        let controller = Observer()
        controller.view.isUserInteractionEnabled = false
        controller.perform = perform
        return controller
    }
    func updateUIViewController(_ controller: Observer, context: Context) { controller.perform = perform }
}
#endif


struct ParkLocalSearch: View {
    @Binding var text: String
    let prompt: String
    let tr: (String) -> String
    @FocusState private var focused: Bool
    var body: some View {
        ParkSearchField(text: $text, focus: $focused, tr: tr, identifier: "local-search",
                        submit: { focused = false }, clear: {}, prompt: prompt)
    }
}

private struct ParkItemRoute<Item: Identifiable, Page: View>: ViewModifier {
    @Binding var item: Item?
    let page: (Item) -> Page
    @Environment(\.parkStack) private var stack
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16, *), stack {
            content.navigationDestination(isPresented: Binding(
                get: { item != nil }, set: { if !$0 { item = nil } }
            )) {
                if let item {
                    page(item).environment(\.parkStack, true)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
        } else {
            content.parkPanel(item: $item) { page($0) }
        }
        #else
        content.sheet(item: $item, content: page)
        #endif
    }
}

extension View {
    func parkRoute<Item: Identifiable, Page: View>(item: Binding<Item?>, @ViewBuilder page: @escaping (Item) -> Page) -> some View {
        modifier(ParkItemRoute(item: item, page: page))
    }
}

// Compact sheets can expand. Long forms and accessibility sizes start full-height.
private struct ParkSheetLayout: ViewModifier {
    let compact: Bool
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16, *) {
            content.environment(\.parkStack, false)
                .scrollDismissesKeyboard(.interactively)
                .presentationDetents(compact && !size.isAccessibilitySize ? [.medium, .large] : [.large])
                .presentationDragIndicator(.visible)
        } else {
            content.environment(\.parkStack, false)
        }
        #else
        content
        #endif
    }
}

extension View {
    func parkSheet(compact: Bool = false) -> some View {
        modifier(ParkSheetLayout(compact: compact))
    }
}

struct ParkSheetTitle: View {
    let title: String
    let closeLabel: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "xmark").font(.subheadline.bold()).foregroundColor(.secondary)
                    .frame(width: 32, height: 32).background(Color.secondary.opacity(0.12), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(Text(closeLabel)).keyboardShortcut(.cancelAction)
        }.padding(.vertical, ParkGap.xs)
    }
}

#if os(iOS)
import UserNotifications

struct ParkDiagnostics: View {
    let tr: (String) -> String
    @ObservedObject var queue: DownloadQueue
    @ObservedObject var order: SiteDisplayOrder
    @State private var available: Int64?
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if queue.systemExpirations > 0 {
                Text(tr("后台下载已被系统停止，请返回应用后重试") + " × " + String(queue.systemExpirations))
                    .font(.footnote).fixedSize(horizontal:false,vertical:true)
            }
            Text("iOS " + UIDevice.current.systemVersion + " · " +
                 (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"))
            HStack {
                Text(tr("网络连接"))
                Spacer()
                Text(queue.wifi.map { $0 ? "Wi-Fi" : tr("已连接") } ?? tr("未连接"))
            }
            if let available {
                HStack {
                    Text(tr("可用空间"))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))
                        .foregroundColor(available < 536870912 ? .orange : .secondary)
                }
            }
            if let date = order.checkedAt {
                HStack {
                    Text(tr("站点") + " · " + String(order.elapsed.count) + "/" + String(order.elapsed.count + order.problems.count))
                    Spacer()
                    Text(date, style: .relative).font(.caption)
                }
            }
            if queue.failed { Label(tr("下载失败"), systemImage: "exclamationmark.triangle") }
            Button(tr("清空预览缓存")) {
                NotificationCenter.default.post(name: .parkPreviewReset, object: nil)
            }
        } label: { Label(tr("系统诊断"), systemImage: "stethoscope") }
        .task(id: expanded) {
            guard expanded else { return }
            available = await Task.detached(priority: .utility) {
                let values = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
                return (values?[.systemFreeSize] as? NSNumber)?.int64Value
            }.value
        }
    }
}

struct SigningStatus: View {
    let tr: (String) -> String
    @State private var expiry: Date?
    @State private var enabled = false
    @State private var failed = false
    @State private var busy = false
    @AppStorage("park.profile.alert.enabled") private var optedIn = false
    private static let requestID = "park.local.profile.expiry"

    static func profileDate() async -> Date? {
        await Task.detached(priority: .utility) {
            guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
                  let data = try? Data(contentsOf: url) else { return nil as Date? }
            return Self.date(in: data)
        }.value
    }

    private static func request(date: Date, title: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = date.formatted(date: .long, time: .shortened)
        let components = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute,.second,.timeZone],
            from: date.addingTimeInterval(-86400))
        return UNNotificationRequest(identifier: requestID, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
    }

    @MainActor static func reconcile(title: String) async {
        let defaults = UserDefaults.standard
        let key = "park.profile.alert.enabled"
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().first { $0.identifier == requestID }
        if defaults.object(forKey: key) == nil, pending != nil { defaults.set(true, forKey: key) }
        guard defaults.bool(forKey: key), let date = await profileDate() else { return }
        guard date.timeIntervalSinceNow > 86400 else {
            center.removePendingNotificationRequests(withIdentifiers: [requestID])
            return
        }
        if let trigger = pending?.trigger as? UNCalendarNotificationTrigger,
           let next = trigger.nextTriggerDate(), abs(next.timeIntervalSince(date) + 86400) < 60 { return }
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional,
              defaults.bool(forKey: key), !Task.isCancelled else { return }
        try? await center.add(request(date: date, title: title))
        if !defaults.bool(forKey: key) { center.removePendingNotificationRequests(withIdentifiers: [requestID]) }
    }

    nonisolated static func date(in data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8))?.lowerBound,
              let end = data.range(of: Data("</plist>".utf8), in: start..<data.endIndex)?.upperBound,
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start..<end),
                options: [], format: nil) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    var body: some View {
        DisclosureGroup {
            if let expiry {
                Text(expiry.formatted(date: .long, time: .shortened))
                if expiry.timeIntervalSinceNow > 86400 {
                    Toggle(tr("到期前一天提醒"), isOn: Binding(get: { enabled }, set: { value in
                        Task { await schedule(value, expiry) }
                    })).disabled(busy)
                }
                if failed { Text(tr("需要通知权限才能发送更新提醒")).foregroundColor(.orange) }
            } else { Text(tr("未知")) }
        } label: {
            HStack {
                Label(tr("签名到期"), systemImage: "calendar.badge.clock")
                Spacer()
                if let expiry { Text(expiry, style: .relative).font(.caption).foregroundColor(.secondary) }
            }
        }.task {
            expiry = await Self.profileDate()
            let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
            enabled = requests.contains { $0.identifier == Self.requestID }
            failed = optedIn && !enabled && (expiry?.timeIntervalSinceNow ?? 0) > 86400
        }
    }

    private func schedule(_ value: Bool, _ date: Date) async {
        busy = true
        defer { busy = false }
        failed = false
        let center = UNUserNotificationCenter.current()
        if !value {
            optedIn = false
            center.removePendingNotificationRequests(withIdentifiers: [Self.requestID])
            enabled = false
            return
        }
        do {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { failed = true; return }
            try await center.add(Self.request(date: date, title: tr("签名到期")))
            optedIn = true
            enabled = true
        } catch { failed = true }
    }
}
#endif

struct FollowButton: View {
    let name: String
    let tr: (String) -> String
    @AppStorage("park.following") private var saved = Data()
    var body: some View {
        let list = (try? JSONDecoder().decode([String].self, from: saved)) ?? []
        let marked = list.contains(name)
        Button {
            let updated = marked ? list.filter { $0 != name } : [name] + list
            if let data = try? JSONEncoder().encode(updated) { saved = data }
        } label: {
            Image(systemName: marked ? "star.fill" : "star").foregroundColor(.orange).frame(width: 44, height: 44)
        }.buttonStyle(.borderless).accessibilityLabel(tr(marked ? "已关注作者" : "关注作者") + " " + name)
    }
}

// Use a common presentation boundary without overriding the page's chosen detents.
struct ParkPanelVisible: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

private struct ParkPanelBoundary: ViewModifier {
    @Environment(\.privacyObscured) private var obscured
    func body(content: Content) -> some View {
        panel(content).opacity(obscured ? 0 : 1)
            .accessibilityHidden(obscured).allowsHitTesting(!obscured)
    }
    @ViewBuilder private func panel(_ content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16, *) {
            content.environment(\.parkStack, false)
                .scrollDismissesKeyboard(.interactively)
                .presentationDragIndicator(.visible)
        } else { content.environment(\.parkStack, false) }
        #else
        content
        #endif
    }
}

extension View {
    func parkPanel<Page: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                               @ViewBuilder content: @escaping () -> Page) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) { content().modifier(ParkPanelBoundary()) }
            .preference(key:ParkPanelVisible.self, value:isPresented.wrappedValue)
    }
    func parkPanel<Item: Identifiable, Page: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                               @ViewBuilder content: @escaping (Item) -> Page) -> some View {
        sheet(item: item, onDismiss: onDismiss) { value in content(value).modifier(ParkPanelBoundary()) }
            .preference(key:ParkPanelVisible.self, value:item.wrappedValue != nil)
    }


}

struct ParkEmpty: View {
    let title: String
    var symbol = "magnifyingglass"
    var body: some View {
        ParkEmptyState(icon: symbol, title: title)
            .listRowBackground(Color.clear)
    }
}

struct ParkNextPage: View {
    let tr: (String) -> String
    let automatic: Bool
    let load: () -> Void
    @AppStorage("park.autoPage") private var enabled = true
    @Environment(\.scenePhase) private var phase
    @State private var requested = false
    private func request() {
        guard !requested else { return }
        requested = true
        load()
    }
    var body: some View {
        Button(action: request) {
            Label(tr("加载更多"), systemImage: "arrow.down.circle")
                .frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.borderless)
        .onDisappear { requested = false }
        .task(id:phase) {
            guard automatic && enabled && phase == .active else { return }
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            if !Task.isCancelled && phase == .active && enabled { request() }
        }
    }
}

struct ParkTop: View {
    let tr: (String) -> String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Button {
            withAnimation(reduced ? nil : .easeOut(duration: 0.24)) { action() }
        } label: {
            Image(systemName: "arrow.up").font(.headline).frame(width: 44,height: 44)
                .background(.regularMaterial, in: Circle()).shadow(color: .black.opacity(0.12),radius: 5,y: 2)
        }.buttonStyle(.plain).accessibilityLabel(tr("回到顶部")).padding(12)
    }
}

// Unrelated web origins use a temporary profile. A plugin cannot grant another
// domain access to its website data simply by including a link in its results.
@MainActor struct ParkWebLink: View {
    let title: String
    let url: URL
    let site: String?
    let tr: (String) -> String
    @State private var prompt = false
    @State private var open = false
    var body: some View {
        #if os(iOS)
        Button { prompt = true } label: {
            Label(title, systemImage: "globe").frame(minHeight: 40)
        }.buttonStyle(.borderless)
        .confirmationDialog(tr("原站网页可能直接显示未模糊的图片。"),isPresented:$prompt,titleVisibility:.visible) {
            Button(title + " · " + (url.host ?? "")) { open = true }
            Button(tr("取消"),role:.cancel) {}
        }
        .parkPanel(isPresented:$open,onDismiss:{
            if site != nil { NotificationCenter.default.post(name:.parkPreviewReset,object:nil) }
        }) { ParkOriginalPage(url:url,site:site,tr:tr).parkSheet() }
        #else
        Link(title,destination:url)
        #endif
    }
}

#if os(iOS)
struct SearchProvider: Identifiable, Codable {
    var id = UUID()
    var name: String
    var pattern: String
    var enabled = true
    static let defaults = [
        SearchProvider(name:"Google",pattern:"https://www.google.com/search?q={keyword}"),
        SearchProvider(name:"Bing",pattern:"https://www.bing.com/search?q={keyword}"),
        SearchProvider(name:"Brave",pattern:"https://search.brave.com/search?q={keyword}"),
        SearchProvider(name:"DuckDuckGo",pattern:"https://duckduckgo.com/?q={keyword}")
    ]
    func link(_ term:String) -> URL? {
        let parts = pattern.components(separatedBy:"{keyword}")
        guard term.utf8.count <= 2048,
              pattern.count <= 2048, parts.count == 2, parts[0].hasSuffix("="), parts[0].contains("?"),
              !pattern.contains("#"), !pattern.contains("\\"),
              let base = URL(string:parts[0]+"test"+parts[1]), ParkWebAddress.valid(base),
              ParkWebAddress.origin(base.absoluteString) != nil,
              let encoded = term.addingPercentEncoding(withAllowedCharacters:CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")),
              let url = URL(string:parts[0]+encoded+parts[1]), url.host == base.host, ParkWebAddress.valid(url)
        else { return nil }
        return url
    }
}

@MainActor struct ResourceWebSearch: View {
    let keyword:String
    let incognito:Bool
    let tr:(String)->String
    @State private var open = false
    var body:some View {
        Button { open = true } label: { Label(tr("外部搜索"),systemImage:"globe") }
            .buttonStyle(.borderless)
            .parkPanel(isPresented:$open) { SearchProviderPanel(initial:keyword, incognito:incognito,tr:tr) }
    }
}

@MainActor struct SearchProviderPanel: View {
    let initial:String
    let incognito:Bool
    let tr:(String)->String
    var origin:String = ""
    @Environment(\.dismiss) private var dismiss
    @AppStorage("park.searchProviders.v1") private var data = Data()
    @State private var providers = [SearchProvider]()
    @State private var draft:SearchProvider?
    @State private var query = ""
    @State private var editing = false
    private func save() {
        guard !incognito, let bytes = try? JSONEncoder().encode(providers) else { return }
        data = bytes
    }
    var body:some View {
        VStack {
            ParkSheetTitle(title:tr("外部搜索"),closeLabel:tr("完成")) { dismiss() }.padding(.horizontal)
            List {
                Section {
                    ParkLocalSearch(text:$query,prompt:tr("关键词"),tr:tr)
                    Text(tr("仅在确认后向所选网站发送关键词。")).font(.caption).foregroundColor(.secondary)
                }
                if !incognito {
                    Button(tr(editing ? "完成" : "编辑")) { editing.toggle() }
                }
                Section {
                    ForEach(providers) { item in
                        if editing {
                            HStack {
                                Button(item.name) { draft = item }.buttonStyle(.borderless)
                                Toggle(item.name,isOn:Binding(get:{item.enabled},set:{ value in
                                    if let i = providers.firstIndex(where:{$0.id == item.id}) { providers[i].enabled = value; save() }
                                })).labelsHidden()
                            }
                        } else if item.enabled, let url = item.link(query) {
                            ParkWebLink(title:item.name,url:url,site:nil,tr:tr)
                                .disabled(query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        }
                    }.onDelete { ids in providers.remove(atOffsets:ids); save() }
                     .onMove { ids, dest in providers.move(fromOffsets:ids,toOffset:dest); save() }
                }.deleteDisabled(!editing).moveDisabled(!editing)
                if !incognito {
                    Button { draft = SearchProvider(name:"",pattern:origin.isEmpty ? "" : origin+"search?q={keyword}") }
                    label: { Label(tr("添加"),systemImage:"plus") }
                }
                if !incognito { NativeSearchPane(query:query,tr:tr) }
                ParkWebLink(title:"SearXNG · "+tr("站点"),url:URL(string:"https://searx.space/")!,site:nil,tr:tr)
            }.parkList().parkDismissKeyboard()
             .environment(\.editMode,.constant(editing ? .active : .inactive))
        }.onAppear {
            query = initial
            providers = incognito ? SearchProvider.defaults : (try? JSONDecoder().decode([SearchProvider].self,from:data)) ?? SearchProvider.defaults
        }.parkPanel(item:$draft) { item in
            ProviderEditor(value:item,tr:tr) { updated in
                if let i = providers.firstIndex(where:{$0.id == item.id}) { providers[i] = updated }
                else { providers.append(updated) }
                save(); draft = nil
            }
        }
    }
}

@MainActor private struct ProviderEditor: View {
    @State var value:SearchProvider
    let tr:(String)->String
    let done:(SearchProvider)->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack {
            ParkSheetTitle(title:tr("搜索模板"),closeLabel:tr("取消")) { dismiss() }.padding(.horizontal)
            Form {
                TextField(tr("名称"),text:$value.name)
                TextField("https://example.org/search?q={keyword}",text:$value.pattern)
                    .textInputAutocapitalization(.never).disableAutocorrection(true).keyboardType(.URL)
                Text("SearXNG · https://example.org/search?q={keyword}").font(.caption).textSelection(.enabled)
                if let sample = value.link("demo") { Text(sample.absoluteString).font(.caption).foregroundColor(.secondary) }
                Button(tr("保存")) { done(value) }.disabled(value.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || value.link("demo") == nil)
            }
        }
    }
}
#endif

private struct LaterItem:Identifiable,Codable {
    let site:String
    let work:String
    let title:String
    var id:[String] { [site,work] }
    static func read(_ data:Data)->[LaterItem] {
        (try? JSONDecoder().decode([LaterItem].self,from:data)) ?? []
    }
}

struct LaterButton:View {
    static func finished(_ key:ChapterKey) {
        let store=UserDefaults.standard
        guard store.bool(forKey:"park.later.autoRemove"),let data=store.data(forKey:"park.later.v1") else { return }
        let rows=LaterItem.read(data)
        let remaining=rows.filter { $0.site != key.source || $0.work != key.workId }
        if rows.count != remaining.count,let bytes=try? JSONEncoder().encode(remaining) {
            store.set(bytes,forKey:"park.later.v1")
        }
    }
    let site:String
    let id:String
    let title:String
    let tr:(String)->String
    @AppStorage("park.later.v1") private var data = Data()
    var body:some View {
        let saved = LaterItem.read(data).contains { $0.id == [site,id] }
        Button {
            var rows = LaterItem.read(data).filter { $0.id != [site,id] }
            if !saved { rows.insert(LaterItem(site:site,work:id,title:title),at:0) }
            else { LaterTrash.keep(LaterItem.read(data).filter { $0.id == [site,id] }) }
            if let bytes = try? JSONEncoder().encode(rows) { data = bytes }
            #if os(iOS)
            UISelectionFeedbackGenerator().selectionChanged()
            #endif
        } label: { Label(tr("稍后看"),systemImage:saved ? "bookmark.fill" : "bookmark") }
        .accessibilityValue(saved ? tr("已启用") : "")
    }
}

@MainActor struct LaterShelf:View {
    let session:ProgressSession
    let locale:String
    let tr:(String)->String
    @AppStorage("park.later.v1") private var data = Data()
    @EnvironmentObject private var queue:DownloadQueue
    @AppStorage("park.later.autoRemove") private var autoRemove=false
    @State private var selecting=false
    @State private var choices=Set<[String]>()
    @State private var confirmDownload=false
    @State private var job:Task<Void,Never>?
    @State private var failures=[String:String]()
    @State private var previous:Data?
    private func transfer(_ requested:[LaterItem]) {
        guard job==nil,let library=InstalledSources.library else { return }
        failures=[:]
        job=Task {
            defer { job=nil }
            do {
                let sites=try await session.sites(library)
                let known=try await session.libraryWorks()
                for item in requested {
                    guard !Task.isCancelled else { return }
                    do {
                        guard let site=sites.first(where:{ $0.key==item.site && $0.enabled && $0.detail }) else { throw SourceFailure.Unavailable }
                        if known.contains(where: { $0.source==item.site && $0.workId==item.work && ($0.downloaded || $0.invalidDownload) }) {
                            failures[item.title]="已下载"; continue
                        }
                        let detail=try await session.siteDetail(library,site:item.site,id:item.work)
                        try Task.checkCancellation()
                        let work=try await session.openSiteWork(library,site:site,item:detail,incognito:true)
                        guard !work.chapters.isEmpty,detail.chaptersComplete != false else { throw SourceFailure.Unavailable }
                        if work.media=="video",site.nativeVideo,let first=work.chapters.first {
                            let lines=try await session.videoChoices(library,key:ChapterKey(source:item.site,workId:item.work,chapterId:first.id))
                            let options=lines.options()
                            guard !options.isEmpty else { throw SourceFailure.Unavailable }
                            let index=options.firstIndex(where:{$0.preferred}) ?? 0
                            try Task.checkCancellation()
                            try await session.enqueueDownload(work:work,detail:detail,chapters:work.chapters,lines:lines,index:UInt32(index))
                        } else if ["comic","novel"].contains(work.media) {
                            try Task.checkCancellation()
                            try await session.enqueueDownload(work:work,detail:detail,chapters:work.chapters)
                        } else { throw SourceFailure.Unsupported }
                        choices.remove(item.id); queue.didEnqueue()
                    } catch { if !Task.isCancelled { failures[item.title]=siteMessage(error) } }
                }
            } catch { if !Task.isCancelled { failures[tr("稍后看")]=siteMessage(error) } }
        }
    }
    @ViewBuilder private func commands(_ all:[LaterItem])->some View {
        Toggle(tr("视频")+" · "+tr("看完自动移除"),isOn:$autoRemove)
        if job != nil {
            HStack { ProgressView(); Button(tr("停止")) { job?.cancel() } }
        } else if selecting {
            HStack {
                Button(tr("全选")) { choices=Set(all.map(\.id)) }
                Button(tr("下载")+" · \(choices.count)") { confirmDownload=true }.disabled(choices.isEmpty)
                Button(tr("移除"),role:.destructive) {
                    previous=data
                    LaterTrash.keep(all.filter{choices.contains($0.id)})
                    if let bytes=try? JSONEncoder().encode(all.filter{!choices.contains($0.id)}) { data=bytes }
                    choices=[]; selecting=false
                }.disabled(choices.isEmpty)
                Button(tr("取消")) { choices=[]; selecting=false }
            }.confirmationDialog(tr("开始下载")+" · "+tr("全部")+" · \(choices.count)",isPresented:$confirmDownload,titleVisibility:.visible) {
                Button(tr("开始下载")) { transfer(all.filter{choices.contains($0.id)}) }
                Button(tr("取消"),role:.cancel) {}
            } message: { Text(all.filter{choices.contains($0.id)}.map(\.title).joined(separator:"\n")) }
        } else if !all.isEmpty { Button(tr("批量选择")) { selecting=true } }
        if !failures.isEmpty {
            DisclosureGroup(tr("下载详情")+" · \(failures.count)") {
                ScrollView { ForEach(failures.keys.sorted(),id:\.self) { name in Text(name+" · "+tr(failures[name] ?? "下载失败")) } }.frame(maxHeight:120)
            }
        }
    }
    @State private var playlist=[LaterItem]()
    @State private var selected:LaterItem?
    @State private var open = false
    @State private var query = ""
    var body:some View {
        let all = LaterItem.read(data)
        Button { open = true } label: {
            Label(tr("稍后看")+" · "+String(all.count),systemImage:"bookmark")
        }.buttonStyle(.borderless)
        .parkPanel(isPresented:$open,onDismiss:{ job?.cancel(); playlist=[]; choices=[]; selecting=false; failures=[:]; previous=nil; selected=nil; query="" }) {
            if !playlist.isEmpty,let library=InstalledSources.library {
                LaterPlayer(session:session,library:library,items:playlist,tr:tr) { playlist=[] }
            } else if let item = selected {
                StoredSiteDetails(session:session,source:item.site,workId:item.work,title:item.title,
                  locale:locale,incognito:false,tr:tr,back:{ selected=nil })
            } else {
                VStack {
                    ParkSheetTitle(title:tr("稍后看"),closeLabel:tr("完成")) { open = false }.padding(.horizontal)
                    ParkLocalSearch(text:$query,prompt:tr("搜索"),tr:tr).padding(.horizontal)
                    if previous != nil { Button(tr("撤销")) { if let previous {
                        let old=LaterItem.read(previous)
                        let current=LaterItem.read(data)
                        let ids=Set(old.map(\.id))
                        if let restored=try? JSONEncoder().encode(current.filter{!ids.contains($0.id)}+old) { data=restored }
                    }; previous = nil } }
                    #if os(iOS)
                    if !selecting && query.isEmpty && !all.isEmpty { EditButton() }
                    #endif
                    if !selecting && job==nil && !all.isEmpty && query.isEmpty {
                        Button(tr("连续播放视频")) { playlist=all }
                        LaterTrash(tr:tr,data:$data)
                    } else if all.isEmpty { LaterTrash(tr:tr,data:$data) }
                    commands(all).padding(.horizontal)
                    let filtered = all.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
                    List {
                        if filtered.isEmpty { ParkEmpty(title:tr(query.isEmpty ? "暂无内容" : "没有结果")) }
                        ForEach(filtered) { item in
                            Button {
                                guard job==nil else { return }
                                if selecting {
                                    if !choices.insert(item.id).inserted { choices.remove(item.id) }
                                } else { selected = item }
                            } label: {
                                if selecting { Image(systemName:choices.contains(item.id) ? "checkmark.circle.fill" : "circle") }
                                VStack(alignment:.leading) {
                                    Text(item.title).foregroundColor(.primary)
                                    Text(item.site).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }.onDelete { offsets in
                            let removed = Set(offsets.map { filtered[$0].id })
                            previous = data
                            LaterTrash.keep(all.filter{removed.contains($0.id)})
                            if let bytes = try? JSONEncoder().encode(all.filter { !removed.contains($0.id) }) { data = bytes }
                        }.onMove { offsets,index in
                            guard query.isEmpty else { return }
                            var items = all
                            items.move(fromOffsets:offsets,toOffset:index)
                            if let bytes = try? JSONEncoder().encode(items) { data = bytes }
                        }.moveDisabled(!query.isEmpty || selecting).deleteDisabled(selecting)
                    }.parkList().parkDismissKeyboard()
                }
            }
        }
    }
}

private struct LaterTrash:View {
    let tr:(String)->String
    @Binding var data:Data
    @AppStorage("park.later.bin") private var bin=Data()
    @State private var clear=false
    static func keep(_ rows:[LaterItem]) {
        let old=LaterItem.read(UserDefaults.standard.data(forKey:"park.later.bin") ?? Data())
        let ids=Set(rows.map(\.id))
        if let bytes=try? JSONEncoder().encode(Array((rows+old.filter{!ids.contains($0.id)}).prefix(100))) {
            UserDefaults.standard.set(bytes,forKey:"park.later.bin")
        }
    }
    var body:some View {
        let existing=Set(LaterItem.read(data).map(\.id))
        let rows=LaterItem.read(bin).filter{!existing.contains($0.id)}
        if !bin.isEmpty {
            DisclosureGroup(tr("回收站")+" · \(rows.count)") {
                ScrollView {
                    ForEach(rows) { item in
                        Button(tr("恢复")+" · "+item.title) {
                            if let bytes=try? JSONEncoder().encode([item]+LaterItem.read(data)) {
                                data=bytes
                                bin=(try? JSONEncoder().encode(rows.filter{$0.id != item.id})) ?? bin
                            }
                        }
                    }
                    Button(tr("清空"),role:.destructive) { clear=true }
                    .confirmationDialog(tr("回收站"),isPresented:$clear) {
                        Button(tr("清空"),role:.destructive) { bin=Data() }
                    }
                }.frame(maxHeight:130)
            }.padding(.horizontal)
        }
    }
}

@MainActor private struct LaterPlayer:View {
    let session:ProgressSession
    let library:SourceLibrary
    let items:[LaterItem]
    let tr:(String)->String
    let close:()->Void
    @State private var index=0
    @State private var key:ChapterKey?
    @State private var episodes=[OfflineChapter]()
    @State private var errorText:String?
    @State private var retry=0
    private func next() {
        key=nil
        if index+1<items.count { index+=1 } else { close() }
    }
    var body:some View {
        let item=items[index]
        Group {
            if let key {
                MovieReader(key:key,title:item.title,incognito:false,showBack:true,tr:tr,back:close,library:library,
                    immersive:true,episodes:episodes,selectEpisode:{ self.key=$0 },queueEnd:next).id(key)
            } else {
                VStack(spacing:18) {
                    Text("\(index+1) / \(items.count)").font(.caption)
                    Text(item.title)
                    if let errorText {
                        Text(tr(errorText))
                        Button(tr("重试")) { retry+=1 }
                        Button(tr("跳过")) { next() }
                    } else { ParkLoading() }
                    Button(tr("停止"),action:close)
                }
            }
        }.task(id:[index,retry]) {
            errorText=nil
            do {
                let sites=try await session.sites(library)
                try Task.checkCancellation()
                guard let site=sites.first(where:{$0.key==item.site && $0.enabled && $0.nativeVideo && $0.detail}) else { next(); return }
                let detail=try await session.siteDetail(library,site:item.site,id:item.work)
                try Task.checkCancellation()
                let work=try await session.openSiteWork(library,site:site,item:detail,incognito:true)
                try Task.checkCancellation()
                guard work.media=="video",let first=work.chapters.first,detail.chaptersComplete != false else { next(); return }
                episodes=work.chapters
                key=ChapterKey(source:item.site,workId:item.work,chapterId:first.id)
            } catch { if !Task.isCancelled { errorText=siteMessage(error) } }
        }
    }
}

@MainActor struct RootLayoutEditor:View {
    let tr:(String)->String
    let close:()->Void
    @State private var draft:RootLayout
    @State private var confirming=false
    @State private var failed=false

    init(layout:RootLayout,tr:@escaping (String)->String,close:@escaping ()->Void) {
        self.tr=tr
        self.close=close
        _draft=State(initialValue:layout)
    }

    private var remaining:[RootID] {
        RootID.supported.filter { !draft.roots.contains($0) }
    }

    private func save() {
        do {
            try draft.save()
            close()
        } catch { failed=true }
    }

    var body:some View {
        VStack(spacing:0) {
            HStack {
                Button(tr("取消"),action:close).buttonStyle(ParkActionStyle(kind:.quiet))
                Spacer()
                Text(tr("底部导航")).font(.headline)
                Spacer()
                Button(tr("完成"),action:save).buttonStyle(ParkActionStyle(kind:.primary)).disabled(!draft.valid)
                    .accessibilityIdentifier("root-save")
            }.padding()
            List {
                if failed {
                    Text(tr("保存失败，请重试"))
                    Button(tr("重试"),action:save)
                }
                Section {
                    Picker(tr("默认启动页"),selection:$draft.start) {
                        ForEach(draft.roots) { root in Text(tr(root.label.title)).tag(root) }
                    }.pickerStyle(.menu)
                }
                Section(header:Text(tr("底部导航")+" · "+String(draft.roots.count)+"/5")) {
                    ForEach(draft.roots) { root in
                        HStack {
                            Label(tr(root.label.title),systemImage:root.label.icon)
                            Spacer()
                            Menu {
                                Menu(tr("替换")) {
                                    ForEach(remaining) { other in
                                        Button(tr(other.label.title)) { draft.replace(root,with:other) }
                                    }
                                }
                                Button(tr("隐藏")) { draft.hide(root) }.disabled(draft.roots.count<=3)
                            } label: {
                                Image(systemName:"ellipsis.circle").frame(width:44,height:44)
                            }.buttonStyle(.borderless).accessibilityLabel(tr(root.label.title)+" · "+tr("更多"))
                        }
                    }.onMove { draft.roots.move(fromOffsets:$0,toOffset:$1) }
                }
                if draft.roots.count < 5 {
                    Section(header:Text(tr("全部功能"))) {
                        ForEach(remaining) { root in
                            Button { draft.add(root) } label: {
                                Label(tr(root.label.title),systemImage:"plus.circle").frame(minHeight:44)
                            }
                        }
                    }
                }
                Section {
                    Button(role:.destructive) { confirming=true } label: { Label(tr("恢复默认"),systemImage:"arrow.counterclockwise") }
                        .confirmationDialog(tr("恢复默认")+" · "+tr("底部导航"),isPresented:$confirming,titleVisibility:.visible) {
                            Button(tr("恢复默认"),role:.destructive) { draft = .standard }
                            Button(tr("取消"),role:.cancel) {}
                        }
                }
            }
            #if os(iOS)
            .environment(\.editMode,.constant(.active))
            #endif
        }.parkSheet()
    }
}

extension View {
    @ViewBuilder func parkHideSeparator() -> some View {
        if #available(macOS 13, *) { self.listRowSeparator(.hidden) }
        else { self }
    }

    @ViewBuilder func parkCapsuleBorder() -> some View {
        if #available(macOS 14, *) { self.buttonBorderShape(.capsule) }
        else { self }
    }
}

#if os(macOS)
extension View {
    @ViewBuilder func parkDefaultAction(_ enabled:Bool) -> some View {
        if enabled { self.keyboardShortcut(.defaultAction) }
        else { self }
    }
}
#endif
