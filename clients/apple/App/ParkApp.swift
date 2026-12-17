import SwiftUI
import UniformTypeIdentifiers
import ParkCore
import ImageIO
import LocalAuthentication
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private struct PrivacyObscuredKey: EnvironmentKey { static let defaultValue = false }
private struct CoverBlurKey: EnvironmentKey { static let defaultValue = false }
private struct DataSavingModeKey: EnvironmentKey { static let defaultValue = DataSavingMode.off }
#if os(iOS)
private struct WindowSceneIdentifierKey: EnvironmentKey { static let defaultValue: String? = nil }
private extension EnvironmentValues {
    var windowSceneIdentifier: String? {
        get { self[WindowSceneIdentifierKey.self] }
        set { self[WindowSceneIdentifierKey.self] = newValue }
    }
}
#endif
extension EnvironmentValues {
    var dataSavingMode: DataSavingMode {
        get { self[DataSavingModeKey.self] }
        set { self[DataSavingModeKey.self] = newValue }
    }
    var blurCovers: Bool {
        get { self[CoverBlurKey.self] }
        set { self[CoverBlurKey.self] = newValue }
    }
    var privacyObscured: Bool {
        get { self[PrivacyObscuredKey.self] }
        set { self[PrivacyObscuredKey.self] = newValue }
    }
}

@main
@MainActor
struct ParkApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ParkAppDelegate.self) private var delegate
    #else
    @NSApplicationDelegateAdaptor(DesktopActivation.self) private var desktop
    #endif
    @StateObject private var access = LibraryAccess()
    @StateObject private var downloads = DownloadQueue()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ProtectedWindow(access: access).environmentObject(downloads).environmentObject(downloads.recordings)
                .preferredColorScheme(access.colorScheme)
                .accentColor(access.privacy?.seedColor.map { Color(parkRGB: $0) })
            #if os(macOS)
                .environmentObject(desktop)
            #endif
        }
            .onChange(of: phase) { downloads.transition($0) }
            #if os(macOS)
            .onChange(of: desktop.active) { access.transition($0 ? .active : .inactive) }
            .commands { LibraryCommands(access: access) }
            #else
            .onChange(of: phase) { access.transition($0) }
            #endif
    }
}

#if os(macOS)
@MainActor private final class DesktopActivation: NSObject, NSApplicationDelegate, ObservableObject {
    @Published private(set) var active = false

    func applicationDidBecomeActive(_ notification: Notification) { active = true }
    func applicationWillResignActive(_ notification: Notification) { active = false }
}

@MainActor private struct DesktopWindowActivity: NSViewRepresentable {
    @Binding var main: Bool

    func makeNSView(context: Context) -> Monitor {
        let monitor = Monitor()
        monitor.changed = { main = $0 }
        return monitor
    }

    func updateNSView(_ view: Monitor, context: Context) {}

    final class Monitor: NSView {
        var changed: ((Bool) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
                center.addObserver(self, selector: #selector(updateActivity(_:)), name: name, object: window)
            }
            // 等 SwiftUI 安装好观察视图后同步初始状态，再以原生窗口通知更新。
            Task { @MainActor [weak self] in self?.updateActivity() }
        }

        @objc private func updateActivity(_ notification: Notification? = nil) {
            changed?(window?.isMainWindow == true)
        }
    }
}
#endif

@MainActor private final class LibraryAccess: ObservableObject {
    @Published private(set) var privacy: LibraryPrivacy?
    @Published private var protection = LibraryLockState()
    var locked: Bool { protection.locked }
    @Published private(set) var failed = false
    @Published private(set) var busy = false
    private var authentication: LAContext?
    private var labels: [String: String] = [:]
    private var copy = try? CopyCatalog(locale: Locale.preferredLanguages.first ?? "en", pluginJson: nil) {
        didSet { labels.removeAll(keepingCapacity: true) }
    }
    func tr(_ key: String) -> String {
        if let value = labels[key] { return value }
        let value = copy?.text(key: key, params: [:]) ?? key
        if labels.count < 2048 { labels[key] = value }
        return value
    }
    var locale: String { copy?.locale() ?? "en" }
    var colorScheme: ColorScheme? {
        switch privacy?.themeMode { case 1: return .light; case 2: return .dark; default: return nil }
    }

    func load(confirmAge: Bool = false, afterRestore: Bool = false) async {
        if afterRestore {
            // 同一进程的其他窗口可能正在保存设置；随后按恢复出的配置重新评估应用锁。
            while busy {
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            }
        }
        guard !busy, privacy == nil || confirmAge || afterRestore else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            let settings: LibraryPrivacy
            do {
                if confirmAge { try await session.confirmAge() }
                settings = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
            try Task.checkCancellation()
            let language = settings.language.flatMap { $0.isEmpty || $0 == "system" ? nil : $0 }
            copy = try CopyCatalog(locale: language ?? Locale.preferredLanguages.first ?? "en", pluginJson: nil)
            protection.load(enabled: settings.appLock == true)
            privacy = settings
            await SubscriptionScheduler.shared.schedule(hours: settings.subscriptionHours)
        } catch {
            if !Task.isCancelled {
                if afterRestore { privacy = nil }
                failed = true
            }
        }
    }

    func transition(_ phase: ScenePhase) {
        if phase == .active {
            guard privacy?.appLock == true else { return }
            protection.resume(at: ProcessInfo.processInfo.systemUptime, grace: privacy?.appLockAfter ?? 0)
        } else {
            #if os(macOS)
            if phase == .inactive && authentication != nil { return }
            #else
            if phase != .background { return }
            #endif
            if privacy?.appLock == true { protection.leave(at: ProcessInfo.processInfo.systemUptime) }
            authentication?.invalidate()
            authentication = nil
        }
    }

    func setIncognito(_ enabled: Bool) async {
        guard privacy?.adultConfirmed == true, !locked, !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                if enabled { await PersonalSites.shared.privacy(true) }
                do { try await session.setIncognito(enabled) }
                catch {
                    await PersonalSites.shared.privacy(privacy?.incognito != false)
                    throw error
                }
                await PersonalSites.shared.privacy(enabled)
                privacy = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
        } catch { failed = true }
    }

    func updatePrivacy(_ name: String, enabled: Bool) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            if name == "appLock", enabled, privacy?.appLock != true {
                guard try await authenticateOwner(reason: "验证身份以开启应用锁") else { failed = true; return }
            }
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                try await session.setPrivacyPreference(name, enabled: enabled)
                privacy = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
        } catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
            return
        } catch { failed = true }
    }

    func acceptHome(_ value:LibraryPrivacy) { privacy=value }

    func updatePreference(_ name: String, json: String) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                try await session.setPreference(name, json: json)
                let settings = try await session.privacySettings()
                if name == "language" {
                    let language = settings.language.flatMap { $0.isEmpty || $0 == "system" ? nil : $0 }
                    copy = try CopyCatalog(locale: language ?? Locale.preferredLanguages.first ?? "en", pluginJson: nil)
                }
                privacy = settings
            } catch { await session.close(); throw error }
            await session.close()
        } catch { failed = true }
    }

    func finishOnboarding(categories: Set<String>, secureScreen: Bool, blurCovers: Bool) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                try await session.completeOnboarding(categories: categories.sorted(), secureScreen: secureScreen, blurCovers: blurCovers)
                privacy = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
        } catch { failed = true }
    }
    private func authenticateOwner(reason: String) async throws -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        authentication = context
        defer { if authentication === context { authentication = nil } }
        let accepted = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: tr(reason))
        guard authentication === context, !Task.isCancelled else { throw LAError(.appCancel) }
        return accepted
    }

    func unlockWhenActive() async {
        guard !busy, locked, protection.takeAutomaticPrompt() else { return }
        await unlock()
    }

    func unlock() async {
        guard locked, !busy else { return }
        failed = false
        busy = true
        defer { busy = false }
        do {
            if try await authenticateOwner(reason: "验证身份以解锁 HentaiPark") { protection.authenticated() }
            else { failed = true }
        } catch let error as LAError where error.code == .userCancel || error.code == .systemCancel || error.code == .appCancel {
            return
        } catch { failed = true }
    }
}

@MainActor private struct ProtectedWindow: View {
    @ObservedObject var access: LibraryAccess
    @EnvironmentObject private var downloads: DownloadQueue
    @AppStorage("park.usage.disabled") private var usageDisabled = false
    @State private var windowID = UUID()
    @State private var usageSequence: UInt64 = 0
    private func publishUsage(_ active: Bool, restricted: Bool) {
        usageSequence += 1
        let revision = usageSequence, id = windowID
        Task { await PersonalSites.shared.window(id,revision:revision,active:active,restricted:restricted) }
    }
    @Environment(\.scenePhase) private var phase
    #if os(macOS)
    @EnvironmentObject private var desktop: DesktopActivation
    @State private var mainWindow = false
    private var inactive: Bool { !desktop.active || !mainWindow }
    private let captured = false
    #else
    private var inactive: Bool { phase != .active }
    @State private var captured = true
    @State private var sceneIdentifier: String?
    #endif
    private func tryAutomaticUnlock() {
        guard phase == .active else { return }
        Task { await access.unlockWhenActive() }
    }

    var body: some View {
        Group {
            if let settings = access.privacy {
                if settings.adultConfirmed != true {
                    AppleOnboardingPanel(access: access, confirmingAge: true)
                } else if access.locked {
                    VStack {
                        Text(access.tr("HentaiPark 已锁定"))
                        Button(access.tr(access.failed ? "重试" : "解锁")) { Task { await access.unlock() } }.disabled(access.busy)
                    }
                    .onAppear { tryAutomaticUnlock() }
                    .onChange(of: phase) { _ in tryAutomaticUnlock() }
                    .onChange(of: access.busy) { _ in tryAutomaticUnlock() }
                } else if settings.onboarded != true {
                    let obscured = (inactive || captured) && (settings.secureScreen == true || settings.appLock == true)
                    AppleOnboardingPanel(access: access)
                        .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
                } else {
                    let hide = (inactive && (settings.secureScreen == true || settings.appLock == true))
                        || (captured && (settings.secureScreen == true || settings.appLock == true))
                    let collect = !hide && !inactive && !usageDisabled && settings.incognito == false
                    LibraryWindow(access: access)
                        .environment(\.usageAllowed,collect)
                        .onAppear { publishUsage(collect, restricted:usageDisabled || settings.incognito != false) }
                        .onChange(of:[collect,usageDisabled,settings.incognito != false]) { flags in
                            publishUsage(flags[0],restricted:flags[1] || flags[2])
                        }
                        .onDisappear { publishUsage(false,restricted:false) }
                        .environment(\.blurCovers, settings.blurCovers == true)
                        #if os(iOS)
                        .environment(\.parkAllowsPicture, settings.secureScreen != true && settings.appLock != true)
                        #endif
                        .environment(\.autoTranslateContent, settings.autoTranslateContent == true)
                        .environment(\.dataSavingMode, settings.savingMode)
                        .environment(\.privacyObscured,hide)
                        .opacity(hide ? 0 : 1).accessibilityHidden(hide).allowsHitTesting(!hide)
                }
            } else if access.failed {
                Button(access.tr("重试")) { Task { await access.load() } }
            } else { ProgressView() }
        }
        #if os(macOS)
        .background(DesktopWindowActivity(main: $mainWindow))
        #else
        .environment(\.windowSceneIdentifier, sceneIdentifier)
        .background(ScreenCapture(captured: $captured, sceneIdentifier: $sceneIdentifier)
            .allowsHitTesting(false).accessibilityHidden(true))
        #endif
        .onAppear {
            downloads.updatePrivacy(access.privacy?.incognito != false)
            if access.privacy?.adultConfirmed == true { downloads.attach(windowID) }
            Task { await access.load() }
        }
        .onChange(of: access.privacy?.adultConfirmed) { confirmed in
            if confirmed == true { downloads.attach(windowID) } else { downloads.detach(windowID) }
        }
        .onDisappear { downloads.detach(windowID) }
    }
}

#if os(macOS)
private struct LibraryNavigationKey: FocusedValueKey { typealias Value = (RootID) -> Void }
private extension FocusedValues {
    var navigateLibrary: ((RootID) -> Void)? {
        get { self[LibraryNavigationKey.self] }
        set { self[LibraryNavigationKey.self] = newValue }
    }
}

@MainActor private struct LibraryCommands: Commands {
    @ObservedObject var access: LibraryAccess
    @FocusedValue(\.navigateLibrary) private var navigate
    var body: some Commands {
        CommandMenu(access.tr("书库")) {
            ForEach(Array(RootLayout.standard.roots.enumerated()), id: \.element) { index, root in
                Button(access.tr(root.label.title)) { navigate?(root) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(navigate == nil || access.locked)
            }
        }
    }
}
#else
private struct ScreenCapture: UIViewRepresentable {
    @Binding var captured: Bool
    @Binding var sceneIdentifier: String?
    final class ScreenView: UIView {
        var changed: ((Bool, String?) -> Void)?
        func observeScene() {
            if #available(iOS 17.0, *) {
                registerForTraitChanges([UITraitSceneCaptureState.self]) { (view: ScreenView, _: UITraitCollection) in
                    view.refresh()
                }
            }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: UIScreen.capturedDidChangeNotification, object: nil)
            guard let screen = window?.screen else { return }
            if #unavailable(iOS 17.0) {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: UIScreen.capturedDidChangeNotification, object: screen)
            }
            refresh()
        }
        @objc private func refresh() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let screen = self.window?.screen else { return }
                let scene = self.window?.windowScene?.session.persistentIdentifier
                if #available(iOS 17.0, *) { self.changed?(self.traitCollection.sceneCaptureState != .inactive, scene) }
                else { self.changed?(screen.isCaptured, scene) }
            }
        }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
    func makeUIView(context: Context) -> ScreenView {
        let view = ScreenView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.changed = { captured = $0; sceneIdentifier = $1 }
        view.observeScene()
        return view
    }
    func updateUIView(_ view: ScreenView, context: Context) { view.changed = { captured = $0; sceneIdentifier = $1 } }
}
#endif



@MainActor
private final class LibraryModel: ObservableObject {
    @Published private(set) var gameTransfers = 0
    @Published private(set) var works: [LibraryWork]?
    @Published private(set) var hiddenHistory = Set<LibraryWorkID>()
    @Published private(set) var failed = false
    private(set) var session: ProgressSession?
    private var generation = UUID()

    func refresh() async {
        generation = UUID()
        let current = generation
        failed = false
        do {
            let opened: ProgressSession
            if let session { opened = session }
            else {
                opened = try await ProgressSession.openApplicationLibrary()
                guard generation == current, !Task.isCancelled else { await opened.close(); return }
                session = opened
            }
            let rows = try await opened.libraryWorks()
            let hidden = try await opened.hiddenHistoryIDs(rows)
            let games = try? await opened.gameDownloads()
            if generation == current && !Task.isCancelled {
                gameTransfers = games?.filter(\.active).count ?? 0
                hiddenHistory = hidden; works = rows
            }
        } catch {
            if generation == current && !Task.isCancelled { failed = true }
        }
    }

    func close() {
        generation = UUID()
        let opened = session
        session = nil
        works = nil
        Task { await opened?.close() }
    }
}

private enum LibraryDestination {
    case authorPlaylists, reverseImage
    case tavernHistory(String)
    case sites, manageSites, localTavern, search, subscriptions, updates(Int64?), rankings, recordings, settings, categories
    case site(InstalledSite)
    case preview(InstalledSite, SiteWork)
    case history(HistoryShelf.Scope)
    case domainSearch(String)
    case references(String, [InstalledSite])
    case work(LibraryWork), chapter(ChapterKey)
}

@MainActor private struct LibraryWindow: View {
    @ObservedObject var access: LibraryAccess
    @EnvironmentObject private var downloads: DownloadQueue
    @StateObject private var model = LibraryModel()
    @StateObject private var shelf = ShelfOptions()
    @StateObject private var previews = ParkPreviewStore()
    @StateObject private var downloadSelection = DownloadSelection()
    @State private var pendingDownloadRefresh: Task<Void, Never>?
    @State private var homeRefresh = 0
    @State private var editRequest = 0
    @State private var interactionSources = Set<String>()
    @StateObject private var historyUndo=HistoryUndo()
    @StateObject private var siteDisplayOrder = SiteDisplayOrder()
    @SceneStorage("park.section") private var legacy = -1
    @SceneStorage("park.root.selection.v1") private var sceneRoot = ""
    @AppStorage(RootLayout.key) private var savedLayout = Data()
    @State private var routes = [RootID:LibraryDestination]()
    @State private var anchors = [RootID:NovelReaderAnchor]()
    @State private var panel: NavigationPanel?
    @State private var trail = DirectoryTrail()
    private var directoryRoot: RootID? { trail.current }
    @State private var suspendedMedia = [RootID:ChapterKey]()
    @State private var pagePositions = [RootID: NovelReaderAnchor]()
    @State private var editingLayout = false
    @State private var deferPersonal = false
    private var restricted: Bool { access.privacy?.incognito != false }
    private var layout: RootLayout { RootLayout.read(savedLayout).supportedLayout(RootID.supported) }
    private var roots: [RootID] { layout.visible(privateMode:restricted) }
    private var group: RootID { layout.initial(scene:sceneRoot,legacy:legacy,privateMode:restricted) }
    private var activeRoot: RootID { directoryRoot ?? group }
    private var destination: LibraryDestination? {
        get { routes[activeRoot] }
        nonmutating set {
            let owner = activeRoot
            suspendedMedia[owner] = nil
            anchors[owner] = nil
            pagePositions[owner] = nil
            routes[owner] = newValue
        }
    }
    private func binding(_ root: RootID) -> Binding<LibraryDestination?> {
        Binding(get:{ routes[root] },set:{ routes[root] = $0 })
    }
    private enum NavigationPanel: String, Identifiable {
        case directory, subscriptions
        var id: String { rawValue }
    }
    @State private var retry = 0
    @State private var expandedDownloads = Set<LibraryWorkID>()
    @State private var downloadMode = "list"
    @State private var savingDownloadMode = false
    @State private var downloadModeError = false
    @State private var presentedHistory: HistoryShelf.Scope?
    @State private var historyReader: LibraryDestination?
    @State private var historyNovelAnchor: NovelReaderAnchor?
    @State private var showingComicExports = false
    @State private var scheduledBackupFailed = false
    @Environment(\.sizeCategory) private var textSize
    @Environment(\.scenePhase) private var phase
    #if os(iOS)
    @ObservedObject private var notices = SubscriptionNotifications.shared
    @Environment(\.windowSceneIdentifier) private var sceneIdentifier
    @Environment(\.privacyObscured) private var obscured

    @State private var panelVisible = false
    private struct NoticeTrigger: Equatable {
        let root: RootID
        let subscription: Bool
        let inbox: SubscriptionInbox
        let scene: String?
        let ready: Bool
        let restricted: Bool
    }

    private var noticeTrigger: NoticeTrigger {
        let clear = panel == nil && directoryRoot == nil && !editingLayout && presentedHistory == nil
            && historyReader == nil && !boardOpen && !showingComicExports
        let permitted = RootLayout.permitsNotice(adult:access.privacy?.adultConfirmed == true,
            onboarded:access.privacy?.onboarded == true, locked:access.locked,
            obscured:obscured, privateMode:restricted)
        let subscription: Bool
        if case .subscriptions? = routes[group] { subscription = true } else { subscription = false }
        return NoticeTrigger(root:group, subscription:subscription, inbox:notices.pending, scene:sceneIdentifier,
                             ready:phase == .active && clear && !panelVisible && permitted, restricted:restricted)
    }

    private func openNotification(_ trigger: NoticeTrigger) async {
        guard !trigger.inbox.isEmpty else { return }
        if trigger.restricted { notices.discard(); return }
        guard trigger.ready, !trigger.subscription, let scene = trigger.scene else { return }
        // Allow the previous sheet to finish dismissing. A gate change cancels this task.
        do { try await Task.sleep(nanoseconds:400_000_000) } catch { return }
        guard !Task.isCancelled, trigger == noticeTrigger, notices.take(scene:scene) else { return }
        if layout.noticeTarget(libraryBusy:routes[.library] != nil) == .library {
            choose(.library)
            routes[.library] = .subscriptions
        } else { panel = .subscriptions }
    }
    #else
    @Environment(\.privacyObscured) private var obscured
    #endif

