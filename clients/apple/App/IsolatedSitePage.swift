import ParkCore
import SwiftUI
import WebKit
import LocalAuthentication

#if os(iOS)
  typealias PlatformWebView = UIViewRepresentable
#else
  typealias PlatformWebView = NSViewRepresentable
#endif

@MainActor struct IsolatedSitePage: PlatformWebView {
  let policy: SitePagePolicy
  var originalSite: String? = nil
  var verification: VerificationWindow? = nil
  var controls: GamePageControls? = nil
  var browser: ParkBrowserHandle? = nil
  var suspended = false
  @Binding var ready: Bool
  @Binding var failed: Bool
  func makeCoordinator() -> Delegate {
    Delegate(policy: policy, originalSite: originalSite, controls: controls, verification: verification) { loaded, error in
      ready = loaded
      failed = error
    }
  }
  #if os(iOS)
    func makeUIView(context: Context) -> WKWebView {
      let web = context.coordinator.open()
      browser?.view = web
      web.allowsBackForwardNavigationGestures = browser != nil
      return web
    }
    func updateUIView(_ view: WKWebView, context: Context) {
      context.coordinator.setSuspended(suspended, view)
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Delegate) {
      coordinator.close(view)
    }
  #else
    func makeNSView(context: Context) -> WKWebView {
      let web = context.coordinator.open()
      browser?.view = web
      return web
    }
    func updateNSView(_ view: WKWebView, context: Context) {
      context.coordinator.setSuspended(suspended, view)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Delegate) {
      coordinator.close(view)
    }
  #endif

  @MainActor final class Delegate: NSObject, WKNavigationDelegate {
    let policy: SitePagePolicy
    let originalSite: String?
    let controls: GamePageControls?
    let verification: VerificationWindow?
    let state: (Bool, Bool) -> Void
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    private var active = true
    private var suspended = false
    func setSuspended(_ value: Bool, _ view: WKWebView) {
      guard active, value != suspended else { return }
      suspended = value
      if value { controls?.releaseKeys() }
      view.setAllMediaPlaybackSuspended(value, completionHandler: nil)
    }
    init(policy: SitePagePolicy, originalSite: String?, controls: GamePageControls?, verification: VerificationWindow?, state: @escaping (Bool, Bool) -> Void)
    {
      self.verification = verification
      self.originalSite = originalSite
      self.policy = policy
      self.controls = controls
      self.state = state
    }
    func open() -> WKWebView {
      let config = WKWebViewConfiguration()
      if case .game(let game) = policy, #available(iOS 17, macOS 14, *),
        let id = game.websiteDataIdentifier
      {
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
      } else if case .confirmation = policy, let originalSite {
        // 关联到站点的原站窗口共用同一分区。临时验证和无痕窗口不传入站点标识。
        config.websiteDataStore = SiteBrowserCookies.store(for: originalSite)
      } else {
        config.websiteDataStore = .nonPersistent()
      }
      #if os(iOS)
        config.allowsInlineMediaPlayback = true
      #endif
      config.preferences.javaScriptCanOpenWindowsAutomatically = false
      config.mediaTypesRequiringUserActionForPlayback = .all
      let view = WKWebView(frame: .zero, configuration: config)
      view.navigationDelegate = self
      Task { await prepare(view) }
      return view
    }
    private func prepare(_ view: WKWebView) async {
      guard active else { return }
      guard let url = policy.url, policy.permits(url) else {
        state(false, true)
        return
      }
      if case .game(let game) = policy {
        guard #available(iOS 17, macOS 14, *), let id = game.websiteDataIdentifier,
          view.configuration.websiteDataStore.identifier == id
        else {
          state(false, true)
          return
        }
      }
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: directory) else {
          throw SiteReadError.malformed
        }
        let json = try policy.resourceRules()
        let compiled: WKContentRuleList = try await withCheckedThrowingContinuation { result in
          store.compileContentRuleList(forIdentifier: "resources", encodedContentRuleList: json) {
            list, error in
            if let list {
              result.resume(returning: list)
            } else {
              result.resume(throwing: error ?? SiteReadError.malformed)
            }
          }
        }
        guard active else { return }
        view.configuration.userContentController.add(compiled)
        let request = try await verification?.prepare(view, url: url) ?? URLRequest(url: url)
        guard active else { return }
        view.load(request)
      } catch { if active { state(false, true) } }
    }
    func close(_ view: WKWebView) {
      active = false
      verification?.close()
      controls?.detach(view)
      view.navigationDelegate = nil
      view.stopLoading()
      view.pauseAllMediaPlayback(completionHandler: nil)
      view.configuration.userContentController.removeAllContentRuleLists()
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
    func webView(
      _ view: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      guard let frame = action.targetFrame, !action.shouldPerformDownload else {
        decisionHandler(.cancel)
        return
      }
      decisionHandler(
        policy.permits(action.request.url, subframe: !frame.isMainFrame) ? .allow : .cancel)
    }
    func webView(
      _ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
      decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
      if !response.isForMainFrame, response.response.url?.absoluteString == "about:blank",
        policy.permits(response.response.url, subframe: true)
      {
        decisionHandler(.allow)
        return
      }
      let bad =
        (response.response as? HTTPURLResponse).map { !(200..<400).contains($0.statusCode) } ?? true
      let permit =
        policy.permits(response.response.url, subframe: !response.isForMainFrame)
        && (!bad || verification != nil && (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "cf-mitigated") == "challenge")
        && response.canShowMIMEType
      if !permit && response.isForMainFrame { state(false, true) }
      decisionHandler(permit ? .allow : .cancel)
    }
    func webView(_ view: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
      controls?.detach(view)
      state(false, false)
    }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
      if active && policy.permits(view.url) { controls?.attach(view) }
      state(policy.permits(view.url), !policy.permits(view.url))
    }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      state(false, true)
    }
    func webView(
      _ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) { state(false, true) }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
      controls?.detach(view)
      state(false, true)
    }
  }
}