    // A hidden root runs inside the directory sheet. Present its sheets from that host.
    private func secondaryPanels<Content: View>(_ content: Content, inDirectory: Bool) -> some View {
        func scoped<T>(_ source: Binding<T>, idle: T) -> Binding<T> {
            Binding(get: { (panel == .directory) == inDirectory ? source.wrappedValue : idle },
                    set: { if (panel == .directory) == inDirectory { source.wrappedValue = $0 } })
        }
        return content
        #if os(iOS)
        .parkPanel(isPresented:scoped($boardOpen, idle:false)) {
            if let session=model.session,!restricted {
                LocalSiteBoard(session:session,locale:access.locale,tr:access.tr,
                    open:{ site in boardOpen=false; destination = .site(site) },
                    browse:{ boardOpen=false; destination = .sites }).parkSheet()
                    .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
            }
        }
        #endif
        .parkPanel(item: scoped($presentedHistory, idle:nil)) { scope in
            if let session = model.session {
                HistoryShelf(session: session, locale: access.locale, incognito: access.privacy?.incognito == true, tr: access.tr, scope: scope, resume: { work, chapter in
                    historyNovelAnchor = nil
                    historyReader = work.source == "tavern-session" ? .tavernHistory(work.workId) : .chapter(ChapterKey(source:work.source,workId:work.workId,chapterId:chapter))
                })
                    .parkPanel(isPresented: historyReaderPresented) { detail(showBack: true, history: true) }
                    .safeAreaInset(edge:.bottom) { HistoryUndoBar(tr:access.tr) }
            }
        }
        .parkPanel(isPresented: scoped($showingComicExports, idle:false)) {
            if let session = model.session {
                ComicExportShelf(jobs: downloads.exports, session: session, tr: access.tr)
            }
        }
    }

    var body: some View {
        secondaryPanels(columns, inDirectory: false)
        .onAppear { sceneRoot = group.rawValue }
        .onChange(of:savedLayout) { _ in
            if let root=directoryRoot, roots.contains(root) {
                sceneRoot = root.rawValue
                trail = DirectoryTrail()
                panel=nil
            }
            sceneRoot = group.rawValue
            let retained = Set(roots + trail.path)
            routes = routes.filter { retained.contains($0.key) }
            anchors = anchors.filter { retained.contains($0.key) }
            pagePositions = pagePositions.filter { retained.contains($0.key) }
            suspendedMedia = suspendedMedia.filter { retained.contains($0.key) }
        }
        .parkPanel(isPresented:editorPresentation(inDirectory:false)) { layoutEditor }
        .parkPanel(item:$panel,onDismiss:{
            for id in trail.path where !roots.contains(id) { clearTemporary(id) }
            trail = DirectoryTrail()
        }) { item in
            Group {
                if item == .directory { directory }
                else if !restricted, let session=model.session {
                    SubscriptionPage(session:session,locale:access.locale,incognito:false,tr:access.tr,back:{ panel=nil })
                } else { ProgressView() }
            }.opacity(obscured || access.locked ? 0 : 1)
             .accessibilityHidden(obscured || access.locked).allowsHitTesting(!obscured && !access.locked)
        }
        .environmentObject(siteDisplayOrder)
        .safeAreaInset(edge:.bottom) {
            if presentedHistory == nil && !obscured { HistoryUndoBar(tr:access.tr) }
        }
        .environmentObject(previews)
        .environmentObject(historyUndo)
        .onChange(of:phase) { if $0 == .background { historyUndo.commit() } }
        .onDisappear { historyUndo.commit() }
        .onReceive(NotificationCenter.default.publisher(for: .parkPreviewReset)) { _ in
            previews.reset()
            previews.forgetUpdates()
        }
        .onChange(of: access.privacy?.incognito) { _ in
            #if os(iOS)
            notices.discard()
            #endif
            deferPersonal = !restricted && group.personal
            downloads.updatePrivacy(access.privacy?.incognito != false)
            previews.reset(); previews.forgetUpdates(); siteDisplayOrder.clear()
            ParkCoverCache.shared.reset()
            routes.removeAll(); anchors.removeAll(); pagePositions.removeAll(); suspendedMedia.removeAll()
            historyReader=nil; presentedHistory=nil; historyNovelAnchor=nil
            panel=nil; trail=DirectoryTrail(); editingLayout=false; boardOpen=false; showingComicExports=false
            shelf.finishSelection(); downloadSelection.finish()
            shelf.activity=0; shelf.term=""; downloadSelection.query=""
            sceneRoot=group.rawValue
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            previews.reset(); ParkCoverCache.shared.reset()
        }
        #endif
        .onChange(of: access.privacy?.blurCovers) { _ in previews.reset() }
        .onChange(of: access.privacy?.proxy) { _ in previews.reset(); siteDisplayOrder.clear() }
        .onChange(of: access.locale) { _ in previews.reset() }
        .task(id: retry) {
            await model.refresh()
            if let session = model.session { await shelf.refresh(session) }
        }
        .onChange(of: downloads.revision) { _ in
            guard pendingDownloadRefresh == nil else { return }
            pendingDownloadRefresh = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 220_000_000) } catch { return }
                pendingDownloadRefresh = nil
                retry += 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkFavoritesChanged)) { _ in retry += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .parkHistoryChanged)) { _ in retry += 1 }
        .onDisappear { pendingDownloadRefresh?.cancel(); pendingDownloadRefresh = nil; previews.reset(); model.close() }
        #if os(iOS)
        .onPreferenceChange(ParkPanelVisible.self) { panelVisible = $0 }
        .task(id:noticeTrigger) { [noticeTrigger] in await openNotification(noticeTrigger) }
        #endif
        .task(id: phase) {
            guard phase == .active else { return }
            #if os(iOS)
            await SigningStatus.reconcile(title: access.tr("签名到期"))
            #endif
            guard let session = try? await ProgressSession.openApplicationLibrary() else { return }
            #if os(iOS)
            try? await notices.deliver(session)
            #endif
            do {
                try await session.checkScheduledBackup()
                scheduledBackupFailed = false
            } catch {
                if !Task.isCancelled { scheduledBackupFailed = true }
            }
            if let library = InstalledSources.library,
               let check = try? await session.checkFavorites(library, category: nil, force: false),
               (check.chapters ?? 0) > 0 { downloads.didEnqueue() }
            await session.close()
        }
        #if os(macOS)
        .focusedSceneValue(\.navigateLibrary, visit)
        #endif
    }

    private var columns: some View {
        GeometryReader { geometry in
            let fitsColumns = geometry.size.width >= (textSize.isAccessibilityCategory ? 1024 : 740)
            #if os(iOS)
            let wide = UIDevice.current.userInterfaceIdiom == .pad && fitsColumns
            #else
            let wide = fitsColumns
            #endif
            if wide {
                HStack(spacing: 0) {
                    if geometry.size.width >= (textSize.isAccessibilityCategory ? 1280 : 1000) {
                        List {
                            ForEach(roots) { index in
                                Button { choose(index) } label: { rootLabel(index) }
                                    .accessibilityAddTraits(group == index ? [.isSelected] : [])
                            }
                        }.listStyle(.sidebar).frame(width: 180)
                        Divider()
                    }
                    VStack(alignment: .leading) {
                        if geometry.size.width < (textSize.isAccessibilityCategory ? 1280 : 1000) { sectionPicker }
                        section(group)
                    }.frame(minWidth: 420, maxWidth: min(520, geometry.size.width * 0.44))
                    Divider()
                    detail(showBack: true,root:group).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else { compact }
        }
    }

    private func clearTemporary(_ root: RootID) {
        routes[root] = nil
        anchors[root] = nil
        pagePositions[root] = nil
        suspendedMedia[root] = nil
    }

    private func visit(_ root:RootID) {
        guard !access.locked, !obscured, !restricted || !root.personal else { return }
        if roots.contains(root) { panel=nil; choose(root) }
        else {
            let old = trail.path
            trail.visit(root)
            for prior in old where !trail.path.contains(prior) && !roots.contains(prior) { clearTemporary(prior) }
            panel = .directory
        }
    }

    private func choose(_ root: RootID) {
        guard roots.contains(root), !access.locked else { return }
        deferPersonal=false
        if root != group {
            ParkStyle.feedback()
            shelf.finishSelection()
            downloadSelection.finish()
            // Keep only route identity and reader anchors while the media view is unmounted.
            if case .chapter(let key)? = routes[group],
               model.works?.contains(where:{ $0.source == key.source && $0.workId == key.workId &&
                   ($0.media == "video" || $0.media == "voice") }) == true {
                suspendedMedia[group] = key
            }
        }
        sceneRoot = root.rawValue
    }

    private var selection: Binding<RootID> { Binding(get:{group},set:{ choose($0) }) }

    private var downloadCount: Int {
        (model.works ?? []).reduce(model.gameTransfers) { count, item in
            count + (item.downloaded && !item.invalidDownload && (item.downloadStatus == 0 || item.downloadStatus == 1) ? 1 : 0)
        }
    }

    private func rootLabel(_ index: RootID) -> some View {
        Label(access.tr(index.label.title), systemImage: index.label.icon)
    }

    private var sectionPicker: some View {
        Picker(access.tr("书库"), selection: selection) {
            ForEach(roots) { index in Text(access.tr(index.label.title)).tag(index) }
        }.pickerStyle(.segmented).labelsHidden().padding()
    }

    private func pageTitle(_ destination:LibraryDestination?) -> String {
        switch destination {
        case .reverseImage: return access.tr("图片反搜")
        case .authorPlaylists: return access.tr("播放列表")
        case .tavernHistory: return access.tr("会话")
        case .settings: return access.tr("应用设置")
        case .sites: return access.tr("全部站点")
        case .history: return access.tr("浏览历史")
        case .site(let site), .preview(let site, _): return site.name ?? site.key
        case .work(let work): return work.title
        case .search, .domainSearch: return access.tr("搜索")
        case .references: return access.tr("搜索作品资料")
        case .rankings: return access.tr("作品排行")
        case .subscriptions: return access.tr("订阅")
        case .updates: return access.tr("书库更新")
        case .categories: return access.tr("管理分类")
        case .manageSites: return access.tr("站点管理")
        case .localTavern: return access.tr("角色卡与世界书")
        case .recordings: return access.tr("录制分卷")
        case .chapter(let key): return model.works?.first { $0.source == key.source && $0.workId == key.workId }?.title ?? ""
        case nil: return ""
        }
    }

    private var tabContent: some View {
        TabView(selection:selection) {
            ForEach(roots) { root in
                stack(root)
                    .tabItem { rootLabel(root) }
                    .badge(root == .downloads ? downloadCount : 0)
                    .tag(root)
            }
        }.id(restricted)
    }

    @ViewBuilder private var compact: some View {
        #if os(iOS)
        tabContent
        #else
        if destination != nil { detail(showBack:true) }
        else { VStack(alignment:.leading) { sectionPicker; section(group) } }
        #endif
    }

    @ViewBuilder private func stack(_ root:RootID) -> some View {
        // Read state while building each tab. A closure-only read in the binding
        // can leave an existing NavigationStack unaware of a route insertion.
        let current = routes[root]
        let presented = Binding(get:{ current != nil },set:{ if !$0 { pop(root) } })
        #if os(iOS)
        if #available(iOS 16, *) {
            NavigationStack {
                section(root)
                    .toolbar(.hidden,for:.navigationBar)
                    .navigationDestination(isPresented:presented) {
                        if case .chapter(let key)? = routes[root] {
                            let video = model.works?.contains { $0.source==key.source && $0.workId==key.workId && $0.media=="video" } == true
                            detail(showBack:video,root:root)
                                .navigationTitle(pageTitle(current))
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar(video ? .hidden : .visible,for:.navigationBar)
                                .toolbar(.hidden,for:.tabBar)
                        } else {
                            detail(showBack:true,root:root)
                                .environment(\.parkStack,true)
                                .navigationTitle(pageTitle(current))
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar(.visible,for:.navigationBar)
                        }
                    }
            }
        } else {
            NavigationView {
                ZStack {
                    NavigationLink(isActive:presented) {
                        if case .chapter? = routes[root] { detail(showBack:false,root:root) }
                        else { detail(showBack:true,root:root).navigationBarHidden(true) }
                    } label: { EmptyView() }.accessibilityHidden(true)
                    section(root)
                }.navigationBarHidden(true)
            }.navigationViewStyle(.stack)
        }
        #else
        if presented.wrappedValue { detail(showBack:true,root:root) } else { section(root) }
        #endif
    }

    @State private var boardOpen = false
    private var showBoard: (() -> Void)? {
        #if os(iOS)
        if access.privacy?.incognito == false { return { boardOpen = true } }
        #endif
        return nil
    }
    @AppStorage("park.blocks") private var blocks = HomeBlocks.original
    @AppStorage("park.hiddenBlocks") private var hiddenBlocks = ""
    private var moreButton: some View {
        Button { panel = .directory } label: {
            Image(systemName:"ellipsis.circle").font(.title3).frame(width:44,height:44)
        }.buttonStyle(.borderless).accessibilityLabel(access.tr("全部功能"))
            .accessibilityIdentifier("root-more")
    }

    private func heading(_ root:RootID) -> some View {
        HStack {
            Text(access.tr(root.label.title)).parkHeading()
            Spacer()
            if directoryRoot == nil { moreButton }
        }.parkHideSeparator()
    }

    private var availableRoots: [RootID] {
        layout.directory(privateMode:restricted).filter { root in
            #if os(macOS)
            if root == .siteRank || root == .browser { return false }
            #endif
            return true
        }
    }

    private func editorPresentation(inDirectory:Bool) -> Binding<Bool> {
        Binding(get:{ editingLayout && (panel == .directory) == inDirectory },set:{ value in
            if (panel == .directory) == inDirectory { editingLayout=value }
        })
    }

    private var layoutEditor:some View {
        RootLayoutEditor(layout:layout,tr:access.tr,close:{ editingLayout=false })
            .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
    }

    private var layoutButton: some View {
        ParkLink(title:access.tr("底部导航"),symbol:"rectangle.bottomthird.inset.filled",tone:.indigo) {
            editingLayout=true
        }.accessibilityIdentifier("root-editor")
    }

    private func directoryGroup(_ ids:[RootID], tone:Color) -> some View {
        Section {
            ForEach(ids.filter { availableRoots.contains($0) }) { root in
                ParkLink(title:access.tr(root.label.title),symbol:root.label.icon,tone:tone) { visit(root) }
            }
        }
    }

    @ViewBuilder private var directory: some View {
        VStack(spacing:0) {
            ParkSheetTitle(title:access.tr("全部功能"),closeLabel:access.tr("完成")) { panel=nil }
                .padding(.horizontal)
            if let root=directoryRoot {
                Button {
                    if let prior = trail.back(), !roots.contains(prior) { clearTemporary(prior) }
                } label: {
                    Label(access.tr("返回"),systemImage:"chevron.backward")
                }.buttonStyle(ParkActionStyle(kind:.quiet)).frame(maxWidth:.infinity,alignment:.leading)
                secondaryPanels(stack(root), inDirectory: true).id(root)
            } else {
                List {
                    Section {
                        layoutButton
                        ParkLink(title:access.tr("应用设置"),symbol:"gearshape.fill",tone:.gray) {
                            panel=nil; destination = .settings
                        }
                    }
                    directoryGroup([.home,.discover,.search,.sites,.charts,.siteRank,.browser], tone:.blue)
                    directoryGroup([.library,.downloads,.later,.history,.me], tone:.teal)
                }.parkList()
            }
        }.parkSheet().parkPanel(isPresented:editorPresentation(inDirectory:true)) { layoutEditor }
    }

    @ViewBuilder private func alternate(_ root:RootID, session:ProgressSession) -> some View {
        VStack(spacing:0) {
            heading(root).padding(.horizontal)
            switch root {
            case .search:
                AggregateSearchPage(session:session,locale:access.locale,incognito:restricted,tr:access.tr,back:{},embedded:true)
            case .sites:
                SourceDirectory(session:session,locale:access.locale,incognito:restricted,tr:access.tr,close:{})
            case .charts:
                ChartPage(session:session,locale:access.locale,incognito:restricted,tr:access.tr,back:{})
            case .later:
                if !restricted { List { LaterShelf(session:session,locale:access.locale,tr:access.tr) }.parkList() }
            case .history:
                if !restricted { HistoryShelf(session:session,locale:access.locale,incognito:false,tr:access.tr,resume:open) }
            #if os(iOS)
            case .siteRank:
                if !restricted {
                    LocalSiteBoard(session:session,locale:access.locale,tr:access.tr,
                                   open:{ destination = .site($0) },browse:{ destination = .sites },embedded:true)
                }
            case .browser:
                CustomSiteList(incognito:restricted,tr:access.tr,embedded:true)
            #endif
            default: EmptyView()
            }
        }.environment(\.parkRootHeading,access.tr(root.label.title))
    }

    @ViewBuilder private func section(_ index: RootID) -> some View {
        if index.personal && (restricted || deferPersonal) {
            VStack {
                heading(index).padding(.horizontal)
                if !restricted { Button(access.tr("继续")) { deferPersonal=false } }
            }
        } else if index == .me {
            List {
                heading(index)
                Section {
                    if access.privacy?.incognito == false {
                        ParkLink(title:access.tr("浏览历史"),symbol:"clock.fill",tone:.orange) { openHistory(.all) }
                        ParkLink(title:access.tr("订阅更新"),symbol:"bell.fill",tone:.pink) { destination = .subscriptions }
                    }
                    ParkLink(title: access.tr("角色卡与世界书"), symbol: "books.vertical.fill", tone: .indigo) { destination = .localTavern }
                }
                Section(header:Text(access.tr("站点"))) {
                    ParkLink(title:access.tr("全部站点"),symbol:"globe",tone:.blue) { destination = .sites }
                    ParkLink(title: access.tr("站点管理"), symbol: "slider.horizontal.3", tone: .teal) { destination = .manageSites }
                }
                Section(header:Text(access.tr("应用设置"))) {
                    #if os(iOS)
                    layoutButton
                    #endif
                    HStack {
                        Text(access.tr("首页布局"))
                        Spacer()
                        HomeBlocks(order:$blocks,hidden:$hiddenBlocks,session:model.session,access:access,refresh:$homeRefresh,works:model.works ?? [],privateMode:access.privacy?.incognito != false,tr:access.tr)
                    }
                    ParkLink(title: access.tr("应用设置"), symbol: "gearshape.fill", tone: .gray) { destination = .settings }
                }
                Section(header:Text(access.tr("隐私与安全"))) {
                Toggle(access.tr("无痕模式"), isOn: Binding(get: { access.privacy?.incognito == true }, set: { enabled in
                    Task { await access.setIncognito(enabled) }
                })).disabled(access.busy)
                if access.failed { Text(access.tr("保存失败，请重试")) }
                }
                #if os(iOS)
                Section(header:Text(access.tr("关于"))) {
                    DisclosureGroup(access.tr("关于")) { SigningStatus(tr:access.tr) }
                    ParkDiagnostics(tr: access.tr, queue: downloads, order: siteDisplayOrder)
                }
                #endif
            }.parkList()
        } else if model.failed && model.works == nil {
            heading(index).padding(.horizontal)
            ParkEmptyState(icon:"exclamationmark.triangle",title:access.tr("加载失败"),actionTitle:access.tr("重试"),action:{ retry += 1 })
        } else if !RootLayout.standard.roots.contains(index), let session=model.session {
            alternate(index,session:session)
        } else if let rows = model.works {
            let home = index == .discover ? ["f"] : HomePolicy.visible(blocks,hidden:hiddenBlocks,personal:access.privacy?.incognito == false)
            let filtered = index == .library ? shelf.rows(rows) : index == .downloads ? downloadSelection.rows(rows) : rows.filter { $0.historyMs != nil && !model.hiddenHistory.contains($0.libraryID) && !historyUndo.hides($0) }
            let damaged = index == .downloads && !downloadSelection.offlineOnly && (downloadSelection.status == nil || downloadSelection.status == 4)
                ? rows.filter { $0.invalidDownload && downloadSelection.matches($0) && downloadSelection.matchesKind($0) } : []
            List {
                if index == .home {
                    HStack {
                        Text(access.tr(index.label.title)).parkHeading()
                        Spacer()
                        HomeBlocks(order:$blocks,hidden:$hiddenBlocks,session:model.session,access:access,refresh:$homeRefresh,works:rows,privateMode:access.privacy?.incognito != false,tr:access.tr,editRequest:editRequest)
                        if directoryRoot == nil { moreButton }
                    }.parkHideSeparator()
                } else { heading(index) }
                if model.failed {
                    Button { retry += 1 } label: {
                        Label(access.tr("加载失败")+" · "+access.tr("重试"),systemImage:"arrow.clockwise")
                    }.buttonStyle(ParkActionStyle(kind:.secondary))
                }
                if index == .discover {
                    ParkLink(title:access.tr("搜索"),symbol:"magnifyingglass",tone:.blue) { destination = .search }
                    ParkLink(title:access.tr("全部站点"),symbol:"globe",tone:.teal) { destination = .sites }
                    ParkLink(title:access.tr("作品排行"),symbol:"chart.bar.fill",tone:.orange) { destination = .rankings }
                    if let showBoard { ParkLink(title:access.tr("网站排行"),symbol:"globe",tone:.indigo,action:showBoard) }
                }
                if index == .downloads {
                    if let session = model.session {
                        Picker(access.tr("下载"), selection: Binding(get: { downloadMode }, set: { mode in
                            guard !savingDownloadMode, mode != downloadMode else { return }
                            savingDownloadMode = true
                            Task {
                                defer { savingDownloadMode = false }
                                do { try await session.setDownloadDisplayMode(mode); downloadMode = mode; downloadModeError = false }
                                catch { downloadModeError = true }
                            }
                        })) {
                            Text(access.tr("列表")).tag("list")
                            Text(access.tr("网格")).tag("grid")
                        }.pickerStyle(.segmented).disabled(savingDownloadMode)
                         .task(id: retry) {
                             do { let mode = try await session.downloadDisplayMode(); try Task.checkCancellation(); if !savingDownloadMode { downloadMode = mode; downloadModeError = false } }
                             catch is CancellationError { } catch { downloadModeError = true }
                         }
                        if downloadModeError { Button(access.tr("重试")) { retry += 1 } }
                        DownloadControls(selection: downloadSelection, works: filtered, allWorks: rows,
                                         untypedSources: Set(rows.filter { $0.downloaded && !$0.invalidDownload && $0.itemKind == nil }.map(\.source)),
                                         session: session, tr: access.tr, showExports: { showingComicExports = true },
                                         manageCategories: { destination = .categories })
                        ParkLink(title: access.tr("录制分卷"), symbol: "waveform", tone: .teal) { destination = .recordings }

                        ForEach(damaged, id: \.libraryID) { work in
                            InvalidDownloadRow(work: work, session: session, tr: access.tr)
                        }
                    }
                }
                if index == .downloads && downloads.failed {
                    Text(access.tr("下载失败"))
                    Button(access.tr("重试")) { downloads.refresh(); retry += 1 }
                }
                if index == .home && !home.contains("d") {
                    Button { destination = .search } label: { Label(access.tr("搜索"),systemImage:"magnifyingglass") }
                    if home.isEmpty {
                        Text(access.tr("暂无内容")+" · "+access.tr("首页布局"))
                    }
                }
                ForEach(index == .home || index == .discover ? home : ["h"], id: \.self) { block in
                if index == .home && block == "l" {
                    if let session = model.session, access.privacy?.incognito == false {
                        LaterShelf(session:session,locale:access.locale,tr:access.tr)
                    }
                }
                if block == "u",access.privacy?.incognito == false,let session=model.session {
                    FrequentSites(session:session,tr:access.tr,edit:{ editRequest += 1 }) { destination = .site($0) }
                }
                if block == "r",access.privacy?.incognito == false, let session=model.session {
                    RecentSites(session:session,tr:access.tr) { destination = .site($0) }
                }
                if block == "d" {
                    DiscoveryActions(tr: access.tr, search: { destination = .search },
                        history: restricted ? nil : { openHistory(.all) }, charts: { destination = .rankings }, board: showBoard,
                        sites: { destination = .sites }, subscriptions: { destination = .subscriptions })
                    ParkLink(title: access.tr("图片反搜"), symbol: "photo", tone: .indigo) { destination = .reverseImage }
                    ParkLink(title: access.tr("播放列表"), symbol: "music.note.list", tone: .pink) { destination = .authorPlaylists }
                }
                if index == .library {
                    DisclosureGroup(access.tr("更多")) {
                        if !restricted {
                            Button(access.tr("浏览历史")) { openHistory(.all) }
                            Button(access.tr("稍后看")) { visit(.later) }
                            Button(access.tr("继续看")) { openHistory(.all) }
                            Button(access.tr("已关注作者")) { destination = .search }
                        }
                        Button(access.tr("下载")) { visit(.downloads) }
                    }
                    ParkLink(title: access.tr("书库更新"), symbol: "books.vertical.fill", tone: .indigo) { destination = .updates(shelf.category) }
                    ParkLink(title: access.tr("订阅更新"), symbol: "bell.fill", tone: .pink) { destination = .subscriptions }
                    if let session = model.session {
                        ShelfControls(options: shelf, session: session, visible: filtered,
                            sources: Array(Set(rows.filter(\.favorite).map(\.source))).sorted(),
                            incognito: access.privacy?.incognito == true, tr: access.tr, manageCategories: { destination = .categories })
                    }
                }
                if block == "h" {
                Section(header: Group {
                    if index == .home {
                        Text(access.tr("继续看")).onLongPressGesture { editRequest += 1 }
                    }
                }) {
                    if index == .downloads, let session=model.session {
                        GameQueueRows(session:session,media:downloadSelection.kind,status:downloadSelection.status,offlineOnly:downloadSelection.offlineOnly,
                                      query:downloadSelection.query,bySize:downloadSelection.bySize,
                                      showEmpty:filtered.isEmpty && damaged.isEmpty,tr:access.tr)
                    } else if filtered.isEmpty && damaged.isEmpty {
                        if index == .library {
                            ParkEmpty(title:access.tr(!shelf.term.isEmpty || rows.contains(where: \.favorite) ? "没有匹配的记录" : "还没有收藏"),symbol:"books.vertical")
                        } else if index == .home {
                            Text(access.tr("没有继续阅读的作品")).font(.subheadline).foregroundColor(.secondary)
                        } else { ParkEmpty(title:access.tr("没有下载任务"),symbol:"arrow.down.circle") }
                    }
                    if index == .library, !filtered.isEmpty, let session = model.session {
                        ShelfWorkGrid(options: shelf, works: filtered, session: session, tr: access.tr,
                            details: showDetails, open: open)
                    } else {
                        ForEach(filtered, id: \.libraryID) { work in
                            VStack(alignment: .leading, spacing: 8) {
                                if index == .downloads, downloadSelection.selecting {
                                    let selected = downloadSelection.selected.contains(work.libraryID)
                                    Button {
                                        if selected { downloadSelection.selected.remove(work.libraryID) }
                                        else { downloadSelection.selected.insert(work.libraryID) }
                                    } label: {
                                        Label(work.title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }
                                    .accessibilityLabel(Text(work.title))
                                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                                } else if index == .home, let chapter = work.historyChapter,
                                   ["comic","novel","video","voice","bundle"].contains(work.media), work.contentDomain != "live" {
                                    Button { open(work, chapter) } label: {
                                        ResumeTile(work: work, featured: filtered.first?.libraryID == work.libraryID)
                                    }.buttonStyle(.plain)
                                } else if work.downloaded, !work.invalidDownload, !work.chapters.isEmpty,
                                          ["comic","video","novel","bundle"].contains(work.media) {
                                    let expanded = expandedDownloads.contains(work.libraryID)
                                    Button {
                                        if expanded { expandedDownloads.remove(work.libraryID) }
                                        else { expandedDownloads.insert(work.libraryID) }
                                    } label: {
                                        HStack {
                                            DownloadSummary(work: work, tr: access.tr)
                                            Spacer()
                                            Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                                                .accessibilityHidden(true)
                                        }.contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(Text(work.title))
                                    .accessibilityHint(Text(access.tr(expanded ? "收起" : "展开")))
                                    if expanded {
                                        ForEach(work.chapters, id: \.id) { chapter in
                                            Button(chapter.title) { open(work, chapter.id) }
                                                .buttonStyle(.borderless)
                                        }
                                        if index == .downloads, work.media == "comic", let session = model.session {
                                            ComicExportActions(jobs: downloads.exports, work: work, session: session, tr: access.tr)
                                        }
                                    }
                                } else if index != .downloads {
                                    Button(work.title) { destination = .work(work) }
                                } else { DownloadSummary(work: work, tr: access.tr) }

                                if index == .downloads, downloadSelection.bySize, let bytes = downloadSelection.sizes[work.libraryID] {
                                    Text(ByteCountFormatter.string(fromByteCount:Int64(clamping:bytes),countStyle:.file))
                                        .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                                }
                                if index == .downloads, !downloadSelection.selecting, work.downloaded, !work.invalidDownload,
                                   let session = model.session {
                                    if work.source != "local" && work.pendingDeletion == nil {
                                        WorkDownloadProgress(work: work, session: session, tr: access.tr)
                                        #if os(iOS)
                                        if work.downloadStatus == 4 {
                                            ResourceWebSearch(keyword:work.title,incognito:access.privacy?.incognito != false,tr:access.tr)
                                        }
                                        #endif
                                    }
                                    DownloadRemovalMenu(work: work, session: session, tr: access.tr)
                                }
                                if index == .downloads, !downloadSelection.selecting, work.source != "local", work.media != "bundle" {
                                    Button(access.tr("作品详情")) { destination = .work(work) }
                                        .buttonStyle(.borderless)
                                }
                                if index == .downloads, !downloadSelection.selecting, work.downloaded, !work.invalidDownload,
                                   work.pendingDeletion == nil, let session = model.session {
                                    DownloadCategoryButton(work: work, session: session, tr: access.tr)
                                }
                                if index == .downloads, !downloadSelection.selecting, let state = work.downloadStatus, state != 3,
                                   !work.invalidDownload, work.pendingDeletion == nil, let session = model.session {
                                    let resume = state == 2 || state == 4
                                    HStack {
                                        Spacer()
                                        Button(access.tr(resume ? (state == 4 ? "重试" : "继续") : "暂停")) {
                                            Task { await downloads.toggle(work, resume: resume, fallback: session) }
                                        }.buttonStyle(.borderless)
                                         .accessibilityHint(Text(work.title))
                                         .accessibilityIdentifier("download-toggle:" + work.source + ":" + work.workId)
                                    }
                                }
                            }.accessibilityElement(children: .contain)
                             .modifier(DownloadRowSelectionMenu(enabled: index == .downloads && work.downloaded && !work.invalidDownload,
                                                                work: work, selection: downloadSelection, tr: access.tr))
                             .modifier(HistoryRowMenu(enabled: index == .home, work: work, session: model.session,
                                                      offersInteractions: interactionSources.contains(work.source),
                                                      tr: access.tr, detail: { destination = .work(work) }))
                        }
                    }
                }
                }
                if block == "f", let session = model.session, let library = InstalledSources.library {
                    HomeSiteGroups(session: session, library: library, interests: access.privacy?.homeCategories ?? [],
                        locale: access.locale, incognito: access.privacy?.incognito == true, revision: homeRefresh, tr: access.tr,
                        history: { openHistory(.domain($0)) }, search: { destination = .domainSearch($0) },
                        references: { destination = .references($0, $1) },
                        preview: { destination = .preview($0, $1) },
                        capabilities: { interactionSources = Set($0.filter(\.interaction).map(\.key)) }) { destination = .site($0) }
                }
                }
            }.parkList().parkDismissKeyboard().modifier(HomeRefresh(enabled: index == .home || index == .discover, refresh: { homeRefresh += 1 }))
        } else {
            heading(index).padding(.horizontal)
            ParkPlaceholder(label:access.tr("加载中…")).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func detail(showBack: Bool, history: Bool = false, root:RootID? = nil) -> some View {
        let owner = root ?? activeRoot
        let route = history ? $historyReader : binding(owner)
        let back: () -> Void = history ? { historyReader = nil; historyNovelAnchor = nil; retry += 1 } : { pop(owner) }
        let anchor = history ? $historyNovelAnchor : Binding<NovelReaderAnchor?>(get:{anchors[owner]},set:{ value in
            if case .chapter(let current)? = routes[owner], value == nil || current == value?.key {
                anchors[owner] = value
            }
        })
        if case .history(let scope)? = route.wrappedValue, let session = model.session {
            HistoryShelf(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                         tr: access.tr, scope: scope, resume: open)
        } else if case .categories? = route.wrappedValue, let session = model.session {
            ShelfCategoryManager(session: session, tr: access.tr, back: back)
        } else if case .updates(let scope)? = route.wrappedValue, let session = model.session {
            FavoriteUpdatesPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                                tr: access.tr, back: back, category: scope).id(scope)
        } else if case .subscriptions? = route.wrappedValue, let session = model.session {
            #if os(iOS)
            let trigger = noticeTrigger
            SubscriptionPage(session:session, locale:access.locale, incognito:restricted, tr:access.tr, back:back,
                notice:trigger.ready && trigger.root == owner && trigger.subscription ? trigger.inbox : nil,
                consumeNotice:{
                    guard let scene = trigger.scene, trigger == noticeTrigger else { return false }
                    return notices.take(scene:scene)
                })
            #else
            SubscriptionPage(session:session, locale:access.locale, incognito:restricted, tr:access.tr, back:back)
            #endif
        } else if case .rankings? = route.wrappedValue, let session = model.session {
            ChartPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .domainSearch(let domain)? = route.wrappedValue, let session = model.session {
            AggregateSearchPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                                tr: access.tr, back: back, category: domain)
        } else if case .search? = route.wrappedValue, let session = model.session {
            AggregateSearchPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                                tr: access.tr, back: back)
        } else if case .reverseImage? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            ReverseImagePage(session: session, library: library, locale: access.locale,
                             incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .authorPlaylists? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            SavedAuthorVideoLists(session: session, library: library, incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .recordings? = route.wrappedValue, let session = model.session {
            BroadcastRecordings(session: session, tr: access.tr, back: back)
        } else if case .localTavern? = route.wrappedValue, let session = model.session {
            TavernLibraryPage(session: session, incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .settings? = route.wrappedValue {
            AppleSettingsPanel(access: access, session: model.session, scheduledBackupFailed: scheduledBackupFailed, back: back)
        } else if case .references(let domain, let sources)? = route.wrappedValue, let session = model.session,
                  let library = InstalledSources.library {
            ReferenceDirectory(session: session, library: library, domain: domain, sites: sources, locale: access.locale,
                incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .sites? = route.wrappedValue, let session = model.session {
            SourceDirectory(session:session, locale:access.locale, incognito:access.privacy?.incognito==true, tr:access.tr, close:back)
        } else if case .manageSites? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            SiteOrderView(session: session, library: library, locale: access.locale, tr: access.tr, back: back)
        } else if case .preview(let site, let preview)? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            SiteDetails(session: session, library: library, site: site, workId: preview.id, preview: preview,
                        locale: access.locale, incognito: access.privacy?.incognito == true, tr: access.tr, close: back)
                .id(site.key + ":" + preview.id)
        } else if case .site(let site)? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            SourceResults(session: session, library: library, site: site, locale: access.locale,
                incognito: access.privacy?.incognito == true, tr: access.tr, close: back).id(site.id)
        } else if case .tavernHistory(let sessionID)? = route.wrappedValue,let session=model.session{
            TavernSessionsPage(session:session,incognito:access.privacy?.incognito==true,tr:access.tr,close:back,initialSessionID:sessionID).id(sessionID)
        } else if case .work(let onlineWork)? = route.wrappedValue, let session = model.session {
            StoredSiteDetails(session:session,source:onlineWork.source,workId:onlineWork.workId,title:onlineWork.title,locale:access.locale,incognito:access.privacy?.incognito==true,tr:access.tr,back:back).id(onlineWork)
        } else if case .chapter(let key)? = route.wrappedValue, let session = model.session, let work = model.works?.first(where: {
            $0.source == key.source && $0.workId == key.workId
        }) {
            let offline = work.media != "voice" && !work.invalidDownload && work.chapters.contains { $0.id == key.chapterId } && work.downloaded
            let online = offline ? nil : InstalledSources.library
            if !history && owner != activeRoot {
                Color.clear
            } else if !history && suspendedMedia[owner] == key && (work.media == "voice" || work.media == "video") {
                VStack(spacing: ParkGap.l) {
                    Text(work.title).font(.headline).multilineTextAlignment(.center)
                    Button(access.tr("继续")) { suspendedMedia[owner] = nil }
                        .buttonStyle(ParkActionStyle(kind:.primary))
                    Button(access.tr("返回"),action:back).buttonStyle(ParkActionStyle(kind:.quiet))
                }.padding()
            } else if work.media == "bundle" {
                BundleReaderPage(session: session, work: work, chapter: key.chapterId, incognito: access.privacy?.incognito == true,
                    tr: access.tr, back: back).id(key)
            } else if !offline && online==nil {
                Text(access.tr("站点加载失败，请重试"))
            } else if work.media == "novel" {
                NovelReader(session: session, key: key, work: work, incognito: access.privacy?.incognito == true,
                             locale: access.locale, showBack: showBack, tr: access.tr, back: back, library:online,
                             changeChapter: { route.wrappedValue = .chapter($0) }, navigationAnchor: anchor, retainPosition: !history).id(key)
            } else if work.media == "voice", let online {
                StoredVoiceReader(session: session, library: online, key: key,
                    title: work.chapters.first { $0.id == key.chapterId }?.title ?? work.title, workTitle:work.title,
                    incognito: access.privacy?.incognito == true, showBack: showBack,
                    tr: access.tr, back: back).id(key)
            } else if work.media == "video" {
                MovieReader(key: key, title: work.chapters.first(where: { $0.id == key.chapterId })?.title ?? work.title,
                             incognito: access.privacy?.incognito == true, showBack: showBack, tr: access.tr, back: back, library:online,
                             immersive: showBack, episodes: work.chapters, selectEpisode: { route.wrappedValue = .chapter($0) }).id(key)
            } else {
                PageReader(incognito:access.privacy?.incognito==true,tr:access.tr,session:session,key:key,work:work,showBack:showBack,back:back,library:online,
                    restoredPage: !history && pagePositions[owner]?.key == key ? pagePositions[owner].map { Int($0.offset) } : nil,
                    changeChapter: { next in
                        pagePositions[owner] = nil
                        route.wrappedValue = .chapter(next)
                    },
                    rememberPage: { index in
                        if !history, case .chapter(let current)? = routes[owner], current == key {
                            pagePositions[owner] = NovelReaderAnchor(key:key,offset:index,restoring:true)
                        }
                    }).id(key)
            }
        } else { Text(access.tr("选择作品")).foregroundColor(.secondary) }
    }

    private var historyReaderPresented:Binding<Bool> {
        Binding(get:{historyReader != nil},set:{shown in if !shown{historyReader=nil;historyNovelAnchor=nil}})
    }
    private func openHistory(_ scope: HistoryShelf.Scope) {
        guard !restricted else { return }
        #if os(iOS)
        if #available(iOS 16, *), UIDevice.current.userInterfaceIdiom == .phone {
            destination = .history(scope)
            return
        }
        #endif
        presentedHistory = scope
    }

    private func pop(_ root:RootID) {
        guard let current=routes.removeValue(forKey:root) else { return }
        anchors[root]=nil; pagePositions[root]=nil; suspendedMedia[root] = nil
        switch current {
        case .settings, .categories, .manageSites, .chapter, .work, .tavernHistory, .updates, .recordings, .localTavern:
            retry += 1
        default: break // Favorites, history and downloads publish their own changes.
        }
    }

    private func showDetails(_ work:LibraryWork){
        destination = work.source=="tavern-session" ? .tavernHistory(work.workId):.work(work)
    }
    private func open(_ work: LibraryWork, _ chapter: String) {
        if work.source=="tavern-session"{destination = .tavernHistory(work.workId);return}
        destination = .chapter(ChapterKey(source: work.source, workId: work.workId, chapterId: chapter))
    }
}

#if os(iOS)
@MainActor private struct ReaderHardwareKeys: UIViewRepresentable {
    let rtl: Bool
    let vertical: Bool
    let showsPageButtons: Bool
    let canAdvance: (Int32) -> Bool
    let advance: (Int32) -> Void

    func makeUIView(context: Context) -> Target { Target() }

    func updateUIView(_ target: Target, context: Context) {
        let horizontal: Int32 = rtl ? 1 : -1
        var steps = [UIKeyCommand.inputLeftArrow: horizontal, UIKeyCommand.inputRightArrow: -horizontal]
        if !showsPageButtons {
            steps[UIKeyCommand.inputPageUp] = -1
            steps[UIKeyCommand.inputPageDown] = 1
        }
        if vertical {
            steps[UIKeyCommand.inputUpArrow] = -1
            steps[UIKeyCommand.inputDownArrow] = 1
        }
        target.advance = advance
        target.updateCommands(steps.filter { canAdvance($0.value) })
    }

    static func dismantleUIView(_ target: Target, coordinator: ()) { target.detach() }

    final class Target: UIView {
        private var steps: [String: Int32] = [:]
        private weak var owner: UIViewController?
        private var commands: [UIKeyCommand] = []
        private let identifier = UUID().uuidString
        var advance: ((Int32) -> Void)?
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        func updateCommands(_ values: [String: Int32]) {
            guard values != steps || owner == nil else { return }
            steps = values
            install()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            install()
        }

        private func install() {
            detach()
            guard let window, !steps.isEmpty else { return }
            var responder = next
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let controller = responder as? UIViewController else { return }
            owner = controller
            NotificationCenter.default.addObserver(self, selector: #selector(turn(_:)),
                                                  name: .parkReaderHardwareKey, object: window)
            for key in steps.keys.sorted() {
                let command = UIKeyCommand(title: "", action: #selector(UIWindow.parkReaderTurn(_:)),
                                           input: key, modifierFlags: [], propertyList: identifier)
                command.wantsPriorityOverSystemBehavior = true
                command.allowsAutomaticMirroring = false
                controller.addKeyCommand(command)
                commands.append(command)
            }
        }

        func detach() {
            NotificationCenter.default.removeObserver(self, name: .parkReaderHardwareKey, object: nil)
            for command in commands { owner?.removeKeyCommand(command) }
            commands.removeAll()
            owner = nil
        }

        @objc private func turn(_ event: Notification) {
            guard window?.isKeyWindow == true, owner?.presentedViewController == nil,
                  let command = event.userInfo?["command"] as? UIKeyCommand,
                  command.propertyList as? String == identifier, let input = command.input,
                  let delta = steps[input] else { return }
            advance?(delta)
        }
    }
}

private extension Notification.Name {
    static let parkReaderHardwareKey = Notification.Name("park.reader.hardwareKey")
}

private extension UIWindow {
    @objc func parkReaderTurn(_ command: UIKeyCommand) {
        NotificationCenter.default.post(name: .parkReaderHardwareKey, object: self, userInfo: ["command": command])
    }
}
#endif

@MainActor struct PageReader: View {
    let incognito:Bool
    let tr:(String)->String
    let session: ProgressSession
    let key: ChapterKey
    let work: LibraryWork
    let showBack: Bool
    let back: () -> Void
    var library:SourceLibrary? = nil
    var initialPage: Int? = nil
    var restoredPage: Int? = nil
    var changeChapter: ((ChapterKey) -> Void)?
    var rememberPage: ((Int32) -> Void)? = nil
    @State private var images: ChapterImages?
    @State private var image: CGImage?
    @State private var current: Int32 = 0
    @State private var count: Int32 = 0
    @State private var sliderPage: Double?
    @State private var requested: Int32?
    @State private var retry = 0
    @State private var busy = true
    @State private var failed = false

    private struct VisibleRead { let token:UUID;let turn:PageTurn }
    @State private var visibleRead:VisibleRead?
    @State private var prefetch:Task<Void,Never>?
    @State private var appearance: ComicAppearance?
    @State private var showAppearance = false
    @State private var chapterPicker = false
    @State private var readerFilter = ""
    @State private var orientationBeforeAppearance: String?
    @State private var controlsVisible = true
    @StateObject private var display = ReaderDisplayActivity()
    #if os(iOS)
    @State private var orientationDenied = false
    #endif
    @Environment(\.scenePhase) private var phase
    @Environment(\.privacyObscured) private var obscured
    @State private var readingSettings: ComicReadingSettings?
    @State private var savingMode = false
    @State private var modeError = false
    @State private var settingsRevision = 0
    @State private var scrollTarget: Int32?
    @State private var pageAspects = [Double]()
    @State private var landscape = false
    @State private var trailingHalf = false
    @State private var zoomAnchor: UnitPoint?
    private struct OriginalSelection: Identifiable { let id: Int32 }
    @State private var originalSelection: OriginalSelection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var spreads: [ComicSpread] {
        let dual = appearance?.dual == "always" || (appearance?.dual == "landscape" && landscape)
        return ComicSpread.pages(aspects: pageAspects, dual: dual, coverSingle: appearance?.coverSingle != false,
                                 splitWide: appearance?.splitWide == true, rtl: readingSettings?.effective == .rightToLeft)
    }

    private func ordinal(in pages: [ComicSpread]) -> Int? {
        guard let first = pages.firstIndex(where: { $0.first == current || $0.second == current }) else { return nil }
        if trailingHalf, pages[first].half != nil, first + 1 < pages.count, pages[first + 1].first == current { return first + 1 }
        return first
    }

    private func changeMode(_ operation: @escaping () async throws -> Void) {
        guard !savingMode else { return }
        savingMode = true
        Task {
            defer { savingMode = false }
            do { try await operation(); modeError = false }
            catch { modeError = true }
        }
    }

    private var modeMenu: some View {
        Menu(tr("阅读设置")) {
            if let appearance {
                Button(tr("外观")) {
                    orientationBeforeAppearance = appearance.orientation
                    showAppearance = true
                }
            }
            if let settings = readingSettings {
                Picker(tr("阅读模式（仅本作）"), selection: Binding(
                    get: { settings.effective },
                    set: { value in changeMode { try await session.setComicMode(key, mode: value) } }
                )) {
                    ForEach(ComicReadingMode.allCases, id: \.self) { mode in
                        Text(tr(mode.label)).tag(mode)
                    }
                }
                if settings.workMode != nil {
                    if settings.workMode != settings.defaultMode {
                        Button(tr("设为默认")) { changeMode { try await session.promoteComicMode(key) } }
                    }
                    Button(tr("跟随默认")) { changeMode { try await session.setComicMode(key, mode: nil) } }
                }
            } else {
                Button(tr("重试")) { settingsRevision += 1 }
            }
        }.disabled(savingMode)
    }

    var body: some View {
        VStack {
            if controlsVisible {
                HStack {
                    if showBack { ParkBack(title: tr("返回"), action: back) }
                    VStack(alignment:.leading,spacing:2) {
                        Text(work.title).font(.headline).lineLimit(1)
                        if let chapter = work.chapters.first(where: { $0.id == key.chapterId }), chapter.title != work.title {
                            Text(chapter.title).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    modeMenu
                    if count > 0 { Text("\(current + 1) / \(count)").monospacedDigit() }
                }.parkToolbar()
            }
            if modeError {
                Button(tr("保存失败，请重试")) { modeError = false; settingsRevision += 1 }
            }
            if failed {
                Text(tr("加载失败"))
                Button(tr("重试")) { retry += 1 }
                Spacer()
            } else if readingSettings?.effective == .vertical, let images, count > 0 {
                ComicPageStrip(session: session, images: images, appearance: appearance, count: count, aspects: pageAspects,
                               initial: current, jump: scrollTarget, tr: tr,
                               original: { originalSelection = OriginalSelection(id: $0) },
                               measured: { page, aspect in
                                   if pageAspects.indices.contains(Int(page)), pageAspects[Int(page)] == 0 {
                                       pageAspects[Int(page)] = aspect
                                   }
                               }) { index in
                    if let requested, scrollTarget != nil, index != requested { return }
                    if current != index && requested != index { turn(index, scroll: false) }
                }.background(readerBackground)
                .task(id:visibleRead?.token){await saveVisiblePage()}
                .modifier(ReaderTaps(tap: tapped, doubleTap: magnify))
                .scaleEffect(zoomAnchor == nil ? 1 : 2, anchor: zoomAnchor ?? .center).clipped()
            } else if let image {
                GeometryReader { area in
                    let pages = spreads
                    let spread = ordinal(in: pages).map { pages[$0] }
                    HStack(spacing: 0) {
                        if let spread, let other = spread.second, let images {
                            let pair = readingSettings?.effective == .rightToLeft ? [other, spread.first] : [spread.first, other]
                            ForEach(pair, id: \.self) { page in
                                Group {
                                    if page == current { ReaderArtwork(image: image, appearance: appearance) }
                                    else {
                                        ComicStripImage(session: session, chapter: images, index: page, tr: tr, appearance: appearance) { aspect in
                                            if pageAspects.indices.contains(Int(page)), pageAspects[Int(page)] == 0 {
                                                pageAspects[Int(page)] = aspect
                                            }
                                        }
                                    }
                                }.frame(width: area.size.width / 2, height: area.size.height)
                                .accessibilityIdentifier("reader-page-" + String(page + 1))
                                .contentShape(Rectangle()).contextMenu { originalButton(page) }
                            }
                        } else {
                            ZStack {
                                ReaderArtwork(image: halfImage(image, spread?.half), appearance: appearance)
                                    .id(current)
                                    .transition(.opacity)
                            }
                            .frame(width: area.size.width, height: area.size.height)
                            .contentShape(Rectangle()).contextMenu { originalButton(current) }
                        }
                    }.environment(\.layoutDirection, .leftToRight)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("reading-canvas")
                    .scaleEffect(zoomAnchor == nil ? 1 : 2, anchor: zoomAnchor ?? .center).clipped()
                    .background(readerBackground).contentShape(Rectangle())
                    .modifier(ReaderTaps(tap: tapped, doubleTap: magnify))
                    .simultaneousGesture(DragGesture(minimumDistance: 35).onEnded { drag in
                        guard !busy, zoomAnchor == nil, abs(drag.translation.width) > abs(drag.translation.height) else { return }
                        let next = (drag.translation.width < 0) != (readingSettings?.effective == .rightToLeft)
                        advance(next ? 1 : -1)
                    })
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("reader-viewport")
                .task(id:visibleRead?.token){await saveVisiblePage()}
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if controlsVisible {
                if count > 1 {
                    Slider(value: Binding(get: { sliderPage ?? Double(current) }, set: { sliderPage = $0 }),
                        in: 0...Double(count - 1), step: 1, onEditingChanged: { editing in
                            if !editing, let sliderPage {
                                self.sliderPage = nil
                                turn(Int32(sliderPage.rounded()))
                            }
                        }, label: { Text(tr("页码")) }).accessibilityIdentifier("reader-progress").padding(.horizontal)
                }
                HStack {
                    Button(tr("上一页")) { advance(-1) }.disabled(busy || !canAdvance(-1))
                        #if os(macOS)
                        .keyboardShortcut(readingSettings?.effective == .rightToLeft ? .rightArrow : .leftArrow, modifiers: [])
                        #else
                        .keyboardShortcut(.pageUp, modifiers: [])
                        #endif
                    Spacer()
                    if changeChapter != nil && work.chapters.count > 1 {
                        Menu(tr("章节")) {
                            Button(tr("章节目录")) { readerFilter = ""; chapterPicker = true }
                            Button(tr("上一章")) { openAdjacent(-1) }.disabled(adjacent(-1) == nil)
                            Button(tr("下一章")) { openAdjacent(1) }.disabled(adjacent(1) == nil)
                        }.disabled(busy)
                        Spacer()
                    }
                    Button(tr("下一页")) { advance(1) }.disabled(busy || !canAdvance(1))
                        #if os(macOS)
                        .keyboardShortcut(readingSettings?.effective == .rightToLeft ? .leftArrow : .rightArrow, modifiers: [])
                        #else
                        .keyboardShortcut(.pageDown, modifiers: [])
                        #endif
                }.environment(\.layoutDirection, readingSettings?.effective == .rightToLeft ? .rightToLeft : .leftToRight)
                 .padding()
            } else if appearance?.showPageNumber != false && count > 0 {
                Text("\(current + 1) / \(count)").font(.caption).monospacedDigit()
            }
        }
        #if os(iOS)
        .statusBar(hidden: !controlsVisible)
        .background {
            if phase == .active, !obscured, originalSelection == nil, !showAppearance, zoomAnchor == nil {
                ReaderHardwareKeys(rtl: readingSettings?.effective == .rightToLeft,
                                   vertical: readingSettings?.effective == .vertical,
                                   showsPageButtons: controlsVisible,
                                   canAdvance: { !busy && canAdvance($0) }, advance: { advance($0) })
            }
        }
        .background(ReaderSceneOrientation(preference: obscured ? "auto" : orientationBeforeAppearance ?? appearance?.orientation ?? "auto") { orientationDenied = $0 })
        .overlay(alignment: .top) {
            if controlsVisible && orientationDenied {
                Text(tr("当前窗口的方向由系统管理")).font(.caption).padding(6).background(.regularMaterial)
            }
        }
        #else
        .background(ReaderKeyboard { keyCode in
            guard !busy, !obscured, originalSelection == nil, !showAppearance, zoomAnchor == nil else { return false }
            let delta: Int32
            switch keyCode {
            case 123: delta = readingSettings?.effective == .rightToLeft ? 1 : -1
            case 124: delta = readingSettings?.effective == .rightToLeft ? -1 : 1
            case 116: delta = -1
            case 121: delta = 1
            case 125 where readingSettings?.effective == .vertical: delta = 1
            case 126 where readingSettings?.effective == .vertical: delta = -1
            default: return false
            }
            advance(delta)
            return true
        })
        #endif
        .background(GeometryReader { area in
            Color.clear.onAppear { landscape = area.size.width > area.size.height }
                .onChange(of: area.size) { landscape = $0.width > $0.height }
        })
        .task(id: retry) { await load() }
         .task(id: settingsRevision) {
            do {
                let settings = try await session.comicReadingSettings(key)
                let view = try await session.comicAppearance()
                try Task.checkCancellation()
                let cropChanged = (appearance?.crop ?? false) != view.crop
                appearance = view
                readingSettings = settings
                if cropChanged { retry += 1 }
                modeError = false
            } catch { if !Task.isCancelled { modeError = true } }
         }
         .onReceive(NotificationCenter.default.publisher(for: .parkReaderModeChanged)) { _ in settingsRevision += 1 }
         .onChange(of:obscured) { if $0 { chapterPicker = false; readerFilter = "" } }
         .parkPanel(isPresented:$chapterPicker) {
            VStack(spacing:12) {
                ParkSheetTitle(title:tr("章节目录"),closeLabel:tr("取消")) { chapterPicker = false }
                ParkLocalSearch(text:$readerFilter,prompt:tr("搜索章节"),tr:tr)
                let matches = work.chapters.filter { readerFilter.isEmpty || $0.title.localizedCaseInsensitiveContains(readerFilter) }
                if matches.isEmpty { ParkEmpty(title:tr("没有结果")); Spacer() }
                else {
                    ScrollViewReader { proxy in
                        List(matches,id:\.id) { row in
                            Button {
                                guard !busy, !obscured else { return }
                                chapterPicker = false
                                if row.id != key.chapterId {
                                    changeChapter?(ChapterKey(source:key.source,workId:key.workId,chapterId:row.id))
                                }
                            } label: {
                                HStack {
                                    Text(row.title).foregroundColor(.primary)
                                    Spacer()
                                    if row.id == key.chapterId { Image(systemName:"checkmark.circle.fill") }
                                }.frame(minHeight:44).contentShape(Rectangle())
                            }.id(row.id)
                        }.parkList().onAppear { proxy.scrollTo(key.chapterId,anchor:.center) }
                    }
                }
            }.padding().parkSheet()
         }
         .parkPanel(isPresented: $showAppearance, onDismiss: { orientationBeforeAppearance = nil }) {
            if let appearance {
                let panel = ReaderAppearanceForm(original: appearance, vertical: readingSettings?.effective == .vertical, session: session, tr: tr)
                #if os(iOS)
                if #available(iOS 16, *) { panel.presentationDetents([.medium, .large]).presentationDragIndicator(.visible) }
                else { panel }
                #else
                panel
                #endif
            }
         }
         .parkPanel(item: $originalSelection) { selection in
             if let images { OriginalPageActions(session: session, images: images, index: selection.id, tr: tr) }
         }
         .onAppear { display.set(holdingDisplay) }
         .onChange(of: holdingDisplay) { display.set($0) }
         .onDisappear {
             if image != nil { rememberPage?(current) }
             display.set(false); stopPrefetch()
         }
         .onChange(of:phase){state in if state != .active {stopPrefetch()} else {recheckVisiblePage()}}
         .onChange(of:obscured){hidden in if hidden {stopPrefetch()} else {recheckVisiblePage()}}
         .onChange(of:incognito){_ in visibleRead=nil;stopPrefetch()}
         .onReceive(NotificationCenter.default.publisher(for:.parkComicImageOptions)){_ in
             stopPrefetch()
             if !busy,!failed,image != nil,let images {startPrefetch(images,after:current)}
         }
    }

    private func saveVisiblePage() async {
        guard let ticket=visibleRead, image != nil,!failed,!busy,!incognito,!obscured,phase == .active,
              Int64(current)==ticket.turn.pageIndex,ticket.turn.key==key else{return}
        do{
            try Task.checkCancellation()
            _ = try await session.turnReaderPage(ticket.turn)
            if visibleRead?.token==ticket.token {visibleRead=nil}
        }catch{if !Task.isCancelled && visibleRead?.token==ticket.token {requested=current;failed=true}}
    }
    private func recheckVisiblePage() {
        if let pending=visibleRead {visibleRead=VisibleRead(token:UUID(),turn:pending.turn)}
    }
    private func stopPrefetch(){prefetch?.cancel();prefetch=nil}
    private func startPrefetch(_ chapter:ChapterImages,after index:Int32) {
        stopPrefetch()
        guard phase == .active,!obscured,!incognito,index+1<chapter.count() else{return}
        let crop=appearance?.crop == true
        prefetch=Task { try? await session.prefetchComicPages(chapter,after:index,crop:crop) }
    }

    private var holdingDisplay: Bool { phase == .active && !obscured && appearance?.keepAwake == true }
    private func originalButton(_ index: Int32) -> some View {
        Button(tr("第 {value0} 页").replacingOccurrences(of: "{value0}", with: String(index + 1))) {
            originalSelection = OriginalSelection(id: index)
        }
    }
    private var readerBackground: Color {
        switch appearance?.background { case "white": return .white; case "gray": return .gray; default: return .black }
    }

    private func adjacent(_ offset: Int) -> OfflineChapter? {
        guard changeChapter != nil, let index = work.chapters.firstIndex(where: { $0.id == key.chapterId }),
              work.chapters.indices.contains(index + offset) else { return nil }
        return work.chapters[index + offset]
    }

    private func openAdjacent(_ offset: Int) {
        guard !busy, let next = adjacent(offset) else { return }
        changeChapter?(ChapterKey(source: key.source, workId: key.workId, chapterId: next.id))
    }

    private func canAdvance(_ delta: Int32) -> Bool {
        if readingSettings?.effective != .vertical {
            let pages = spreads
            if let i = ordinal(in: pages) { return pages.indices.contains(i + Int(delta)) || adjacent(Int(delta)) != nil }
        }
        return (0..<count).contains(current + delta) || adjacent(Int(delta)) != nil
    }

    private func tapped(_ point: UnitPoint) {
        guard zoomAnchor == nil else { return }
        switch appearance?.tap(x: Double(point.x), y: Double(point.y), mode: readingSettings?.effective ?? .leftToRight) {
        case .next: if !busy { advance(1) }
        case .previous: if !busy { advance(-1) }
        default: controlsVisible.toggle()
        }
    }

    private func magnify(_ point: UnitPoint) { zoomAnchor = zoomAnchor == nil ? point : nil }

    private func halfImage(_ image: CGImage, _ half: ComicSpread.Half?) -> CGImage {
        guard let half, image.width >= 2 else { return image }
        let mid = image.width / 2
        let x = half == .left ? 0 : mid
        return image.cropping(to: CGRect(x: x, y: 0, width: half == .left ? mid : image.width - mid, height: image.height)) ?? image
    }

    private func advance(_ delta: Int32) {
        if readingSettings?.effective != .vertical {
            let pages = spreads
            if let i = ordinal(in: pages) {
                let target = i + Int(delta)
                guard pages.indices.contains(target) else { openAdjacent(Int(delta)); return }
                let next = pages[target]
                let lastHalf = next.half != nil && target > 0 && pages[target - 1].first == next.first
                if next.first == current { trailingHalf = lastHalf }
                else { turn(next.first, trailing: lastHalf) }
                return
            }
        }
        let next = current + delta
        if (0..<count).contains(next) { turn(next) }
        else { openAdjacent(Int(delta)) }
    }

    private func turn(_ index: Int32, scroll: Bool = true, trailing: Bool = false) {
        guard (0..<count).contains(index) else { return }
        stopPrefetch();visibleRead=nil
        trailingHalf = trailing
        zoomAnchor = nil
        if scroll { scrollTarget = index } else { scrollTarget = nil }
        busy = true
        requested = index
        retry += 1
    }

    @MainActor private func load() async {
        stopPrefetch();visibleRead=nil
        busy = true
        failed = false
        defer { if !Task.isCancelled { busy = false } }
        do {
            let chapter: ChapterImages
            if let images { chapter = images }
            else if let library {
                chapter=try await session.comicPages(library,key:key)
                images=chapter
            }
            else {
                let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                chapter = try await session.chapterImages(key, cache: cache)
                images = chapter
            }
            let total = chapter.count()
            guard total > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let index: Int32
            if let requested { index = requested }
            else if let restoredPage, count == 0 { index = Int32(clamping: min(max(restoredPage, 0), Int(total - 1))) }
            else if let initialPage, count == 0 { index = Int32(clamping: min(max(initialPage, 0), Int(total - 1))) }
            else {
                let previous = try await session.read(key)
                let history = work.historyChapter == key.chapterId ? work.historyPage : 0
                index = Int32(max(0, min(Int64(total - 1), previous?.pageIndex ?? history)))
            }
            let asset = try await session.pageImage(chapter, index: index, crop: appearance?.crop == true)
            let pixels = try await decodedPage(asset,maxSize:4096)
            try Task.checkCancellation()
            if ReaderVisit.shouldRecord(moved:requested != nil, first:count == 0, restored:restoredPage != nil,
                                        explicit:initialPage != nil, sameChapter:work.historyChapter == key.chapterId, privateMode:incognito) {
                let turn = PageTurn(key: key, historyChapterId: key.chapterId,
                    chapterTitle: work.chapters.first(where: { $0.id == key.chapterId })?.title,
                    pageIndex: Int64(index), pageCount: Int64(total), updatedMs: Int64(Date().timeIntervalSince1970 * 1000))
                // A decoded page becomes eligible only when its viewport has actually appeared.
                visibleRead=VisibleRead(token:UUID(),turn:turn)
            }
            try Task.checkCancellation()
            if pageAspects.count != total { pageAspects = chapter.aspects() }
            if pageAspects.indices.contains(Int(index)), pageAspects[Int(index)] == 0 {
                pageAspects[Int(index)] = Double(pixels.width) / Double(pixels.height)
            }
            withAnimation(!reduceMotion && appearance?.animated != false && requested != nil && readingSettings?.effective != .vertical ? .easeOut(duration: 0.18) : nil) {
                image = pixels
                current = index
            }
            count = total
            requested = nil
            startPrefetch(chapter,after:index)
        } catch { if !Task.isCancelled { failed = true } }
    }
}

private struct ComicContentTop: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

@MainActor private struct ComicPageStrip: View {
    let session: ProgressSession
    let images: ChapterImages
    let appearance: ComicAppearance?
    let count: Int32
    let aspects: [Double]
    let initial: Int32
    let jump: Int32?
    let tr: (String) -> String
    let original: (Int32) -> Void
    let measured: (Int32, Double) -> Void
    let visible: (Int32) -> Void
    @State private var initialized = false
    @State private var aligningTo: Int32?
    @State private var openingAspect: Double?

    @State private var lastTop: CGFloat?
    /// Aspects of decoded pages, which differ from the source's sizes when white margins are cropped.
    @State private var loaded = [Int: Double]()
    @Namespace private var viewport
    @Environment(\.displayScale) private var displayScale
    private var gap: CGFloat { CGFloat(appearance?.gap ?? 0) }

    private func knownAspect(_ index: Int) -> Double? {
        guard aspects.indices.contains(index), aspects[index].isFinite, aspects[index] > 0 else { return nil }
        return aspects[index]
    }

    // initial follows the current page. Keep the placeholder stable throughout a reading session.
    private var placeholderAspect: Double { openingAspect ?? knownAspect(Int(initial)) ?? 0.72 }

    private func pageHeight(_ n: Int, width: CGFloat) -> CGFloat {
        width / CGFloat(loaded[n] ?? knownAspect(n) ?? placeholderAspect)
    }

    /// Start of every page in the content, followed by the content height.
    private func layout(width: CGFloat) -> [CGFloat] {
        var result = [CGFloat]()
        var y: CGFloat = 0
        for n in 0..<Int(count) {
            result.append(y)
            y += pageHeight(n, width: width) + gap
        }
        result.append(max(y - gap, 0))
        return result
    }

    fileprivate static func scrollOffset(of page: Int32, tops: [CGFloat], viewport: CGFloat) -> CGFloat {
        guard tops.count > 1 else { return 0 }
        let start = tops[min(max(Int(page), 0), tops.count - 2)]
        return min(start, max(tops[tops.count - 1] - viewport, 0))
    }

    fileprivate static func visiblePage(top: CGFloat, tops: [CGFloat], viewport: CGFloat,
                                        waitingFor target: Int32?) -> Int32? {
        guard viewport > 0, tops.count > 1, top.isFinite else { return nil }
        if let target {
            guard abs(top + scrollOffset(of: target, tops: tops, viewport: viewport)) <= 2 else { return nil }
            return target
        }
        let last = tops.count - 2
        let content = tops[last + 1]
        if content > viewport, -top + viewport >= content - 2 { return Int32(last) }
        let line = -top + viewport * 0.1
        var low = 0, high = last
        while low < high {
            let middle = (low + high + 1) / 2
            if tops[middle] <= line { low = middle } else { high = middle - 1 }
        }
        return Int32(low)
    }

    private func align(_ page: Int32, tops: [CGFloat], height: CGFloat, using reader: ScrollViewProxy) {
        let offset = Self.scrollOffset(of: page, tops: tops, viewport: height)
        if let lastTop {
            aligningTo = abs(lastTop + offset) <= 2 ? nil : page
        } else {
            aligningTo = offset == 0 ? nil : page
        }
        reader.scrollTo(Int(page), anchor: .top)
    }

    var body: some View {
        GeometryReader { area in
            let tops = layout(width: area.size.width)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: gap) {
                        ForEach(0..<Int(count), id: \.self) { n in
                            ComicStripImage(session: session, chapter: images, index: Int32(n), tr: tr, appearance: appearance,
                                            measured: { aspect in
                                                if loaded[n] != aspect { loaded[n] = aspect }
                                                measured(Int32(n), aspect)
                                            },
                                            // Rounded up to 256 px so resizing a window does not re-decode on every frame.
                                            fitWidth: area.size.width > 0 ? Int((area.size.width * displayScale / 256).rounded(.up)) * 256 : nil)
                                .frame(width: area.size.width, height: pageHeight(n, width: area.size.width))
                                .accessibilityIdentifier("reader-page-" + String(n + 1))
                                .contentShape(Rectangle()).contextMenu {
                                    Button(tr("第 {value0} 页").replacingOccurrences(of: "{value0}", with: String(n + 1))) { original(Int32(n)) }
                                }
                        }
                    }
                    .background(GeometryReader { content in
                        Color.clear.preference(key: ComicContentTop.self,
                                               value: content.frame(in: .named(viewport)).minY)
                    })
                }
                .coordinateSpace(name: viewport)
                .accessibilityIdentifier("reader-scroll-viewport")
                .onAppear {
                    if openingAspect == nil { openingAspect = placeholderAspect }
                    initialized = true
                    align(initial, tops: tops, height: area.size.height, using: reader)
                }
                .onChange(of: jump) { value in
                    if let value {
                        align(value, tops: tops, height: area.size.height, using: reader)
                    }
                }
                .onChange(of: area.size) { _ in
                    align(aligningTo ?? jump ?? initial, tops: tops, height: area.size.height, using: reader)
                }
                .onChange(of: gap) { _ in
                    align(aligningTo ?? jump ?? initial, tops: tops, height: area.size.height, using: reader)
                }
                .onChange(of: aspects) { _ in
                    if let aligningTo { align(aligningTo, tops: tops, height: area.size.height, using: reader) }
                }
                .onChange(of: loaded) { _ in
                    if let aligningTo { align(aligningTo, tops: tops, height: area.size.height, using: reader) }
                }
                .modifier(ComicScrollProgress(tops: tops, height: area.size.height,
                                              initialized: initialized, aligningTo: $aligningTo,
                                              lastTop: $lastTop, visible: visible))
            }
        }
    }
}

@MainActor private struct ComicScrollProgress: ViewModifier {
    let tops: [CGFloat]
    let height: CGFloat
    let initialized: Bool
    @Binding var aligningTo: Int32?
    @Binding var lastTop: CGFloat?
    let visible: (Int32) -> Void
    @State private var userScrolling = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *) {
            content
                .onScrollGeometryChange(for: Int32.self) { geometry in
                    ComicPageStrip.visiblePage(top: -geometry.visibleRect.minY, tops: tops,
                                               viewport: height, waitingFor: nil) ?? 0
                } action: { _, page in
                    if initialized && userScrolling { visible(page) }
                }
                .onScrollPhaseChange { _, phase, context in
                    let following = phase == .interacting || phase == .decelerating
                    if initialized, following || userScrolling,
                       let page = ComicPageStrip.visiblePage(top: -context.geometry.visibleRect.minY,
                                                            tops: tops, viewport: height, waitingFor: nil) {
                        aligningTo = nil
                        visible(page)
                    }
                    userScrolling = following
                }
        } else { measured(content) }
        #else
        measured(content)
        #endif
    }

    private func measured(_ content: Content) -> some View {
        content.task(id: aligningTo) {
            // Lazy stacks can settle outside the tolerance. Resume tracking on the next scroll.
            guard let target = aligningTo else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled && aligningTo == target { aligningTo = nil }
        }.onPreferenceChange(ComicContentTop.self) { top in
            lastTop = top
            guard initialized, let top,
                  let page = ComicPageStrip.visiblePage(top: top, tops: tops, viewport: height,
                                                       waitingFor: aligningTo) else { return }
            aligningTo = nil
            visible(page)
        }
    }
}

@MainActor private struct ComicStripImage: View {
    let session: ProgressSession
    let chapter: ChapterImages
    let index: Int32
    let tr: (String) -> String
    let appearance: ComicAppearance?
    var measured: ((Double) -> Void)? = nil
    /// Target width in pixels for the vertical strip; nil keeps the long-edge bound used by paged layouts.
    var fitWidth: Int? = nil
    @State private var pixels: CGImage?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        Group {
            if let pixels { ReaderArtwork(image: pixels, appearance: appearance) }
            else if failed { Button(tr("重试")) { attempt += 1 } }
            else { ProgressView() }
        }.task(id: "\(attempt)-\(appearance?.crop == true)-\(fitWidth ?? 0)") {
            failed = false
            do {
                let asset = try await session.pageImage(chapter, index: index, crop: appearance?.crop == true)
                let image: CGImage
                if let fitWidth { image = try await decodedPage(asset, fitWidth: fitWidth) }
                else { image = try await decodedPage(asset, maxSize: 4096) }
                try Task.checkCancellation()
                measured?(Double(image.width) / Double(image.height))
                pixels = image
            } catch { if !Task.isCancelled { failed = true } }
        }.onDisappear { pixels = nil }
    }
}

func decodedPage(_ asset:PageImage,maxSize:Int) async throws -> CGImage {
    try await Task.detached {
        try withExtendedLifetime(asset) {
            try thumbnail(at: URL(fileURLWithPath: try asset.path()), maxSize: maxSize)
        }
    }.value
}

/// Decodes a vertical-strip page at the given pixel width, never upscaling and capping the total pixels.
func decodedPage(_ asset: PageImage, fitWidth width: Int) async throws -> CGImage {
    try await Task.detached {
        try withExtendedLifetime(asset) { () throws -> CGImage in
            let url = URL(fileURLWithPath: try asset.path())
            return try thumbnail(at: url, maxSize: stripPixelSize(at: url, width: width))
        }
    }.value
}

private func stripPixelSize(at url: URL, width: Int) -> Int {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          var w = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
          var h = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
          w > 0, h > 0 else { return 4096 }
    if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(orientation) {
        swap(&w, &h)
    }
    let scale = min(1, Double(max(width, 1)) / w, (4096.0 * 4096 / (w * h)).squareRoot())
    return max(1, Int(max(w, h) * scale))
}

func thumbnail(at url: URL, maxSize: Int) throws -> CGImage {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSize
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return image
}

struct AppleCategoryOption: Identifiable {
    let id: String
    let label: String
}

let appleCategoryOptions: [AppleCategoryOption] = [
    AppleCategoryOption(id: "feed", label: "吃瓜"), AppleCategoryOption(id: "doujin", label: "本子"),
    AppleCategoryOption(id: "anime", label: "里番"), AppleCategoryOption(id: "aiDrama", label: "AI短剧"),
    AppleCategoryOption(id: "jav", label: "JAV"), AppleCategoryOption(id: "adult", label: "成人视频"),
    AppleCategoryOption(id: "shortvideo", label: "短视频"), AppleCategoryOption(id: "recording", label: "录播"),
    AppleCategoryOption(id: "gallery", label: "三次元美图"), AppleCategoryOption(id: "illustration", label: "二次元美图"),
    AppleCategoryOption(id: "game", label: "游戏资源"), AppleCategoryOption(id: "onlineGame", label: "在线游戏"),
    AppleCategoryOption(id: "other", label: "创作社区"), AppleCategoryOption(id: "live", label: "直播"),
    AppleCategoryOption(id: "novel", label: "小说"), AppleCategoryOption(id: "tavern", label: "酒馆"),
    AppleCategoryOption(id: "asmr", label: "音声")
]

private struct HomeRefresh: ViewModifier {
    let enabled: Bool
    let refresh: @MainActor () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.refreshable { refresh() } }
        else { content }
    }
}