@MainActor final class ParkBrowserHandle: ObservableObject {
  weak var view: WKWebView?
}

#if os(iOS)
enum ParkWebAddress {
  static func valid(_ url: URL?) -> Bool {
    guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
          ShieldRules.publicHost(host), url.user == nil, url.password == nil, (url.port ?? 443) == 443 else { return false }
    return true
  }

  static func bookmark(_ url:URL)->String? {
    guard valid(url),let host=origin(url.absoluteString),url.path.count<=240,
      !url.path.contains("%"),!url.path.contains("@"),!url.path.contains("\\") else { return nil }
    let parts=url.path.split(separator:"/")
    let deny=["login","oauth","sign-in","signin","session","token","verify","account","callback","reset","auth","password","confirm","logout"]
    guard !parts.isEmpty,parts.allSatisfy({ part in
        part.count<=48 && !deny.contains(where:{part.lowercased().contains($0)}) &&
        part.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) &&
        part != "." && part != ".."
    }) else { return nil }
    return host.appendingPathComponent(url.path).absoluteString
  }
  // Keep only a public site origin. Never persist a login URL, query or fragment.
  static func origin(_ text: String) -> URL? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: value.contains("://") ? value : "https://" + value),
          valid(url), let host = url.host?.lowercased(), host.contains("."),
          !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
          host.split(separator: ".").last?.contains(where: \.isLetter) == true,
          host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
    else { return nil }
    return URL(string: "https://" + host + "/")
  }
}