@MainActor private struct HomeSiteGroups: View {
    @EnvironmentObject private var displayOrder: SiteDisplayOrder
    let session: ProgressSession
    let library: SourceLibrary
    let interests: [String]
    let locale: String
    let incognito: Bool
    let revision: Int
    let tr: (String) -> String
    let history: (String) -> Void
    let search: (String) -> Void
    let references: (String, [InstalledSite]) -> Void
    let preview: (InstalledSite, SiteWork) -> Void
    let capabilities: ([InstalledSite]) -> Void
    let open: (InstalledSite) -> Void
    @State private var sites: [InstalledSite] = []
    @State private var loadedSites = false
    @State private var offline = false
    @State private var failed = false
    @State private var attempt = 0
    @SceneStorage("park.home.dimension") private var dimension = "all"
    @SceneStorage("park.home.media") private var media = "all"
    @State private var order: [String] = []
    @State private var saving = false
    @State private var expanded = Set<String>()
    @State private var hidden = Set<String>()
    @AppStorage("park.promoteAuthors") private var promoteAuthors = true
    @EnvironmentObject private var previewStore: ParkPreviewStore
    @Environment(\.dataSavingMode) private var savingMode
    private var dataSaver: Bool { !savingMode.showsHomeFeeds }
    @State private var feedRevision = 0
    @State private var optionsSite: InstalledSite?
    @StateObject private var translation = TranslationPage()

    private var categories: [AppleCategoryOption] {
        discoveryDomains(order: order, dimension: dimension, media: media).compactMap { id in
            appleCategoryOptions.first { $0.id == id }
        }
    }

    private var feedState: HomePolicy.State {
        let enabled=sites.filter { $0.enabled && $0.unavailable != true }
        let match=categories.contains { option in
            (interests.isEmpty || interests.contains(option.id)) &&
            enabled.contains { ($0.isBrowsableSite && $0.category == option.id) || $0.offersReference(in:option.id) }
        }
        return HomePolicy.state(started:true,loaded:loadedSites,enabled:enabled.count,matching:match ? 1:0,failed:failed,offline:offline,hidden:false)
    }

    var body: some View {
        Section(header: Text(tr("首页兴趣")).font(.headline).textCase(nil)) {
            TranslationControls(page:translation,tr:tr)
            switch feedState {
            case .initial,.loading: ProgressView()
            case .offline,.failed,.cached,.partial:
                Button(tr("站点加载失败，请重试")) { attempt += 1 }
            case .unavailable,.noMatch,.hidden:
                Text(tr("暂无内容")).foregroundColor(.secondary)
                Button(tr("刷新")) { attempt += 1 }
            case .ready: EmptyView()
            }
            ForEach(categories) { option in
                let rows = displayOrder.ordered(sites.filter { $0.enabled && $0.isBrowsableSite && $0.category == option.id })
                let catalogs = displayOrder.ordered(sites.filter { $0.offersReference(in: option.id) })
                if (!rows.isEmpty || !catalogs.isEmpty) && (interests.isEmpty || interests.contains(option.id)) {
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(option.id) }, set: { yes in
                        update {
                            expanded = Set(try await session.setHomeDomain(option.id, expanded: yes))
                        }
                    })) {
                        Button(tr("搜索")) { search(option.id) }
                            .accessibilityIdentifier("domain-search:" + option.id)
                        if !incognito {
                            Button(tr("浏览历史")) { history(option.id) }
                                .accessibilityIdentifier("domain-history:" + option.id)
                        }
                        if !catalogs.isEmpty {
                            Button(tr("搜索作品资料")) { references(option.id, catalogs) }
                                .accessibilityIdentifier("domain-references:" + option.id)
                        }
                        if let first = rows.first, rows.count > 1 {
                            Menu(tr("选择展示站点")) {
                                ForEach(rows) { site in
                                    Button(site.name ?? site.key) {
                                        guard site.key != first.key else { return }
                                        update {
                                            try await session.moveSite(library, key: site.key, anchor: first.key, after: false)
                                            displayOrder.clear()
                                            NotificationCenter.default.post(name: .parkSiteOrderChanged, object: nil)
                                        }
                                    }
                                    .accessibilityIdentifier("featured-site:" + site.key)
                                }
                            }
                            .accessibilityIdentifier("choose-featured-site:" + option.id)
                        }
                        ForEach(rows) { site in
                            DiscoverySiteCard(site: site, category: tr(option.label),
                                previews: !dataSaver && !hidden.contains(site.key) && site.entryFeed != nil,
                                tr: tr, open: { open(site) }) { count in
                                HomeFeedPreview(session: session, library: library, site: site, locale: locale,
                                    incognito: incognito, tr: tr, translation: translation, revision: previewStore.feedRevision,
                                    previewCount: count, select: { preview(site, $0) })
                            }.contextMenu {
                                Button(tr("站点设置")) { optionsSite = site }
                                visibilityButton(site)
                            }
                        }
                    } label: {
                        HStack {
                            Text(tr(option.label)).font(.title3.bold()).foregroundColor(.primary)
                            Text(String(rows.count)).font(.subheadline.monospacedDigit()).foregroundColor(.secondary)
                        }.frame(minHeight: 44)
                    }
                }
            }
        }.onChange(of: revision) { _ in
            if !dataSaver { previewStore.feedRevision += 1 }
            attempt += 1
        }.onReceive(NotificationCenter.default.publisher(for: .parkSiteOrderChanged)) { _ in
            attempt += 1
        }.onReceive(NotificationCenter.default.publisher(for: .parkHomeSiteVisibilityChanged)) { _ in
            attempt += 1
        }.task(id: attempt) {
            do {
                let settings = try await session.privacySettings()
                let values = try await session.installedSites(library)
                try Task.checkCancellation()
                dimension = settings.homeDimension ?? "all"
                media = settings.homeMedia ?? "all"
                order = settings.domainOrder ?? []
                expanded = Set(settings.homeExpandedDomains ?? [])
                hidden = Set(settings.homeHiddenSources ?? [])
                sites = values
                loadedSites = true; offline=false
                capabilities(values)
                failed = false
            } catch { if !Task.isCancelled { failed = true; offline = (error as? URLError)?.code == .notConnectedToInternet } }
        }.parkPanel(item: $optionsSite) { site in
            SiteSettingsPage(session: session, library: library, site: site, locale: locale, tr: tr,
                             changed: { attempt += 1 }, signedIn: { optionsSite = nil })
        }
    }

    private func visibilityButton(_ site: InstalledSite) -> some View {
        Toggle(tr("显示该站点的作品并自动加载"), isOn: Binding(get: { !hidden.contains(site.key) }, set: { visible in
            update { hidden = Set(try await session.setHomeSite(site.key, visible: visible)) }
        }))
    }

    private func update(_ change: @escaping () async throws -> Void) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await change(); failed = false } catch { failed = true }
        }
    }
}


@MainActor private struct DiscoverySiteCard<Content: View>: View {
    let site: InstalledSite
    let category: String
    let previews: Bool
    let tr: (String) -> String
    let open: () -> Void
    @ViewBuilder let content: (Binding<Int?>) -> Content
    @State private var count: Int?
    @State private var collapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tone: Color {
        let palette: [Color] = [.indigo, .teal, .orange, .pink, .blue, .purple]
        return palette[site.key.utf8.reduce(0) { ($0 * 31 + Int($1)) % palette.count }]
    }

    var body: some View {
        let name = site.name ?? site.key
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if previews {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { collapsed.toggle() }
                } else { open() }
            } label: {
                HStack(spacing: 12) {
                    Text(String(name.prefix(1))).font(.headline.bold()).foregroundColor(tone)
                        .frame(minWidth: 40, minHeight: 40)
                        .background(tone.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.system(.title3, design: .rounded).bold()).foregroundColor(.primary)
                        if previews, let count, count > 0 {
                            Text(tr("预览") + " · \(count)").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: previews && !collapsed ? "chevron.down" : "chevron.forward")
                        .font(.subheadline.weight(.semibold)).foregroundColor(.secondary)
                }.padding(.vertical, 13).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityHint(Text(tr(previews ? (collapsed ? "展开" : "收起") : "进入")))
            if previews {
                if !collapsed { content($count) }
                Divider()
                HStack {
                    Text(category).font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button(action: open) {
                        HStack(spacing: 6) {
                            Text(tr("进入"))
                            Image(systemName: "arrow.up.forward")
                        }.font(.subheadline.weight(.semibold)).frame(minHeight: 46)
                    }.buttonStyle(.borderless).accessibilityLabel(Text(tr("进入") + " " + name))
                }
            }
        }
        .padding(.horizontal, 14)
        .background(Color.secondary.opacity(0.055), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(Color.secondary.opacity(0.16)))
        .padding(.vertical, 6)
    }
}