@MainActor private final class SiteWindow: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
  private let shield = BrowserGuard.shared
  private var startup: Task<Void,Never>?
  private var mode = 1
  private var home = ""
  private var permitted = ""
  private var ephemeral = false
  @Published var bypass = false
  @Published var blocked = false
  var trusted:[String] { hosts.subtracting([home]).sorted() }
  func revoke(_ host:String) {
    hosts.remove(host)
    if host == permitted, let origin = URL(string:"https://"+home+"/") {
      permitted = home
      page?.stopLoading()
      page?.load(URLRequest(url:origin))
    }
  }
  private func stopUnsafe() {
    blocked = true
    if !ephemeral { shield.blocked += 1 }
    loading = false
    failure = "已阻止访问"
  }
  func webView(_ webView:WKWebView, requestMediaCapturePermissionFor origin:WKSecurityOrigin,
               initiatedByFrame frame:WKFrameInfo, type:WKMediaCaptureType,
               decisionHandler:@escaping (WKPermissionDecision)->Void) {
    if !ephemeral { shield.denied += 1 }
    decisionHandler(.deny)
  }
  func webView(_ webView:WKWebView, requestDeviceOrientationAndMotionPermissionFor origin:WKSecurityOrigin,
               initiatedByFrame frame:WKFrameInfo, decisionHandler:@escaping (WKPermissionDecision)->Void) {
    if !ephemeral { shield.denied += 1 }
    decisionHandler(.deny)
  }
  @Published var page: WKWebView?
  @Published var address: URL?
  @Published private(set) var displayed = false
  @Published var loading = false
  @Published var failure: String?
  @Published var pending: URL?
  @Published var slot = 1
  private var hosts = Set<String>()
  private var generation = UUID()
  private var confirmation: ((Bool) -> Void)?

  func answer(_ allow: Bool) {
    if !allow { loading = false }
    let action = confirmation
    confirmation = nil
    if allow, let host = pending?.host?.lowercased() {
      permitted = host
      if mode != 0 { hosts.insert(host) }
    } else if !allow && pending != nil && !ephemeral { shield.blocked += 1 }
    pending = nil
    action?(allow)
  }
  func close() {
    generation = UUID()
    startup?.cancel()
    startup = nil
    answer(false)
    page?.uiDelegate = nil
    page?.navigationDelegate = nil
    page?.stopLoading()
    page = nil
  }
  func start(_ url: URL, site: String?, slot: Int) {
    close()
    if self.slot != slot { bypass = false }
    self.slot = slot
    mode = shield.mode(site)
    if mode == 0 { bypass = false }
    ephemeral = site == nil || site.map { shield.lifetime($0) == -1 } == true
    blocked = false
    displayed = false
    address = url
    failure = nil
    guard !shield.cleaning, ParkWebAddress.valid(url), let host = url.host?.lowercased() else { stopUnsafe(); return }
    home = host
    permitted = host
    hosts = [host]
    let token = generation
    loading = true
    startup = Task { [weak self] in
      guard let self else { return }
      do {
        let config = WKWebViewConfiguration()
        try await shield.prepare(config,site:site,mode:mode,bypass:bypass)
        guard generation == token, !Task.isCancelled else { return }
        guard !shield.dangerous(host) else { stopUnsafe(); return }
        if let site, !ephemeral {
          shield.register(site,host:host)
          config.websiteDataStore = await shield.store(site,slot:slot)
        } else { config.websiteDataStore = .nonPersistent() }
        guard generation == token, !Task.isCancelled else { return }
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        let script = """
        (() => {
          const hide = (obj,key) => { try { Object.defineProperty(obj,key,{value:undefined,configurable:false}); } catch {} };
          for(const key of ['geolocation','clipboard','getUserMedia','webkitGetUserMedia','mediaDevices']) {
             hide(Navigator.prototype,key); hide(navigator,key);
          }
          hide(window,'Notification'); hide(window,'PushManager');
          const original = Document.prototype.execCommand;
          try {Object.defineProperty(Document.prototype,'execCommand',{value:function(c,...args){
            return /^(copy|cut|paste)$/i.test(String(c)) ? false : original.call(this,c,...args)
          }});} catch {}
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source:script,injectionTime:.atDocumentStart,forMainFrameOnly:false))
        let web = WKWebView(frame:.zero,configuration:config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        page = web
        web.load(URLRequest(url:url))
      } catch {
        if token == generation { loading = false; failure = "过滤规则加载失败"; blocked = true }
      }
    }
  }
  func clear(_ url: URL, site: String?) {
    guard let store = page?.configuration.websiteDataStore else { return }
    close()
    let token = generation
    loading = true
    store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.generation == token else { return }
        self.start(url, site: site, slot: self.slot)
      }
    }
  }

  func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler decide: @escaping (WKNavigationActionPolicy) -> Void) {
    let request = action.request
    guard web === page else { decide(.cancel); return }
    if !action.shouldPerformDownload, action.targetFrame?.isMainFrame == false,
       ["about","data","blob"].contains(request.url?.scheme ?? "") { decide(.allow); return }
    guard !action.shouldPerformDownload, let url = request.url, ParkWebAddress.valid(url),
          let host = url.host?.lowercased(), !shield.dangerous(host) else {
      if action.targetFrame?.isMainFrame != false { stopUnsafe() }
      decide(.cancel); return
    }
    if action.targetFrame?.isMainFrame == false { decide(.allow); return }
    let popup = action.targetFrame == nil
    guard !popup || (request.httpMethod == "GET" && action.navigationType == .linkActivated) else {
      if !ephemeral { shield.rejected += 1 }
      decide(.cancel); return
    }
    if popup {
      decide(.cancel)
      web.load(URLRequest(url:url))
      return
    }
    let current = address?.host?.lowercased() ?? home
    let allowed = mode == 0 ? host == current : hosts.contains(host)
    if allowed { permitted = host; decide(.allow) }
    else if confirmation == nil {
      pending = url
      confirmation = { allow in decide(allow ? .allow : .cancel) }
    } else { decide(.cancel) }
  }
  func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler decide: @escaping (WKNavigationResponsePolicy) -> Void) {
    guard web === page else { decide(.cancel); return }
    let url = response.response.url
    let host = url?.host?.lowercased() ?? ""
    let attachment = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField:"Content-Disposition")?
      .lowercased().contains("attachment") == true
    let document = ParkWebAddress.valid(url) && !shield.dangerous(host)
    let local = !response.isForMainFrame && ["data","about","blob"].contains(url?.scheme ?? "")
    let ok = !attachment && response.canShowMIMEType && (local || (document && (!response.isForMainFrame || host == permitted)))
    if !ok && response.isForMainFrame { stopUnsafe() }
    decide(ok ? .allow : .cancel)
  }
  func webView(_ web: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    loading = true; failure = nil
  }
  func webView(_ web: WKWebView, didCommit navigation: WKNavigation!) { address = web.url }
  func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
    guard web === page else { return }
    loading = false; address = web.url; displayed = true
  }
  func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    loading = false
    if (error as NSError).code != NSURLErrorCancelled { failure = "站点加载失败，请重试" }
  }
  func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    webView(web, didFailProvisionalNavigation: navigation, withError: error)
  }
  func webViewWebContentProcessDidTerminate(_ web: WKWebView) { failure = "站点加载失败，请重试"; loading = false }
}

private struct SiteSurface: UIViewRepresentable {
  let web: WKWebView
  func makeUIView(context: Context) -> WKWebView { web }
  func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor struct ParkOriginalPage: View {
  let url: URL
  let site: String?
  let tr: (String) -> String
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @AppStorage("shield.lock") private var lock = false
  @State private var unlocked = false
  @State private var captured = UIScreen.main.isCaptured
  @State private var context: LAContext?
  var body: some View {
    Group {
      if lock && !unlocked {
        VStack(spacing:20) {
          Button(tr("解锁")) {
            let auth = LAContext()
            context = auth
            Task {
              let ok = try? await auth.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:tr("浏览器锁"))
              if context === auth { unlocked = ok == true; context = nil }
            }
          }.disabled(context != nil)
          Button(tr("返回")) { dismiss() }
        }
      } else {
        SiteTabs(covered:phase != .active || captured,url:url,site:site,tr:tr)
      }
    }
    .onChange(of:phase) { value in
      if value == .background { context?.invalidate(); context = nil; unlocked = false }
    }
    .onReceive(NotificationCenter.default.publisher(for:UIScreen.capturedDidChangeNotification)) { _ in
      captured = UIScreen.main.isCaptured
    }
    .onReceive(NotificationCenter.default.publisher(for:.parkCloseWeb)) { _ in dismiss() }
  }
}

@MainActor private struct SiteTabs:View {
  let covered:Bool
  let url:URL
  let site:String?
  let tr:(String)->String
  @State private var tabs = [0]
  @State private var targets=[Int:URL]()
  @State private var selected = 0
  @State private var counter = 0
  @State private var closed:Int?
  @Environment(\.privacyObscured) private var hidden
  // Never duplicate a signed URL or replay a query. New pages use the original public origin.
  private var origin:URL? { ParkWebAddress.origin(url.absoluteString) }
  private func discardClosed() {
    if let id=closed { targets.removeValue(forKey:id) }
    closed=nil
  }
  private func add(_ url:URL) {
    guard tabs.count<4,ParkWebAddress.valid(url) else { return }
    if tabs.count == 3 { discardClosed() }
    counter += 1; targets[counter]=url; tabs.append(counter); selected=counter
  }
  var body:some View {
    ZStack {
      ForEach(tabs + (closed.map { [$0] } ?? []),id:\.self) { id in
        let destination=targets[id] ?? url
        let cross=destination.host?.lowercased() != url.host?.lowercased()
        let key=cross ? ParkWebAddress.origin(destination.absoluteString).map { "custom:"+$0.absoluteString } : site
        ProtectedSitePage(covered:covered || selected != id,url:destination,
                          site:site==nil ? nil : key,tr:tr,tabs:tabs,active:$selected,create:{
          if let home=ParkWebAddress.origin(destination.absoluteString) { add(home) }
        },openSite:add,names:tabs.map { (targets[$0] ?? url).host ?? "" },remove:{
          guard tabs.count > 1, let index=tabs.firstIndex(of:id) else { return }
          tabs.remove(at:index)
          if selected == id { selected = tabs[min(index,tabs.count-1)] }
          if let old=closed { targets.removeValue(forKey:old) }
          closed = site == nil ? nil : id
          if closed==nil { targets.removeValue(forKey:id) }
        },canRestore:closed != nil,restore:{ if let id = closed { tabs.append(id); selected = id; closed = nil } })
            .opacity(id == selected ? 1 : 0)
            .allowsHitTesting(id == selected && !hidden && !covered)
            .accessibilityHidden(id != selected)
      }
    }.onChange(of:covered) { if $0 { discardClosed() } }
    .onChange(of:hidden) { if $0 { discardClosed() } }
    .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in discardClosed() }
  }
}

@MainActor private struct ProtectedSitePage: View {

  let covered: Bool
  @Environment(\.openURL) private var openURL
  @State private var templates = false
  @AppStorage("park.custom.web.pages") private var pages=""
  @State private var candidatePage:String?
  @State private var confirmPage=false
  @AppStorage("park.custom.web.origins") private var bookmarks = ""
  @State private var security = false
  @State private var external = false
  @ObservedObject private var shield = BrowserGuard.shared

  let url: URL
  let site: String?
  let tr: (String) -> String
  @Environment(\.dismiss) private var dismiss
  @Environment(\.privacyObscured) private var hidden
  let tabs:[Int]
  @Binding var active:Int
  let create:()->Void
  let openSite:(URL)->Void
  let names:[String]
  let remove:()->Void
  let canRestore:Bool
  let restore:()->Void
  private var visitID: String {
    guard browser.displayed, !covered, !browser.blocked, browser.failure == nil,
          let site, let host=url.host?.lowercased(), browser.address?.host?.lowercased() == host else { return "" }
    if site.hasPrefix("custom:") && BrowserCatalog.hosts.contains(host) { return "web:" + host }
    return site.hasPrefix("custom:") ? "custom:" + host : site
  }
  @StateObject private var browser = SiteWindow()
  @State private var clearing = false
  @AppStorage("park.browser.profiles") private var profiles = Data()
  var body: some View {
    VStack(spacing: 4) {
      HStack {
        Button(tr("返回")) { dismiss() }
        Spacer()
        Menu {
          ForEach(Array(tabs.enumerated()),id:\.element) { index,id in
            Button { active = id } label: {
              Label("\(index+1) · "+names[index],systemImage:id == active ? "checkmark" : "square")
            }
          }
          Button(tr("新建")+" · "+tr("仅打开网站首页"),action:create).disabled(tabs.count>=4)
          if let site, shield.lifetime(site) != -1, tabs.count<4,!bookmarks.isEmpty {
            Menu(tr("自定义网站")) {
              ForEach(bookmarks.split(separator:"\n").map(String.init),id:\.self) { entry in
                if let home=ParkWebAddress.origin(entry), !shield.dangerous(home.host ?? "") {
                  Button(home.host ?? "") { openSite(home) }
                }
              }
            }
          }
          if canRestore && tabs.count < 4 { Button(tr("恢复")+" · "+tr("标签页"),action:restore) }
          if tabs.count > 1 { Button(tr("关闭"),role:.destructive,action:remove) }
        } label:{ Label(String(tabs.count),systemImage:"square.on.square") }
        Button { security = true } label: {
          Image(systemName:browser.blocked ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
            .foregroundColor(browser.blocked ? .red : browser.bypass || shield.mode(site) == 2 ? .orange : .green)
            .frame(width:36,height:44)
        }.accessibilityLabel(tr("浏览器安全中心"))
        Text(browser.address?.host ?? url.host ?? "").font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75)
        Spacer()
        if let site, shield.lifetime(site) != -1 {
          Menu {
            ForEach(1...3, id: \.self) { n in
              Button {
                var values = (try? JSONDecoder().decode([String:Int].self, from: profiles)) ?? [:]
                values[site] = n
                if let data = try? JSONEncoder().encode(values) { profiles = data }
                browser.start(url, site: site, slot: n)
              } label: {
                Label(tr("账号") + " \(n)", systemImage: n == browser.slot ? "checkmark.circle.fill" : "person.circle")
              }
            }
            Button(tr("清除"), role: .destructive) { clearing = true }
          } label: { Label("\(browser.slot)", systemImage: "person.circle") }
        } else { Text(tr("无痕模式")).font(.caption) }
      }.padding(.horizontal).frame(minHeight: 44)
      if browser.loading { ProgressView().progressViewStyle(.linear) }
      if let key = browser.failure {
        Text(tr(key)).font(.callout)
        Button(tr("重试")) { browser.start(url, site: site, slot: browser.slot) }
      }
      if let web = browser.page {
        SiteSurface(web:web).id(ObjectIdentifier(web))
          .modifier(VisitMeter(id: visitID))
      }
      else { Spacer() }
      HStack {
        Button { browser.page?.goBack() } label: { Image(systemName: "chevron.backward") }.disabled(browser.page?.canGoBack != true)
        Spacer()
        Button { browser.page?.goForward() } label: { Image(systemName: "chevron.forward") }.disabled(browser.page?.canGoForward != true)
        Spacer()
        Button { browser.page?.load(URLRequest(url: url)) } label: { Image(systemName: "house") }
        Spacer()
        Button { browser.page?.reload() } label: { Image(systemName: "arrow.clockwise") }
        Spacer()
        if let site, shield.lifetime(site) != -1, !browser.blocked,
          let origin = ParkWebAddress.origin((browser.address ?? url).absoluteString) {
          Menu {
            Button(tr("仅保存网站域名")+" · "+(origin.host ?? "")) {
              bookmarks = ([origin.absoluteString]+bookmarks.components(separatedBy:"\n").filter { !$0.isEmpty && $0 != origin.absoluteString }).joined(separator:"\n")
            }
            if let link=browser.address, let safe=ParkWebAddress.bookmark(link) {
              Button(tr("添加书签")+" · "+tr("当前页面")) { candidatePage=safe; confirmPage=true }
            }
            Button(tr("搜索模板")) { templates = true }
          } label: { Image(systemName:"ellipsis.circle") }
          .parkPanel(isPresented:$templates) {
            SearchProviderPanel(initial:"",incognito:false,tr:tr,origin:origin.absoluteString)
              .opacity(covered || hidden ? 0 : 1)
          }
          Spacer()
        }
        Button { external = true } label: { Image(systemName: "safari") }.accessibilityLabel(tr("在浏览器中打开")).disabled(browser.blocked || browser.page == nil)
      }.padding(.horizontal, 20).buttonStyle(.bordered).frame(minHeight: 48)
    }.padding(.top).opacity(hidden || covered ? 0 : 1).allowsHitTesting(!hidden && !covered).accessibilityHidden(hidden || covered)
    .onReceive(NotificationCenter.default.publisher(for:.parkCloseWeb)) { _ in browser.close(); security = false; dismiss() }
    .onReceive(NotificationCenter.default.publisher(for:.parkApplyShield)) { _ in
      browser.start(url,site:site,slot:browser.slot)
    }
    .parkPanel(isPresented:$security) {
      NavigationView {
        ShieldCenter(tr:tr,site:site,host:url.host,trusted:browser.trusted,
          revoke:browser.revoke,temporary:Binding(
          get:{browser.bypass},set:{ value in browser.bypass = value; browser.start(url,site:site,slot:browser.slot) }))
      }.navigationViewStyle(.stack).opacity(covered || hidden ? 0 : 1)
    }
    .alert(tr("添加书签"),isPresented:$confirmPage) {
      Button(tr("保存")) {
        if let value=candidatePage, !hidden,!covered {
          pages=([value]+pages.components(separatedBy:"\n").filter{ !$0.isEmpty && $0 != value }).joined(separator:"\n")
        }
        candidatePage=nil
      }
      Button(tr("取消"),role:.cancel) { candidatePage=nil }
    } message: { Text((candidatePage ?? "")+"\n"+tr("仅在本机保存")) }
    .alert(tr("在浏览器中打开"),isPresented:$external) {
      Button(tr("取消"),role:.cancel) {}
      Button(tr("确定")) {
        if let origin = ParkWebAddress.origin((browser.address ?? url).absoluteString),
           !shield.dangerous(origin.host ?? "") { openURL(origin) }
      }
    } message:{ Text(tr("仅打开网站首页") + " · " + ((browser.address ?? url).host ?? "")) }
     .onAppear {
      if browser.page == nil {
        let slots = try? JSONDecoder().decode([String:Int].self, from: profiles)
        let selected = site.flatMap { slots?[$0] } ?? 1
        browser.start(url, site: site, slot: (1...3).contains(selected) ? selected : 1)
      }
    }
    .onDisappear { browser.close() }
    .alert(tr("允许打开其他域名？"), isPresented: Binding(get: { !covered && !hidden && browser.pending != nil }, set: { _ in })) {
      Button(tr("取消"), role: .cancel) { browser.answer(false) }
      Button(tr("确定")) { browser.answer(true) }
    } message: { Text(browser.pending?.host ?? "") }
    .onChange(of: hidden || covered) { value in
      if value { external = false; clearing = false; templates = false; candidatePage=nil; confirmPage=false }
      if value, browser.pending != nil { browser.answer(false) }
      if let page = browser.page { page.setAllMediaPlaybackSuspended(value, completionHandler: nil) }
    }
    .alert(tr("清除此账号的网页数据？"), isPresented: $clearing) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("清除"), role: .destructive) { browser.clear(url, site: site) }
    }
  }
}

enum BrowserCatalog {
  static let hosts = ["1nto.com", "auctionr.org", "blacksacam.com", "bluesacam.com", "brinkhertzunjustly.com", "chaturbate.com", "cityheaven.net", "clickadu.net", "erome.com", "faphouse.com", "faphouse2.com", "leakgallery.com", "letsporn.com", "livejasmin.com", "missav.live", "missav.ws", "njavtv.com", "noodlemagazine.com", "onlyfans.com", "pawchive.pw", "pimpbunny.com", "pornhub.org", "qorno.com", "rm358.com", "rule34.xxx", "simpcity.cr", "sowve.com", "superchatlive.com", "tnaflix.com", "videoxx.com", "viiukuhe.com", "xgroovy.com", "xhaccess.com", "xhamster.desi", "xhamster46.desi", "xhamsterlive.com", "xnxx.com", "xnxx.es", "xvideos.es", "youporn.com"]
  static func origin(_ host: String) -> URL? {
    guard hosts.contains(host) else { return nil }
    return ParkWebAddress.origin("https://" + host)
  }
}
struct CustomSiteList: View {
  let incognito: Bool
  let tr: (String) -> String
  @Environment(\.dismiss) private var dismiss
  var embedded=false
  @AppStorage("park.custom.web.origins") private var saved = ""
  @AppStorage("park.custom.web.pages") private var savedPages=""
  @State private var draft = ""
  @State private var selection: Entry?
  private struct Entry: Identifiable { let id: String }
  private var sites: [String] { incognito ? [] : saved.split(separator: "\n").map(String.init) }
  var body: some View {
    VStack {
      if !embedded { ParkSheetTitle(title: tr("自定义网站"), closeLabel: tr("完成")) { dismiss() } }
      Text(tr("原站网页可能直接显示未模糊的图片。")).font(.footnote).foregroundColor(.secondary)
      HStack {
        TextField("https://example.com", text: $draft).keyboardType(.URL).textInputAutocapitalization(.never)
          .disableAutocorrection(true).textFieldStyle(.roundedBorder)
        Button(tr("添加站点")) {
          guard let link = ParkWebAddress.origin(draft) else { return }
          if !incognito { saved = ([link.absoluteString] + sites.filter { $0 != link.absoluteString }).joined(separator: "\n") }
          draft = ""
          selection = Entry(id: link.absoluteString)
        }.disabled(ParkWebAddress.origin(draft) == nil)
      }
      List {
        if !incognito && !savedPages.isEmpty {
          Section(tr("当前页面")) {
            let values=savedPages.split(separator:"\n").map(String.init)
            ForEach(values,id:\.self) { value in
              if let url=URL(string:value),ParkWebAddress.bookmark(url)==value {
                ParkWebLink(title:value,url:url,site:nil,tr:tr)
              }
            }.onDelete { offsets in
              var left=values; left.remove(atOffsets:offsets); savedPages=left.joined(separator:"\n")
            }
          }
        }
        ForEach(sites, id: \.self) { site in
          Button { selection = Entry(id: site) } label: { Label(URL(string: site)?.host ?? site, systemImage: "globe") }
        }.onDelete { offsets in
          var next = sites; next.remove(atOffsets: offsets); saved = next.joined(separator: "\n")
        }
      }
    }.padding().parkPanel(item: $selection) { entry in
      if let url = ParkWebAddress.origin(entry.id) {
        ParkOriginalPage(url: url, site: incognito ? nil : "custom:" + entry.id, tr: tr).parkSheet()
      }
    }
  }
}
#else
@MainActor struct ParkOriginalPage: View {
  let url: URL
  let site: String?
  let tr: (String) -> String
  @StateObject private var handle = ParkBrowserHandle()
  @State private var ready = false
  @State private var failed = false
  @State private var retry = 0
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Button(tr("返回")) { dismiss() }
        Spacer()
        Text(url.host ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
        Spacer()
        Link(tr("在浏览器中打开"), destination: url).font(.callout)
      }.padding(.horizontal)
      if failed {
        Text(tr("站点加载失败，请重试"))
        Button(tr("重试")) { failed = false; ready = false; retry += 1 }
      } else if !ready { ProgressView() }
      IsolatedSitePage(policy: .confirmation(url), originalSite: site, browser: handle,
                       ready: $ready, failed: $failed).id(retry)
      HStack {
        Button { handle.view?.goBack() } label: { Image(systemName: "chevron.backward") }.accessibilityLabel(Text(tr("返回")))
        Spacer()
        Button { handle.view?.goForward() } label: { Image(systemName: "chevron.forward") }.accessibilityLabel(Text(tr("下一页")))
        Spacer()
        Button { handle.view?.reload() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel(Text(tr("刷新")))
      }.padding(.horizontal, 32).frame(minHeight: 44).buttonStyle(.bordered)
    }.padding(.vertical)
  }
}

#endif