@MainActor private struct HomeFeedPreview: View {
    let session: ProgressSession
    let library: SourceLibrary
    let site: InstalledSite
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    @ObservedObject var translation: TranslationPage
    @EnvironmentObject private var previews: ParkPreviewStore
    let revision: Int
    @Binding var previewCount: Int?
    @StateObject private var prompt = SitePrompt()
    @State private var works: [SiteWork] = []
    let select: (SiteWork) -> Void
    @State private var failed = false
    @State private var retry = 0
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.blurCovers) private var blur
    @State private var loading = true

    private func title(_ work: SiteWork) -> some View {
        RemoteText(original: work.title, dictionary: nil, session: session, library: library, locale: locale, page: translation)
    }

    @AppStorage("park.following") private var savedAuthors = Data()
    @AppStorage("park.promoteAuthors") private var promoteAuthors = true
    private func viewPreview(_ work:SiteWork) {
        if !incognito && promoteAuthors { previews.recordAuthors(work.authors ?? []) }
        select(work)
    }
    private func prioritized(_ entries:[SiteWork])->[SiteWork] {
        guard promoteAuthors,!incognito else { return entries }
        let favorites=Set((try? JSONDecoder().decode([String].self,from:savedAuthors)) ?? [])
        var followed=[SiteWork](),similar=[SiteWork](),others=[SiteWork]()
        for item in entries {
            let authors=item.authors ?? []
            if !favorites.isDisjoint(with:authors) { followed.append(item) }
            else if authors.contains(where:{previews.interested($0)}) { similar.append(item) }
            else { others.append(item) }
        }
        return followed+similar+others
    }
    @AppStorage("park.preview.limit") private var limit = 6
    @AppStorage("park.preview.width") private var cardWidth = 128
    @AppStorage("park.home.muted") private var mutedData=Data()
    private var muted:Set<[String]> { (try? JSONDecoder().decode(Set<[String]>.self,from:mutedData)) ?? [] }
    @ViewBuilder private func quick(_ item:SiteWork)->some View {
        if !incognito {
            LaterButton(site:site.key,id:item.id,title:item.title,tr:tr)
            Button(tr("不感兴趣")) {
                var entries=muted; entries.insert([site.key,item.id])
                if let bytes=try? JSONEncoder().encode(entries) { mutedData=bytes }
            }
        }
    }
    private var feedKey: [String] { [site.key, locale, String(revision), String(incognito)] }
    @State private var manualRetry = false
    @State private var deliveredTo: UUID?
    @EnvironmentObject private var order: SiteDisplayOrder

    var body: some View {
        let ignored=incognito ? Set<[String]>() : muted
        let input=deliveredTo == previews.generation ? works : previews.page(feedKey) ?? []
        let displayed = Array(prioritized(input.filter{ !ignored.contains([site.key,$0.id]) }).prefix(max(1,limit)))
        VStack(alignment: .leading, spacing: 8) {
            if !incognito, previews.updatedSites.contains(site.key) {
                Button { previews.acknowledge(site.key) } label: {
                    Label(tr("关注作者有新作品"), systemImage: "star.circle.fill").font(.subheadline)
                }.buttonStyle(.borderless)
            }
            if loading && displayed.isEmpty { ProgressView().frame(maxWidth: .infinity, minHeight: 54) }
            if !blur && !size.isAccessibilitySize && displayed.contains(where: { $0.cover?.isEmpty == false }) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(displayed) { work in
                            Button { viewPreview(work) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let cover = work.cover, !cover.isEmpty {
                                        ShelfCover(session: session, source: site.key, address: cover)
                                    }
                                    title(work).font(.subheadline.weight(.medium)).lineLimit(3)
                                }.frame(width: CGFloat(cardWidth), alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!site.detail).contextMenu { quick(work) }
                        }
                    }.padding(.vertical, 6)
                }
            } else {
                ForEach(Array(displayed.enumerated()), id: \.element.id) { index, work in
                    Divider()
                    Button { viewPreview(work) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(String(format: "%02d", index + 1)).font(.caption.monospacedDigit())
                                .foregroundColor(.secondary).accessibilityHidden(true)
                            title(work).font(.body).foregroundColor(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if site.detail {
                                Image(systemName: "chevron.forward").font(.caption).foregroundColor(.secondary)
                            }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!site.detail).contextMenu { quick(work) }
                }
            }
            if displayed.isEmpty && !failed && !loading {
                Text(tr("暂无内容")).font(.subheadline).foregroundColor(.secondary).padding(.bottom, 12)
            }
            if failed { Text(tr("加载失败")); Button(tr("重试")) { manualRetry = true; retry += 1 } }
        }.task(id: [previews.generation.uuidString, site.key, locale, String(revision), String(retry), String(incognito)]) {
            let token = previews.generation
            let key = feedKey
            failed = false
            if let cached = previews.page(key) {
                deliveredTo = token
                works = cached
                previewCount = min(cached.count, 6)
                loading = false
                return
            }
            if deliveredTo != token { works = []; previewCount = nil }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                func fetch(_ ticket: ManualRead?) async throws -> SiteWorkPage {
                    try await session.sitePage(library, site: site, keyword: "", page: 1, cursor: nil, confirmation: ticket)
                }
                // Automatic previews should not open verification sheets while scrolling.
                let page: SiteWorkPage
                if manualRetry {
                    manualRetry = false
                    page = try await prompt.perform(fetch)
                } else {
                    page = try await previews.sharedFeed(key) {
                        try await session.sitePage(library,site:site,keyword:"",page:1,cursor:nil,confirmation:nil)
                    }
                }
                try Task.checkCancellation()
                guard token == previews.generation, key == feedKey else { return }
                deliveredTo = token
                let candidates = Array((page.items + page.sections.flatMap(\.items)).prefix(48))
                works = candidates
                if !incognito { order.recordAvailability(site.key, failed: false) }
                if !incognito, let authors = try? JSONDecoder().decode([String].self, from: savedAuthors) {
                    let followed = Set(authors)
                    let matches = candidates.filter { !followed.isDisjoint(with: $0.authors ?? []) }
                    previews.noteUpdates(site: site.key, ids: Set(matches.map(\.id)))
                }
                previews.remember(works, key: key)
                previewCount = min(works.count, 6)
            } catch {
                guard !Task.isCancelled, token == previews.generation else { return }
                failed = true
                switch error {
                case SourceFailure.Network, SourceFailure.Timeout:
                    if !incognito { order.recordAvailability(site.key, failed: true) }
                default: break
                }
            }
        }.siteConfirmation(prompt, tr: tr)
    }
}

private struct HomePreviewCacheEntry: Codable {
    let id: String
    let title: String
    let cover: String?
    let coverAspect: Double?
    let mediaKind: String?
    let badge: String?
    let badgeColor: String?
    let uploaded: String?
}

private struct HomePreviewCacheRecord: Codable {
    let savedAt: Date
    let identity: String
    let items: [HomePreviewCacheEntry]
}

private enum HomePreviewCache {
    private static let prefix = "hentai-park.home-preview."

    private static func key(_ site: String) -> String {
        prefix + site.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    }

    static func clear(site: String) { UserDefaults.standard.removeObject(forKey: key(site)) }

    static func load(site: String, identity: String) -> [SiteWork]? {
        guard let data = UserDefaults.standard.data(forKey: key(site)),
              let record = try? JSONDecoder().decode(HomePreviewCacheRecord.self, from: data),
              record.identity == identity,
              Date().timeIntervalSince(record.savedAt) <= 15 * 60 else { return nil }
        return record.items.prefix(40).compactMap { entry in
            var object: [String: Any] = ["id": entry.id, "title": entry.title]
            if let cover = entry.cover { object["cover"] = cover }
            if let aspect = entry.coverAspect { object["coverAspect"] = aspect }
            if let media = entry.mediaKind { object["mediaKind"] = media }
            if let badge = entry.badge { object["badge"] = badge }
            if let color = entry.badgeColor { object["badgeColor"] = color }
            if let uploaded = entry.uploaded { object["uploaded"] = uploaded }
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object),
                  let work = try? JSONDecoder().decode(SiteWork.self, from: data) else { return nil }
            return work
        }
    }

    static func save(works: [SiteWork], site: String, identity: String) {
        let items = works.prefix(40).map {
            HomePreviewCacheEntry(id: $0.id, title: $0.title, cover: $0.cover,
                coverAspect: $0.coverAspect, mediaKind: $0.mediaKind, badge: $0.badge,
                badgeColor: $0.badgeColor, uploaded: $0.uploaded)
        }
        guard let data = try? JSONEncoder().encode(HomePreviewCacheRecord(savedAt: Date(), identity: identity, items: items)) else { return }
        UserDefaults.standard.set(data, forKey: key(site))
    }
}

private struct MissingRestoredSite:Identifiable {
    let source:RestoredSource
    var id:String {source.key}
}

@MainActor private struct RestoredSiteReviewPage:View {
    let item:MissingRestoredSite
    let session:ProgressSession
    let tr:(String)->String
    let close:()->Void
    let resolved:()->Void
    @State private var candidate:BundledRestoreCandidate?
    @State private var review:BundledRestoreReview?
    @State private var loading=true
    @State private var busy=false
    @State private var failed=false
    @State private var confirm=false
    @State private var attempt=0
    @State private var checking:Task<Void,Never>?

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack{Text(tr("内置站点")).font(.headline);Spacer();Button(tr("返回"),action:close)}
            Text(verbatim:item.id).font(.caption).textSelection(.enabled)
            ScrollView {VStack(alignment:.leading,spacing:10) {
                if loading {ProgressView()}
                else if let review {reviewFields(review)}
                else if let candidate {
                    Text(verbatim:candidate.name).font(.title3)
                    Text(tr("版本")+" · "+candidate.version)
                    Text(tr("只在隔离环境中运行内置插件的注册代码；不会安装插件或访问备份中的网址。")).font(.caption)
                    Button(tr("检查内置插件")){inspect(candidate)}
                } else if !failed {Text(tr("站点未安装"))}
                if failed {
                    Text(tr("操作失败，请重试"))
                    if candidate == nil && review == nil { Button(tr("重试")){attempt += 1} }
                }
                if busy {ProgressView()}
            }.frame(maxWidth:.infinity,alignment:.leading)}
            Button(tr("跳过"),action:resolved)
        }.padding().disabled(busy)
        .interactiveDismissDisabled(busy)
        .task(id:attempt){await previewIndex()}
        .onDisappear{checking?.cancel()}
        .confirmationDialog(tr("安装站点「{value0}」？").replacingOccurrences(of:"{value0}",with:item.id),
            isPresented:$confirm,titleVisibility:.visible) {
            if let review {Button(tr("信任并安装")){install(review)}}
            Button(tr("取消"),role:.cancel){}
        }
    }
    @ViewBuilder private func reviewFields(_ grant:BundledRestoreReview)->some View {
        Text(verbatim:grant.name).font(.title3)
        Text(tr("版本")+" · "+grant.version)
        Text(tr("声明的域名")).font(.headline)
        ForEach(grant.domains,id:\.self){Text(verbatim:$0)}
        Text(verbatim:"SHA-256: "+grant.sha256).font(.caption).textSelection(.enabled)
        Button(tr("安装")){confirm=true}
    }
    private func previewIndex() async {
        candidate=nil;review=nil;failed=false;loading=true
        defer{if !Task.isCancelled{loading=false}}
        do {
            guard let library=InstalledSources.library else{throw SiteReadError.malformed}
            let found=try await session.bundledRestoreCandidate(item.source,library:library)
            try Task.checkCancellation()
            guard found==nil || found?.key==item.id else{throw SiteReadError.malformed}
            candidate=found
        }catch{if !Task.isCancelled{failed=true}}
    }
    private func inspect(_ source:BundledRestoreCandidate) {
        guard !busy,source.key==item.id else{return}
        busy=true;failed=false
        checking=Task{
            defer{if !Task.isCancelled{busy=false}}
            do{
                let result=try await session.inspectBundledRestore(source)
                try Task.checkCancellation()
                guard result.key==item.id else{throw SiteReadError.malformed}
                review=result
            }catch{if !Task.isCancelled{failed=true}}
        }
    }
    private func install(_ grant:BundledRestoreReview) {
        guard !busy,grant.key==item.id else{return}
        busy=true;failed=false
        checking=Task{
            defer{if !Task.isCancelled{busy=false}}
            do{
                try await session.installBundledRestore(grant)
                try Task.checkCancellation();resolved()
            }catch{if !Task.isCancelled{review=nil;failed=true}}
        }
    }
}

@MainActor private struct AppleBackupSettings: View {
    let session: ProgressSession
    let tr: (String) -> String
    let didRestore: () async -> Void
    @EnvironmentObject private var downloads: DownloadQueue
    @State private var open = false
    @State private var creating = false
    @State private var picking = false
    @State private var selectedBackup: URL?
    @State private var retryBackup: URL?
    @State private var restored = false
    @State private var missingSites = [MissingRestoredSite]()
    @State private var reviewingSite:MissingRestoredSite?
    @State private var removing: URL?
    @State private var files: [URL] = []
    @State private var hours = 24
    @State private var copies = 3
    @State private var library = true
    @State private var settings = true
    @State private var sources = true
    @State private var credentials = false
    @State private var encrypt = true
    @State private var password = ""
    @State private var confirmation = ""
    @State private var message: String?
    @State private var busy = false
    @State private var failed = false

    private func restore(_ url: URL, password: String?) {
        guard !busy else { return }
        busy = true; failed = false; message = nil; restored = false; retryBackup = nil; missingSites = []; reviewingSite=nil
        Task {
            defer { busy = false }
            do {
                guard let siteLibrary = InstalledSources.library else { throw SiteReadError.malformed }
                let missing = try await session.restoreBackup(from: url, library: siteLibrary, password: password)
                var keys=Set<String>()
                missingSites=missing.filter{!$0.key.isEmpty && keys.insert($0.key).inserted}
                    .sorted{$0.key<$1.key}.map{MissingRestoredSite(source:$0)}
            } catch StorageError.InvalidBackup {
                message = "密码或本机密钥不匹配，或备份文件无效。"
                retryBackup = url
                return
            } catch {
                failed = true; retryBackup = url
                return
            }
            // 导入已提交，不因后续刷新失败而提示再次导入同一文件。
            restored = true
            downloads.refresh()
            await didRestore()
            do { try await refresh() } catch { failed = true }
        }
    }

    private func refresh() async throws {
        let prefs = try await session.backupPreferences()
        hours = prefs.autoBackupHours ?? 24
        copies = prefs.autoBackupKeep ?? 3
        files = try await session.localBackups()
    }
    private func change(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        failed = false
        message = nil
        Task {
            defer { busy = false }
            do { try await operation(); try await refresh() }
            catch StorageError.InvalidBackup { message = "密码或本机密钥不匹配，或备份文件无效。" }
            catch { failed = true }
        }
    }

    var body: some View {
        Section { Button(tr("备份与恢复")) {
            restored = false; failed = false; message = nil; retryBackup = nil; missingSites = []; reviewingSite=nil; open = true
        } }
            .sheet(isPresented: $open) {
                VStack(alignment: .leading) {
                    HStack {
                        Text(tr("备份与恢复")).font(.headline)
                        Spacer()
                        Button(tr("完成")) { open = false }.disabled(busy)
                    }.padding()
                    List {
                        Button(tr("创建备份")) {
                            library = true; settings = true; sources = true; credentials = false
                            encrypt = true; password = ""; confirmation = ""
                            creating = true
                        }.accessibilityIdentifier("backup-create")
                        Button(tr("从文件恢复")) { picking = true }
                            .accessibilityIdentifier("backup-import")
                        Text(tr("新自动备份使用本机密钥加密，仅可在本机恢复。")).font(.footnote)
                        if let url = retryBackup {
                            Button(tr("重试")) { selectedBackup = url }
                                .accessibilityIdentifier("backup-restore-retry")
                        }
                        if restored { Text(tr("恢复完成")).accessibilityIdentifier("backup-restored") }
                        if !missingSites.isEmpty {
                            Section(header: Text(tr("未安装站点的设置已保留，安装后自动恢复"))) {
                                ForEach(missingSites) { item in
                                    Button { reviewingSite=item } label:{
                                        HStack {Text(verbatim:item.id);Spacer();Text(tr("查看"))}
                                    }.accessibilityIdentifier("backup-review-"+item.id)
                                }
                            }
                        }
                        Section {
                            Picker(tr("自动备份"), selection: Binding(get: { hours }, set: { value in
                                change { try await session.updateBackupInterval(value) }
                            })) {
                                ForEach([0, 12, 24, 72, 168], id: \.self) { value in
                                    Text(tr([0:"关闭", 12:"每 12 小时", 24:"每天", 72:"每 3 天", 168:"每周"][value]!)).tag(value)
                                }
                            }.pickerStyle(.menu)
                            Picker(tr("保留份数"), selection: Binding(get: { copies }, set: { value in
                                change { try await session.updateBackupRetention(value) }
                            })) {
                                ForEach([1, 2, 3, 5, 10], id: \.self) { Text(String($0)).tag($0) }
                            }.pickerStyle(.menu)
                        }
                        Section(header: Text(tr("本机备份"))) {
                            ForEach(files, id: \.self) { url in
                                VStack(alignment: .leading) {
                                    Text(url.lastPathComponent).textSelection(.enabled)
                                    HStack {
                                        FileShareButton(url: url, label: tr("分享"))
                                        Button(tr("从此备份恢复")) { selectedBackup = url }
                                            .accessibilityIdentifier("backup-restore-" + url.lastPathComponent)
                                        Button(tr("删除"), role: .destructive) { removing = url }
                                            .accessibilityIdentifier("backup-delete-" + url.lastPathComponent)
                                    }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }.disabled(busy)
                    if busy { ProgressView().padding(.horizontal) }
                    if failed { Text(tr("操作失败，请重试")).padding(.horizontal) }
                    if let message { Text(tr(message)).padding(.horizontal) }
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 340)
                #endif
                .interactiveDismissDisabled(busy)
                .sheet(item:$reviewingSite){item in
                    RestoredSiteReviewPage(item:item,session:session,tr:tr,close:{reviewingSite=nil},
                      resolved:{missingSites.removeAll{$0.id==item.id};reviewingSite=nil}).id(item.id)
                }
                .task { do { try await refresh() } catch { failed = true } }
                .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "parkbak") ?? .data]) { result in
                    switch result {
                    case .success(let url): selectedBackup = url
                    case .failure(let error):
                        if (error as NSError).code != NSUserCancelledError { failed = true }
                    }
                }
                .alert(tr("删除备份？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { url in
                    Button(tr("删除"), role: .destructive) { change { try await session.deleteBackup(url) } }
                    Button(tr("取消"), role: .cancel) {}
                } message: { Text($0.lastPathComponent) }
                .sheet(isPresented: Binding(get: { selectedBackup != nil }, set: { if !$0 { selectedBackup = nil } }),
                       onDismiss: { password = "" }) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(tr("恢复备份？")).font(.headline)
                        Text(verbatim: selectedBackup?.lastPathComponent ?? "")
                        Text(tr("备份会与当前数据合并：收藏与进度保留合并规则，设置会被覆盖；如果包含登录与确认状态，也会替换对应站点的当前会话。"))
                        SecureField(tr("备份密码（本机或未加密备份留空）"), text: $password)
                        HStack {
                            Button(tr("取消"), role: .cancel) { selectedBackup = nil }
                            Spacer()
                            Button(tr("恢复")) {
                                guard let url = selectedBackup else { return }
                                selectedBackup = nil
                                restore(url, password: password.isEmpty ? nil : password)
                            }.accessibilityIdentifier("backup-restore-confirm")
                        }
                    }.padding()
                    #if os(macOS)
                    .frame(minWidth: 380, minHeight: 240)
                    #endif
                }
                .sheet(isPresented: $creating, onDismiss: { password = ""; confirmation = "" }) {
                    VStack(alignment: .leading) {
                        Text(tr("备份内容")).font(.headline)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Toggle(tr("书库"), isOn: $library)
                                Toggle(tr("应用设置"), isOn: $settings)
                                Toggle(tr("站点列表与站点设置"), isOn: $sources)
                                Toggle(tr("站点登录与确认状态"), isOn: $credentials).disabled(!sources)
                                if credentials { Text(tr("包括 Cookie、令牌、私有数据和敏感请求头。部分站点可能需要重新验证。")).font(.footnote) }
                                Toggle(tr("密码加密"), isOn: $encrypt).disabled(credentials)
                                if encrypt {
                                    Text(tr("请妥善保管密码，遗失后无法恢复备份。")).font(.footnote)
                                    SecureField(tr("备份密码"), text: $password)
                                    SecureField(tr("确认备份密码"), text: $confirmation)
                                    if !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8) {
                                        Text(tr("两次输入的密码不一致")).foregroundColor(.red)
                                    }
                                } else {
                                    Text(tr("未加密的备份可被他人直接读取。")).foregroundColor(.red)
                                }
                            }
                        }
                        HStack {
                            Button(tr("取消"), role: .cancel) { creating = false }
                            Spacer()
                            Button(tr("创建备份")) {
                                let secret = encrypt ? password : nil
                                creating = false
                                change { try await session.createBackup(library: library, settings: settings, sources: sources,
                                                                         credentials: credentials, password: secret) }
                            }.disabled((!library && !settings && !sources) ||
                                      (encrypt && (password.isEmpty || !password.utf8.elementsEqual(confirmation.utf8))))
                                .accessibilityIdentifier("backup-create-confirm")
                        }
                    }.padding()
                    .onChange(of: sources) { if !$0 { credentials = false } }
                    .onChange(of: credentials) { if $0 { encrypt = true } }
                    #if os(macOS)
                    .frame(minWidth: 380, minHeight: 330)
                    #endif
                }
            }
    }
}

private extension Notification.Name {
    static let parkComicImageOptions = Notification.Name("park.comic.image-options.changed")
}
@MainActor private struct AppleReaderImageSettings:View {
    let session:ProgressSession
    let tr:(String)->String
    @State private var concurrency=6
    @State private var preload=4
    @State private var clean=false
    @State private var confirm=false
    @State private var busy=false
    @State private var ready=false
    @State private var failed=false
    @State private var retry=0
    private enum Change {case concurrency(Int),preload(Int),deleteRead(Bool)}
    private func save(_ change:Change) {
        guard ready,!busy else{return}
        busy=true
        Task {
            defer {busy=false}
            do{
                switch change {
                case .concurrency(let n):try await session.setReaderImageConcurrency(n);concurrency=n
                case .preload(let n):try await session.setReaderPreloadPages(n);preload=n
                case .deleteRead(let b):try await session.setDeleteAfterRead(b);clean=b
                }
                failed=false
                NotificationCenter.default.post(name:.parkComicImageOptions,object:nil)
            }catch{failed=true}
        }
    }
    var body:some View {
        Section(header:Text(tr("阅读设置"))) {
            Stepper(tr("每个站点的图片并发数")+" · "+String(concurrency),
                value:Binding(get:{concurrency},set:{save(.concurrency($0))}),in:2...12)
                .disabled(busy || !ready)
            Stepper(tr("预加载页数")+" · "+String(preload),
                value:Binding(get:{preload},set:{save(.preload($0))}),in:0...10)
                .disabled(busy || !ready)
            Toggle(tr("读完后删除"),isOn:Binding(get:{clean},set:{value in
                if value {confirm=true} else{save(.deleteRead(false))}
            })).disabled(busy || !ready)
            Text(tr("章节被标记为已读后删除它的下载（本地导入的作品除外）")).font(.caption)
            if failed {Button(tr("重试")){retry += 1}}
        }.confirmationDialog(tr("读完后删除"),isPresented:$confirm,titleVisibility:.visible) {
            Button(tr("读完后删除"),role:.destructive){save(.deleteRead(true))}
            Button(tr("取消"),role:.cancel){}
        }message:{Text(tr("章节被标记为已读后删除它的下载（本地导入的作品除外）"))}
        .onReceive(NotificationCenter.default.publisher(for:.parkComicImageOptions)){_ in retry += 1}
        .task(id:retry){
            do{let opt=try await session.readerImageOptions();try Task.checkCancellation()
                concurrency=opt.concurrency;preload=opt.preload;clean=opt.deleteAfterRead;ready=true;failed=false
            }catch{if !Task.isCancelled{failed=true}}
        }
    }
}

@MainActor private struct AppleStorageSettings: View {
    let session: ProgressSession
    let tr: (String) -> String
    @EnvironmentObject private var downloads: DownloadQueue
    @State private var confirming = false
    @State private var clearHome: Bool?
    @State private var choosingSite = false
    @State private var sites: [ProgressSession.ManagedSite] = []
    @State private var chosen = ""
    @State private var busy = false
    @State private var feedback = ""

    private func perform(_ operation: @escaping () async throws -> String) {
        guard !busy else { return }
        busy = true
        feedback = ""
        Task {
            defer { busy = false }
            do { feedback = try await operation() }
            catch { feedback = tr("保存失败，请重试") }
        }
    }

    var body: some View {
        Section(header: Text(tr("存储空间"))) {
            ForEach([true, false], id: \.self) { home in
                Button { clearHome = home } label: {
                    Label(tr(home ? "主页数据缓存" : "媒体缓存"), systemImage: home ? "house" : "photo.on.rectangle")
                }
            }.confirmationDialog(tr(clearHome == true ? "主页数据缓存" : "媒体缓存"),
                isPresented: Binding(get: { clearHome != nil }, set: { if !$0 { clearHome = nil } }),
                presenting: clearHome) { home in
                    Button(tr("清除"), role: .destructive) {
                        perform {
                            try await session.clearCache(home: home)
                            NotificationCenter.default.post(name: .parkPreviewReset, object: nil)
                            return tr("缓存已清除")
                        }
                    }
                    Button(tr("取消"), role: .cancel) {}
                }
            Button(tr("删除已读章节的下载")) { confirming = true }
                .alert(tr("删除已读章节的下载"), isPresented: $confirming) {
                    Button(tr("取消"), role: .cancel) {}
                    Button(tr("删除"), role: .destructive) {
                        perform {
                            let count = try await downloads.removeRead(fallback: session)
                            return tr("已删除 {value0} 个章节").replacingOccurrences(of: "{value0}", with: String(count))
                        }
                    }
                } message: { Text(tr("只删除标记为已读的漫画章节，本地导入不受影响")) }
            Button(tr("清除某个站点的 Cookie")) {
                perform {
                    guard let library = InstalledSources.library else { throw SiteReadError.malformed }
                    sites = try await session.managedSites(library)
                    chosen = ""
                    choosingSite = true
                    return ""
                }
            }
            .parkPanel(isPresented: $choosingSite) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(tr("清除哪个站点的 Cookie？")).font(.headline)
                    Picker(tr("站点"), selection: $chosen) {
                        Text(verbatim: "—").tag("")
                        ForEach(sites) { site in Text(site.name).tag(site.id) }
                    }.pickerStyle(.menu)
                    HStack {
                        Button(tr("取消")) { choosingSite = false }
                        Button(tr("清除"), role: .destructive) {
                            let selected = sites.first { $0.id == chosen }
                            guard let selected, let library = InstalledSources.library else { return }
                            choosingSite = false
                            perform {
                                try await session.clearCookies(library, source: selected.id)
                                NotificationCenter.default.post(name: .parkPreviewReset, object: nil)
                                return tr("已清除 {value0} 的 Cookie").replacingOccurrences(of: "{value0}", with: selected.name)
                            }
                        }.disabled(chosen.isEmpty)
                    }
                }.padding()
            }
            if !feedback.isEmpty { Text(feedback) }
        }.disabled(busy)
    }
}

private struct AppleSettingsForm<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        ScrollView {
            Form(content: content).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        #else
        Form(content: content)
        #endif
    }
}

@MainActor private struct AppleSettingsPanel: View {
    @ObservedObject var access: LibraryAccess
    let session: ProgressSession?
    let scheduledBackupFailed: Bool
    let back: () -> Void
    private let allCategories = Set(appleCategoryOptions.map { $0.id })
    private var categories: Set<String> {
        guard let saved = access.privacy?.homeCategories, !saved.isEmpty else { return allCategories }
        return Set(saved)
    }
    @AppStorage("park.autoPage") private var autoPage = true
    @State private var showingShield = false
    @State private var settingsQuery = ""
    @State private var openedGroups = Set<String>()
    private func expanded(_ key:String) -> Binding<Bool> {
        Binding(get:{ !settingsQuery.isEmpty || openedGroups.contains(key) },set:{ open in
            if open { openedGroups.insert(key) } else { openedGroups.remove(key) }
        })
    }
    private func matches(_ labels: String...) -> Bool {
        let word = settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return word.isEmpty || labels.contains { access.tr($0).localizedCaseInsensitiveContains(word) }
    }
    @AppStorage(ParkDensity.key) private var density = ParkDensity.standard.rawValue
    @State private var editProxy = false
    @State private var dictionaries = false
    @State private var searchTranslationSettings=false
    @State private var shortVideoSettings = false
    @State private var runtimeLog = false
    @State private var subscriptionSettings = false
    @State private var proxy = ""
    @State private var invalidProxy = false
    #if os(macOS)
    @State private var displaySettingsFailed = false
    #endif

    private let accents: [(UInt32,String)] = [
        (0xFFC96442,"陶土"),(0xFFB8862F,"琥珀"),(0xFF5F8A62,"青苔"),(0xFF4F6FB8,"靛蓝"),(0xFF8A5C9E,"梅紫"),(0xFFC25878,"樱粉")
    ]


    #if os(iOS)
    @Environment(\.parkStack) private var nativeBar
    #else
    private var nativeBar: Bool { false }
    #endif
    var body: some View {
        AppleSettingsForm {
            if !nativeBar {
                HStack {
                    ParkBack(title: access.tr("返回"), action: back)
                    Text(access.tr("应用设置")).font(.title2.bold())
                }
            }
            ParkLocalSearch(text: $settingsQuery, prompt: access.tr("搜索"), tr: access.tr)
            if matches("外观", "主题", "强调色", "屏幕刷新率", "信息密度") {
            Section(header: Text(access.tr("外观"))) {
                Picker(access.tr("信息密度"), selection: $density) {
                    ForEach(ParkDensity.allCases, id: \.rawValue) { item in
                        Text(access.tr(item.label)).tag(item.rawValue)
                    }
                }.pickerStyle(.menu)
                Picker(access.tr("主题"), selection: Binding(get: { access.privacy?.themeMode ?? 0 }, set: { mode in
                    Task { await access.updatePreference("themeMode", json: String(mode)) }
                })) {
                    Text(access.tr("跟随系统")).tag(0); Text(access.tr("浅色")).tag(1); Text(access.tr("深色")).tag(2)
                }.pickerStyle(.menu).accessibilityIdentifier("settings-theme")
                Picker(access.tr("强调色"), selection: Binding(get: { access.privacy?.seedColor }, set: { selected in
                    if let selected { Task { await access.updatePreference("seedColor", json: String(selected)) } }
                })) {
                    if access.privacy?.seedColor == nil { Text(access.tr("跟随系统")).tag(UInt32?.none) }
                    if let saved = access.privacy?.seedColor, !accents.contains(where: { $0.0 == saved }) {
                        Text(access.tr("当前")).tag(Optional(saved))
                    }
                    ForEach(accents, id: \.0) { color, name in
                        Label { Text(access.tr(name)) } icon: { Circle().fill(Color(parkRGB: color)).frame(width: 12,height: 12) }
                            .tag(Optional(color))
                    }
                }.pickerStyle(.menu).accessibilityIdentifier("settings-accent")
            }
            #if os(macOS)
            Section {
                Button(access.tr("屏幕刷新率")) {
                    guard let panel = FileManager.default.urls(for: .preferencePanesDirectory, in: .systemDomainMask).first else {
                        displaySettingsFailed = true
                        return
                    }
                    displaySettingsFailed = !NSWorkspace.shared.open(panel.appendingPathComponent("Displays.prefPane"))
                }
                if displaySettingsFailed { Text(access.tr("无法打开链接")) }
            }
            #endif
            }
            if matches("浏览器安全中心", "隐私与安全", "应用锁", "安全屏幕", "模糊封面", "订阅通知", "通知显示预览") {
            Section(header: Text(access.tr("隐私与安全"))) {
                #if os(iOS)
                Button { showingShield = true } label: {
                    Label(access.tr("浏览器安全中心"), systemImage: "checkmark.shield")
                }.parkPanel(isPresented:$showingShield) {
                    NavigationView { ShieldCenter(tr:access.tr) }.navigationViewStyle(.stack)
                }
                #endif
                Toggle(access.tr("模糊封面"), isOn: Binding(
                    get: { access.privacy?.blurCovers == true },
                    set: { value in Task { await access.updatePrivacy("blurCovers", enabled: value) } }
                ))
                Toggle(access.tr("安全屏幕"), isOn: Binding(
                    get: { access.privacy?.secureScreen == true },
                    set: { value in Task { await access.updatePrivacy("secureScreen", enabled: value) } }
                ))
                Toggle(access.tr("应用锁"), isOn: Binding(
                    get: { access.privacy?.appLock == true },
                    set: { value in Task { await access.updatePrivacy("appLock", enabled: value) } }
                ))
                if access.privacy?.appLock == true {
                    Picker(access.tr("离开多久后重新锁定"), selection: Binding(
                        get: { access.privacy?.appLockAfter ?? 0 },
                        set: { seconds in Task { await access.updatePreference("appLockAfter", json: String(seconds)) } }
                    )) {
                        Text(access.tr("立即")).tag(0)
                        Text(access.tr("1 分钟")).tag(60)
                        Text(access.tr("5 分钟")).tag(300)
                        Text(access.tr("15 分钟")).tag(900)
                    }.pickerStyle(.menu)
                }
                Toggle(access.tr("订阅通知"), isOn: Binding(
                    get: { access.privacy?.subscriptionNotifications == true },
                    set: { value in Task { await access.updatePrivacy("subscriptionNotifications", enabled: value) } }
                ))
                Toggle(access.tr("通知显示预览"), isOn: Binding(
                    get: { access.privacy?.subscriptionNotificationPreview == true },
                    set: { value in Task { await access.updatePrivacy("subscriptionNotificationPreview", enabled: value) } }
                ))
            }
            }
            if matches("订阅与通知") {
            if session != nil {
                Section(header: Text(access.tr("订阅与通知"))) {
                    Button(access.tr("订阅与通知设置")) { subscriptionSettings = true }
                }
            }
            }
            if matches("网络", "HTTP 代理", "自动加载下一页","省流量模式") {
            Section {
                DisclosureGroup(access.tr("网络"),isExpanded:expanded("网络")) {
                Toggle(access.tr("自动加载下一页"),isOn:$autoPage)
                Picker(access.tr("省流量模式"), selection: Binding(
                    get: { access.privacy?.savingMode ?? .off },
                    set: { (mode: DataSavingMode) in
                        Task { await access.updatePreference("dataSavingMode", json: "\"\(mode.rawValue)\"") }
                    })) {
                    Text(access.tr("关闭")).tag(DataSavingMode.off)
                    Text(access.tr("普通省流")).tag(DataSavingMode.standard)
                    Text(access.tr("超级省流")).tag(DataSavingMode.searchOnly)
                }.pickerStyle(.menu).disabled(access.busy)
                Button(access.tr("HTTP 代理")) {
                    proxy = access.privacy?.proxy ?? ""
                    invalidProxy = false
                    editProxy = true
                }
                let stored = access.privacy?.proxy ?? ""
                Text(stored.isEmpty ? access.tr("未设置（使用系统网络 / VPN）") :
                    ProgressSession.proxySummary(stored) ?? access.tr("代理地址格式无效，请填写主机:端口")).font(.caption)
                }
            }
            }
            if matches("存储空间", "媒体缓存", "主页数据缓存", "备份与恢复", "删除已读章节的下载") {
            if let session {
                Section(header: Text(access.tr("媒体缓存"))) {
                    let limit = access.privacy?.cacheLimitMb ?? 1024
                    Picker(access.tr("媒体缓存"), selection: Binding(get: { limit }, set: { value in
                        Task { await access.updatePreference("cacheLimitMb", json: String(value)) }
                    })) {
                        ForEach(Array(Set([0, 128, 256, 512, 1024, 2048, 4096, limit])).sorted(), id: \.self) { n in
                            Text("\(n) MB").tag(n)
                        }
                    }
                }
                AppleReaderImageSettings(session:session,tr:access.tr)
                AppleStorageSettings(session: session, tr: access.tr)
                AppleBackupSettings(session: session, tr: access.tr) { await access.load(afterRestore: true) }
                if scheduledBackupFailed { Text(access.tr("导出失败，请重试")) }
            }
            }
            if matches("语言", "界面语言") {
            Section(header: Text(access.tr("语言"))) {
                Picker(access.tr("界面语言"), selection: Binding(
                    get: { access.privacy?.language.flatMap { $0 == "system" ? nil : $0 } ?? "" },
                    set: { value in
                        guard let encoded = try? JSONEncoder().encode(value) else { return }
                        Task { await access.updatePreference("language", json: String(decoding: encoded, as: UTF8.self)) }
                    }
                )) {
                    Text(access.tr("跟随系统")).tag("")
                    Text("简体中文").tag("zh-Hans")
                    Text("繁體中文").tag("zh-Hant")
                    Text("English").tag("en")
                    Text("日本語").tag("ja")
                    Text("한국어").tag("ko")
                    Text("Español").tag("es")
                    Text("Русский").tag("ru")
                    Text("العربية").tag("ar")
                }.pickerStyle(.menu).accessibilityIdentifier("settings-language")
            }
            }
            if matches("内容翻译", "自动翻译可见内容", "官方标签翻译包", "翻译包管理") {
            if session != nil, InstalledSources.library != nil {
                Section {
                    DisclosureGroup(access.tr("内容翻译"),isExpanded:expanded("内容翻译")) {
                    Button(access.tr("目标语言")){searchTranslationSettings=true}
                    Toggle(access.tr("自动翻译可见内容"), isOn: Binding(get: { access.privacy?.autoTranslateContent == true }, set: { active in
                        Task { await access.updatePreference("autoTranslateContent", json: String(active)) }
                    }))
                    Text(access.tr("翻译时，所选标题、简介、标签、评论、正文、字幕、弹幕及搜索词会发送给 Google 翻译。已命中当前语言词包的内容不发送；账号凭据、Cookie 和阅读记录不作为翻译数据发送。")).font(.caption)
                    }
                }
                Section(header: Text(access.tr("官方标签翻译包"))) {
                    Button(access.tr("翻译包管理")) { dictionaries = true }
                }
            }
            }
            if matches("短视频","短视频设置"), session != nil, InstalledSources.library != nil {
                Section(header: Text(access.tr("短视频"))) {
                    Button(access.tr("短视频设置")) { shortVideoSettings = true }
                }
            }
            if matches("关于","运行日志"), session != nil {
                Section(header: Text(access.tr("关于"))) {
                    Button(access.tr("运行日志")) { runtimeLog = true }.accessibilityIdentifier("settings-runtime-log")
                }
            }
            if matches("首页兴趣") {
            Section {
                DisclosureGroup(access.tr("首页兴趣"),isExpanded:expanded("首页兴趣")) {
                ForEach(appleCategoryOptions) { option in
                    Toggle(access.tr(option.label), isOn: Binding(
                        get: { categories.contains(option.id) },
                        set: { enabled in
                            var selected = categories
                            if enabled { selected.insert(option.id) }
                            else { selected.remove(option.id) }
                            guard !selected.isEmpty,
                                  let data = try? JSONEncoder().encode(selected == allCategories ? [] : selected.sorted()) else { return }
                            Task { await access.updatePreference("homeCategories", json: String(decoding: data, as: UTF8.self)) }
                        }
                    )).disabled(categories.count == 1 && categories.contains(option.id))
                }
                }
            }
            }
            if access.failed { Text(access.tr("保存失败，请重试")) }
        }
        .disabled(access.busy)
        .parkPanel(isPresented: $subscriptionSettings) {
            if let session {
                SubscriptionPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                    tr: access.tr, back: { subscriptionSettings = false }, fromSettings: true).environment(\.parkStack, false)
                #if os(macOS)
                .frame(minWidth: 460, minHeight: 390)
                #endif
            }
        }
        .sheet(isPresented:$searchTranslationSettings){
          if let session{SearchTranslationPanel(session:session,library:nil,original:nil,tr:access.tr,close:{searchTranslationSettings=false},accepted:{_ in})}
        }
        .sheet(isPresented: $dictionaries) {
            if let session, let library = InstalledSources.library {
                AppleTagPacks(session: session, library: library, initialLocale: access.locale, tr: access.tr)
            }
        }
        .sheet(isPresented: $shortVideoSettings) {
            if let session { ShortVideoSettings(session: session, tr: access.tr, close: { shortVideoSettings = false }) }
        }
        .sheet(isPresented: $runtimeLog) {
            if let session { AppleRuntimeLogPage(session: session, tr: access.tr) }
        }
        .sheet(isPresented: $editProxy) {
            VStack(alignment: .leading, spacing: 12) {
                Text(access.tr("HTTP 代理")).font(.headline)
                TextField(access.tr("填写代理主机:端口，留空表示不使用"), text: $proxy)
                    .accessibilityIdentifier("proxy-address")
                    .textFieldStyle(.roundedBorder).onChange(of: proxy) { _ in invalidProxy = false }
                if invalidProxy { Text(access.tr("代理地址格式无效，请填写主机:端口")) }
                if access.failed { Text(access.tr("保存失败，请重试")) }
                HStack {
                    Button(access.tr("取消")) { editProxy = false }
                    Button(access.tr("保存")) {
                        let value = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard value.isEmpty || ProgressSession.proxySummary(value) != nil else { invalidProxy = true; return }
                        Task {
                            guard let encoded = try? JSONEncoder().encode(value) else { return }
                            await access.updatePreference("proxy", json: String(decoding: encoded, as: UTF8.self))
                            if !access.failed { editProxy = false }
                        }
                    }
                }
            }.padding().disabled(access.busy).interactiveDismissDisabled(access.busy).parkSheet(compact:true)
        }
    }
}

@MainActor private struct AppleOnboardingPanel: View {
    @ObservedObject var access: LibraryAccess
    let confirmingAge: Bool
    @State private var choosingInterests = false
    @State private var categories: Set<String>
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 162
    @ScaledMetric(relativeTo: .body) private var actionWidth: CGFloat = 360
    private var step: Int { confirmingAge ? 1 : (choosingInterests ? 3 : 2) }
    private var allSelected: Bool { categories.count == appleCategoryOptions.count }

    init(access: LibraryAccess, confirmingAge: Bool = false) {
        self.access = access
        self.confirmingAge = confirmingAge
        let all = Set(appleCategoryOptions.map(\.id))
        let saved = all.intersection(access.privacy?.homeCategories ?? [])
        _categories = State(initialValue: saved.isEmpty ? all : saved)
    }

    private func complete(_ selected: Set<String>) {
        Task {
            await access.finishOnboarding(categories: selected, secureScreen: access.privacy?.secureScreen == true,
                                          blurCovers: access.privacy?.blurCovers == true)
        }
    }

    private func privacyToggle(_ title: String, key: String, enabled: Bool) -> some View {
        Toggle(access.tr(title), isOn: Binding(
            get: { enabled },
            set: { value in Task { await access.updatePrivacy(key, enabled: value) } }
        ))
        .toggleStyle(.switch)
        .frame(minHeight: 44)
    }

    private func interests(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(access.tr("发现页会为这些分类放上书架。所有分类仍可在发现页顶部切换。"))
                .foregroundColor(.secondary)
            HStack(spacing: 16) {
                Button(access.tr(allSelected ? "取消全选" : "全选")) {
                    categories = allSelected ? [] : Set(appleCategoryOptions.map(\.id))
                }
                Text(access.tr("已选 {count}").replacingOccurrences(of: "{count}", with: String(categories.count)))
                    .foregroundColor(.secondary)
            }
            .frame(minHeight: 44)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(columnWidth, max(1, width - 40))), spacing: 10)], spacing: 10) {
                ForEach(appleCategoryOptions) { option in
                    let selected = categories.contains(option.id)
                    Button {
                        if selected { categories.remove(option.id) }
                        else { categories.insert(option.id) }
                    } label: {
                        Text(access.tr(option.label))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundColor(selected ? Color.accentColor : Color.primary)
                            .background(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.1),
                                        in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func content(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            let progress = access.tr("第 {value0} 步，共 {value1} 步")
                .replacingOccurrences(of: "{value0}", with: String(step))
                .replacingOccurrences(of: "{value1}", with: "3")
            ProgressView(value: Double(step), total: 3) {
                Text(progress).font(.subheadline).foregroundColor(.secondary)
            }
            Text(confirmingAge ? "HentaiPark" : access.tr(choosingInterests ? "感兴趣的分类" : "隐私偏好"))
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if confirmingAge {
                Text(access.tr("这里的内容来自第三方站点，可能包含成人内容。继续前请确认：你已年满 18 周岁（或所在地区的法定成年年龄），并且在你所在的地区浏览此类内容是合法的。"))
                Text(access.tr("应用本身不存放内容，作品都来自你启用的站点。")).foregroundColor(.secondary)
            } else if choosingInterests {
                interests(width: width)
            } else {
                VStack(spacing: 8) {
                    privacyToggle("模糊封面", key: "blurCovers", enabled: access.privacy?.blurCovers == true)
                    Divider()
                    privacyToggle("安全屏幕", key: "secureScreen", enabled: access.privacy?.secureScreen == true)
                    Divider()
                    privacyToggle("应用锁", key: "appLock", enabled: access.privacy?.appLock == true)
                }
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(20)
        .frame(maxWidth: .infinity)
    }

    private var primary: some View {
        Button {
            if confirmingAge { Task { await access.load(confirmAge: true) } }
            else if choosingInterests { complete(allSelected ? [] : categories) }
            else { choosingInterests = true }
        } label: {
            Text(access.tr(confirmingAge ? "我已成年，继续" : (choosingInterests ? "完成设置" : "下一步")))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderedProminent)
        .disabled(choosingInterests && categories.isEmpty)
        #if os(macOS)
        .parkDefaultAction(choosingInterests)
        #endif
    }

    private var secondary: some View {
        HStack(spacing: 16) {
            Button(access.tr("返回")) { choosingInterests = false }
            Spacer(minLength: 0)
            Button(access.tr("跳过")) { complete([]) }
        }
        .frame(minHeight: 44)
    }

    private func footer(width: CGFloat) -> some View {
        VStack(spacing: 8) {
            if access.failed { Text(access.tr("保存失败，请重试")).foregroundColor(.red) }
            if choosingInterests && width < actionWidth + 40 {
                secondary
                primary
            } else {
                HStack(spacing: 16) {
                    if choosingInterests { secondary } else { Spacer(minLength: 0) }
                    primary.frame(maxWidth: 280)
                }
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        GeometryReader { geometry in
            let short = geometry.size.height < actionWidth * 0.72
            ScrollView {
                content(width: geometry.size.width)
                if short {
                    footer(width: geometry.size.width)
                }
            }
            .id(step)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !short {
                    VStack(spacing: 0) {
                        Divider()
                        footer(width: geometry.size.width)
                    }.background(.regularMaterial)
                }
            }
        }
        .disabled(access.busy)
        .environment(\.layoutDirection, access.locale == "ar" ? .rightToLeft : .leftToRight)
    }
}

@MainActor private struct FrequentSites: View {
    let session:ProgressSession
    let tr:(String)->String
    let edit:()->Void
    let open:(InstalledSite)->Void
    @Environment(\.usageAllowed) private var enabled
    @State private var rows=[InstalledSite]()
    @State private var failed=false
    @State private var retry=0
    @AppStorage("park.usage.hidden") private var hidden=""
    @AppStorage("park.usage.pinned") private var pin=""
    @AppStorage("park.frequent.mode") private var mode=1
    @AppStorage("park.frequent.limit") private var count=6
    var body:some View {
        Group {
            if enabled && !rows.isEmpty {
                Section(header:Text(tr("常用网站")).onLongPressGesture(perform:edit)) {
                    ParkFilterStrip {
                        ForEach(rows.prefix(count),id:\.key) { site in Button(site.name ?? site.key) { open(site) } }
                    }
                }
            }
            if enabled && failed { Button(tr("重试")) { retry += 1 } }
        }.task(id:"\(enabled)-\(retry)-\(hidden)-\(pin)-\(mode)") {
            failed=false
            if !enabled { rows=[] }
            guard enabled, let library=InstalledSources.library else { return }
            do {
                let sites=try await session.sites(library)
                let data=try await PersonalSites.shared.rows(days:30)
                let excluded=Set(hidden.split(separator:"\n").map(String.init))
                let sort = mode, pinned = pin
                let ranked=await Task.detached {
                    let available = Set(sites.filter { $0.enabled && $0.unavailable != true }.map(\.key)).subtracting(excluded)
                    let filtered = data.filter { available.contains($0.id) }
                    let ordered = sort == 2 ? filtered : SiteMetric.ranked(filtered,by:sort,now:Date().timeIntervalSince1970,browser:[],
                        noStars:Set(sites.filter { !$0.detail && !$0.album && !$0.nativeVideo }.map(\.key)),
                        noDownloads:Set(sites.filter { $0.mediaType == "live" || $0.mediaType == "onlineGame" }.map(\.key)))
                    return SiteMetric.display(ordered,pin:pinned,recent:sort == 2)
                }.value
                try Task.checkCancellation()
                let byKey=Dictionary(sites.filter { $0.enabled && $0.unavailable != true && !excluded.contains($0.key) }.map { ($0.key,$0) },uniquingKeysWith:{a,_ in a})
                rows=ranked.compactMap { byKey[$0.id] }
            } catch { if !Task.isCancelled { failed=true } }
        }
    }
}

private struct HomeBlocks:View {
    static let original="dhurlf"
    static func list(_ value:String)->[String] {
        HomePolicy.order(value)
    }
    @Binding var order:String
    @Binding var hidden:String
    let session:ProgressSession?
    @ObservedObject var access:LibraryAccess
    @Binding var refresh:Int
    @State private var limit=6
    @State private var width=128
    @State private var frequent=6
    @State private var frequentMode=1
    @State private var promote=true
    @State private var clearMuted=false
    @State private var ids=[String]()
    @State private var selected=Set<String>()
    @State private var dimension="all"
    @State private var media="all"
    @State private var saving=false
    @State private var saveFailed=false
    @State private var sources=[InstalledSite]()
    @State private var excludedSites=Set<String>()
    @State private var originalSites=Set<String>()
    @State private var sourceError=false
    let works:[LibraryWork]
    let privateMode:Bool
    let tr:(String)->String
    var editRequest=0
    @State private var editing=false
    @State private var confirming=false
    @State private var draft = HomePolicy.order("")
    @State private var excluded = Set<String>()
    @AppStorage("park.shortcuts.v1") private var shortcutData=Data()
    @State private var shortcuts=ShortcutLayout()
    @State private var undo: ([String],Set<String>,ShortcutLayout)?
    private let labels=["u":"常用网站","l":"稍后看","d":"搜索","r":"最近访问","h":"继续看","f":"推荐"]
    private func begin() { editing=true }
    private func prepareDraft() {
        let defaults=UserDefaults.standard
        limit=defaults.object(forKey:"park.preview.limit") as? Int ?? 6
        frequentMode=defaults.object(forKey:"park.frequent.mode") as? Int ?? 1
        frequent=defaults.object(forKey:"park.frequent.limit") as? Int ?? 6
        width=defaults.object(forKey:"park.preview.width") as? Int ?? 128
        promote=defaults.object(forKey:"park.promoteAuthors") as? Bool ?? true
        clearMuted=false; saveFailed=false; sources=[]; sourceError=false
        let prefs=access.privacy
        dimension=prefs?.homeDimension ?? "all"; media=prefs?.homeMedia ?? "all"
        ids=discoveryDomains(order:prefs?.domainOrder ?? [],dimension:"all",media:"all")
        selected=Set(prefs?.homeCategories ?? [])
        excludedSites=Set(prefs?.homeHiddenSources ?? [])
        originalSites=excludedSites
        shortcuts=ShortcutLayout.read(shortcutData)
        draft=Self.list(order)
        excluded=Set(draft.filter { hidden.contains($0) })
        undo=nil
    }
    private func save() {
        guard !saving,let session,let prefs=access.privacy,excluded.count < draft.count else { return }
        saving=true
        Task {
            defer { saving=false }
            do {
                let data=try JSONEncoder().encode(shortcuts)
                func write(_ key:String,_ values:[String]) async throws {
                    try await session.setPreference(key,json:String(decoding:try JSONEncoder().encode(values),as:UTF8.self))
                }
                let changed=originalSites.symmetricDifference(excludedSites)
                do {
                    if ids != (prefs.domainOrder ?? []) { try await write("domainOrder",ids) }
                    if selected != Set(prefs.homeCategories ?? []) { try await write("homeCategories",selected.sorted()) }
                    if dimension != prefs.homeDimension || media != prefs.homeMedia {
                        try await session.setDiscoveryScope(dimension:dimension,media:media)
                    }
                    for key in changed { _=try await session.setHomeSite(key,visible:!excludedSites.contains(key)) }
                    access.acceptHome(try await session.privacySettings())
                } catch {
                    try? await write("domainOrder",prefs.domainOrder ?? [])
                    try? await write("homeCategories",prefs.homeCategories ?? [])
                    try? await session.setDiscoveryScope(dimension:prefs.homeDimension ?? "all",media:prefs.homeMedia ?? "all")
                    for key in changed { _=try? await session.setHomeSite(key,visible:!originalSites.contains(key)) }
                    throw error
                }
                let defaults=UserDefaults.standard
                defaults.set(limit,forKey:"park.preview.limit")
                defaults.set(width,forKey:"park.preview.width")
                defaults.set(frequentMode,forKey:"park.frequent.mode")
                defaults.set(frequent,forKey:"park.frequent.limit")
                defaults.set(promote,forKey:"park.promoteAuthors")
                if clearMuted { defaults.set(Data(),forKey:"park.home.muted") }
                shortcutData=data; order=draft.joined(); hidden=excluded.sorted().joined()
                if !changed.isEmpty || ids != (prefs.domainOrder ?? []) || dimension != prefs.homeDimension || media != prefs.homeMedia { refresh += 1 }
                editing=false
            } catch { saveFailed=true }
        }
    }
    private var options: some View {
        Group {
            Section(header:Text(tr("首页兴趣"))) {
                Picker(tr("内容范围"),selection:$dimension) {
                    Text(tr("全部")).tag("all"); Text(tr("二次元")).tag("twoD"); Text(tr("三次元")).tag("threeD")
                }
                Picker(tr("媒体类型"),selection:$media) {
                    Text(tr("全部")).tag("all"); Text(tr("图片")).tag("image"); Text(tr("视频")).tag("video")
                    Text(tr("音频")).tag("voice"); Text(tr("其他")).tag("other")
                }
                if !privateMode { Toggle(tr("优先显示关注作者"),isOn:$promote) }
                DisclosureGroup(tr("分类")) {
                    Button(tr("全部")) { selected=[] }
                    ForEach(appleCategoryOptions) { item in
                        Toggle(tr(item.label),isOn:Binding(get:{selected.isEmpty || selected.contains(item.id)},set:{ on in
                            if selected.isEmpty { selected=Set(appleCategoryOptions.map(\.id)) }
                            if on { selected.insert(item.id) } else if selected.count>1 { selected.remove(item.id) }
                        }))
                    }
                }
                DisclosureGroup(tr("全部站点")) {
                    if sourceError { Text(tr("站点加载失败，请重试")) }
                    ForEach(sources) { site in
                        Toggle(site.name ?? site.key,isOn:Binding(get:{ !excludedSites.contains(site.key) },set:{ show in
                            if show { excludedSites.remove(site.key) } else { excludedSites.insert(site.key) }
                        }))
                    }
                }
            }
            Section(header:Text(tr("预览"))) {
                Stepper(tr("预览")+" · "+String(limit),value:$limit,in:2...12,step:2)
                Stepper(tr("图片")+" · "+String(width)+" pt",value:$width,in:112...192,step:16)
                if !privateMode {
                    Picker(tr("常用网站"),selection:$frequentMode) {
                        Text(tr("综合排行")).tag(0)
                        Text(tr("访问次数")).tag(1)
                        Text(tr("最近访问")).tag(2)
                    }
                    Stepper(tr("常用网站")+" · "+String(frequent),value:$frequent,in:2...12) }
                Toggle(tr("不感兴趣")+" · "+tr("重置"),isOn:$clearMuted)
                ForEach(ids,id:\.self) { id in
                    HStack {
                        Text(tr(appleCategoryOptions.first { $0.id == id }?.label ?? id))
                        Spacer()
                        if let i = ids.firstIndex(of:id) {
                            Button { ids.swapAt(i,i-1) } label: { Image(systemName:"arrow.up") }
                                .disabled(i==0).accessibilityLabel(tr("上移"))
                            Button { ids.swapAt(i,i+1) } label: { Image(systemName:"arrow.down") }
                                .disabled(i+1>=ids.count).accessibilityLabel(tr("下移"))
                        }
                    }.buttonStyle(.borderless)
                }.onMove { ids.move(fromOffsets:$0,toOffset:$1) }
            }
        }
    }
    var body:some View {
        Button(action:begin) { Label(tr("编辑"),systemImage:"slider.horizontal.3").labelStyle(.iconOnly).frame(minWidth:44,minHeight:44) }
        .buttonStyle(.borderless)
        .onLongPressGesture { begin() }
        .onChange(of:editRequest) { _ in begin() }
        .parkPanel(isPresented:$editing) {
            VStack {
                HStack {
                    Button(tr("取消")) { editing=false }
                    Spacer()
                    Text(tr("首页布局")).font(.headline)
                    Spacer()
                    Button(tr("完成"),action:save).disabled(excluded.count == draft.count || session == nil)
                }.padding()
                List {
                    Section(header:Text(tr("首页布局"))) {
                    ForEach(draft,id:\.self) { code in
                        Toggle(tr(labels[code] ?? ""),isOn:Binding(get:{ !excluded.contains(code) },set:{ visible in
                            undo=(draft,excluded,shortcuts)
                            if visible { excluded.remove(code) } else { excluded.insert(code) }
                        }))
                    }.onMove { indices,to in
                        undo=(draft,excluded,shortcuts)
                        draft.move(fromOffsets:indices,toOffset:to)
                    }
                    }
                    Section(header:Text(tr("快捷入口"))) {
                        Picker(tr("每行数量"), selection: $shortcuts.columns) {
                            Text(tr("自动")).tag(0)
                            ForEach(2...5, id: \.self) { count in Text(String(count)).tag(count) }
                        }.pickerStyle(.menu)
                        ForEach(shortcuts.order,id:\.self) { key in
                            if !privateMode || key != "网站排行" {
                                Toggle(tr(key),isOn:Binding(get:{ !shortcuts.hidden.contains(key) },set:{ show in
                                    undo=(draft,excluded,shortcuts)
                                    if show { shortcuts.hidden.remove(key) } else { shortcuts.hidden.insert(key) }
                                }))
                            }
                        }.onMove { indices,to in
                            undo=(draft,excluded,shortcuts)
                            shortcuts.order.move(fromOffsets:indices,toOffset:to)
                        }.moveDisabled(privateMode)
                    }
                    options
                    if saveFailed { Text(tr("保存失败，请重试")) }
                    if let previous=undo {
                        Button(tr("撤销")) { draft=previous.0; excluded=previous.1; shortcuts=previous.2; undo=nil }
                    }
                    Button(tr("重置")) { confirming=true }
                        .confirmationDialog(tr("首页布局"),isPresented:$confirming) {
                            Button(tr("重置"),role:.destructive) {
                                undo=(draft,excluded,shortcuts); draft=Self.list(Self.original); excluded=[]; shortcuts=ShortcutLayout()
                            }
                        }
                    if !privateMode {
                        Section(header:Text(tr("个人统计"))) {
                            Text(tr("收藏")+" · \(works.filter(\.favorite).count)")
                            Text(tr("已下载")+" · \(works.filter(\.downloaded).count)")
                            Text(tr("浏览历史")+" · \(works.filter{$0.historyMs != nil}.count)")
                        }
                        LocalSnapshot(tr:tr)
                    }
                }
                #if os(iOS)
                .environment(\.editMode,.constant(.active))
                #endif
            }.onAppear { prepareDraft() }.disabled(saving).interactiveDismissDisabled(saving)
            .task {
                guard let session, let library=InstalledSources.library else { return }
                do {
                    let all=try await session.sites(library)
                    let latest=try await session.privacySettings()
                    try Task.checkCancellation()
                    sources=all.filter { $0.entryFeed != nil }
                    excludedSites=Set(latest.homeHiddenSources ?? []); originalSites=excludedSites; sourceError=false
                } catch { sourceError=true }
            }
        }
    }
}

private struct LocalSnapshot:View {
    let tr:(String)->String
    private let keys=["park.blocks","park.hiddenBlocks","park.later.v1","park.home.muted","park.following","park.search.aliases","park.search.presets"]
    @AppStorage("park.snapshot.v1") private var snapshot=Data()
    @State private var restoring=false
    @State private var replacing=false
    private func save() {
        let defaults=UserDefaults.standard
        let values=defaults.dictionaryRepresentation().filter { keys.contains($0.key) }
        if let bytes=try? PropertyListSerialization.data(fromPropertyList:values,format:.binary,options:0) { snapshot=bytes }
    }
    var body:some View {
        Section(header:Text(tr("个人设置快照")),footer:Text(tr("仅保存在此设备"))) {
            Text(["首页布局","稍后看","关注作者","搜索"].map(tr).joined(separator:" · ")).font(.caption)
            Button(tr("备份")) { if snapshot.isEmpty { save() } else { replacing=true } }
                .confirmationDialog(tr("备份"),isPresented:$replacing) { Button(tr("备份"),role:.destructive) { save() } }
            if !snapshot.isEmpty {
                Button(tr("恢复")) { restoring=true }
                    .confirmationDialog(tr("个人设置快照"),isPresented:$restoring,titleVisibility:.visible) {
                        Button(tr("恢复"),role:.destructive) {
                            guard let values=try? PropertyListSerialization.propertyList(from:snapshot,format:nil) as? [String:Any],
                                  values.allSatisfy({keys.contains($0.key) && ($0.value is Data || $0.value is String)}) else { return }
                            for key in keys { UserDefaults.standard.set(values[key],forKey:key) }
                        }
                    }
                Button(tr("删除"),role:.destructive) { snapshot=Data() }
            }
        }
    }
}

@MainActor private struct RecentSites:View {
    let session:ProgressSession
    let tr:(String)->String
    let open:(InstalledSite)->Void
    @AppStorage("park.recentSites") private var ids=""
    @State private var removed=""
    @State private var sites=[InstalledSite]()
    var body:some View {
        Group {
            if !removed.isEmpty {
                Button(tr("最近访问")+" · "+tr("撤销")) {
                    var combined=ids.split(separator:"\n").map(String.init)
                    for id in removed.split(separator:"\n").map(String.init) where !combined.contains(id) { combined.append(id) }
                    ids=combined.prefix(10).joined(separator:"\n")
                    removed=""
                }.task(id:removed) {
                    do { try await Task.sleep(nanoseconds:6_000_000_000); removed="" } catch {}
                }
            }
            if !ids.isEmpty {
                Section(header:Text(tr("最近访问"))) {
                    ParkFilterStrip {
                        ForEach(sites,id:\.key) { site in Button(site.name ?? site.key) { open(site) } }
                        Button(tr("清空")) { removed=ids; ids=""; sites=[] }
                    }
                }
            }
        }.task(id:ids) {
            guard !ids.isEmpty,let library=InstalledSources.library,let all=try? await session.sites(library),!Task.isCancelled else { return }
            sites=ids.components(separatedBy:"\n").compactMap { id in all.first { $0.key==id && $0.enabled && $0.unavailable != true } }
        }
    }
}
