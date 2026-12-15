import ParkCore
import SwiftUI
import WebKit

private enum VerificationState: Error { case pending }
private enum VisitResult: Error { case dismissed, reviewed }
func siteMessage(_ error: Error) -> String {
  switch error {
  case VisitResult.dismissed: return "已取消"
  case VisitResult.reviewed: return "请核对原站操作结果"
  case SourceFailure.Network: return "网络连接失败"
  case SourceFailure.Timeout: return "请求超时"
  case SourceFailure.Configuration: return "站点设置无效"
  case SourceFailure.ConfirmationRequired: return "需要确认访问"
  case SourceFailure.Parse: return "站点返回了无效结果"
  case SourceFailure.LoginRequired: return "这个站点需要登录后才能浏览"
  case SourceFailure.Cancelled, is CancellationError: return "请求已取消"
  case SourceFailure.Storage: return "无法读取文件，请重试"
  case SiteReadError.malformed, is DecodingError: return "站点返回了无效结果"
  default: return "站点加载失败，请重试"
  }
}

@MainActor final class SitePrompt: ObservableObject {
  struct Visit: Identifiable {
    let id: UUID
    let read: ManualRead
  }
  @Published var visit: Visit?
  private var continuation: CheckedContinuation<ManualRead, Error>?
  func perform<T>(_ call: (ManualRead?) async throws -> T) async throws -> T {
    do { return try await call(nil) } catch SiteReadError.confirmation(let read) {
      let id = UUID()
      let choice: ManualRead = try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { response in
          continuation = response
          visit = Visit(id: id, read: read)
        }
      } onCancel: {
        Task { @MainActor in self.finish(id, replay: false) }
      }
      try Task.checkCancellation()
      return try await call(choice)
    }
  }
  func finish(_ id: UUID, replay: Bool, reviewed: Bool = false) {
    guard let current = visit, current.id == id, let response = continuation else { return }
    continuation = nil
    visit = nil
    if replay && current.read.canReadAgain() {
      response.resume(returning: current.read)
    } else {
      response.resume(throwing: reviewed ? VisitResult.reviewed : VisitResult.dismissed)
    }
  }
}

extension View {
  @MainActor func siteConfirmation(_ prompt: SitePrompt, tr: @escaping (String) -> String)
    -> some View
  {
    modifier(SiteVisitSheet(prompt: prompt, tr: tr))
  }
}

@MainActor private struct SiteVisitSheet: ViewModifier {
  @ObservedObject var prompt: SitePrompt
  let tr: (String) -> String
  @Environment(\.privacyObscured) var obscured
  func body(content: Content) -> some View {
    content.sheet(
      item: Binding(
        get: { prompt.visit },
        set: { value in
          if value == nil, let visit = prompt.visit { prompt.finish(visit.id, replay: false) }
        })
    ) { visit in
      SiteVisit(
        visit: visit, tr: tr,
        finish: { replay, reviewed in prompt.finish(visit.id, replay: replay, reviewed: reviewed) }
      )
      .parkSheet().opacity(obscured ? 0 : 1).accessibilityHidden(obscured)
    }.onChange(of: obscured) { hidden in
      if hidden, let visit = prompt.visit { prompt.finish(visit.id, replay: false) }
    }
  }
}

/// Cookie 只在本次用户确认窗口与核心授权的原站之间同步。
@MainActor final class VerificationWindow: ObservableObject {
  private let read: ManualRead
  private var session: SiteDocumentSession?
  private weak var view: WKWebView?

  init(_ read: ManualRead) { self.read = read }

  func prepare(_ view: WKWebView) async throws {
    self.view = view
    guard read.canReadAgain() else { return }
    let grant = try read.session(request: Request())
    view.customUserAgent = grant.userAgent()
    for row in try grant.forWebview() {
      guard let url = URL(string: row.address) else { throw SiteReadError.malformed }
      for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": row.header], for: url) {
        await view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
      }
    }
    session = grant
  }

  func close() {
    view = nil
    session = nil
  }

  func commit() async throws {
    guard let view, !view.isLoading, let url = view.url, let session,
          session.allows(address: url.absoluteString), let host = url.host?.lowercased()
    else { throw SiteReadError.malformed }
    let jar = view.configuration.websiteDataStore.httpCookieStore
    var rows = [String]()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    let challenge = try await view.evaluateJavaScript(
      #"!!document.querySelector('form#challenge-form, #cf-challenge-running') || !!window._cf_chl_opt"#)
    if challenge as? Bool == true { throw VerificationState.pending }
    let cookies: [HTTPCookie] = await withCheckedContinuation { done in
      jar.getAllCookies { done.resume(returning: $0) }
    }
    for cookie in cookies {
      let domain = cookie.domain.lowercased()
      guard domain == host || domain == "." + host else { continue }
      let path = url.path.isEmpty ? "/" : url.path
      guard path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/") else { continue }
      var fields = ["\(cookie.name)=\(cookie.value)", "Path=" + cookie.path]
      if domain.hasPrefix(".") { fields.append("Domain=" + domain) }
      if cookie.isSecure { fields.append("Secure") }
      if cookie.isHTTPOnly { fields.append("HttpOnly") }
      if let expires = cookie.expiresDate { fields.append("Expires=" + formatter.string(from: expires)) }
      if let sameSite = cookie.properties?[HTTPCookiePropertyKey(rawValue: "SameSite")] as? String {
        fields.append("SameSite=" + sameSite)
      }
      rows.append(fields.joined(separator: "; "))
    }
    let userAgent: String = try await withCheckedThrowingContinuation { continuation in
      view.evaluateJavaScript("navigator.userAgent", in: nil, in: .defaultClient) { result in
        switch result {
        case .success(let value):
          guard let agent = value as? String, !agent.isEmpty else {
            continuation.resume(throwing: SiteReadError.malformed)
            return
          }
          continuation.resume(returning: agent)
        case .failure(let error):
          continuation.resume(throwing: error)
        }
      }
    }
    try Task.checkCancellation()
    guard self.view === view, !view.isLoading, view.url == url, read.canReadAgain()
    else { throw SiteReadError.malformed }
    try session.finishVerification(address: url.absoluteString, cookies: rows, userAgent: userAgent)
  }
}

@MainActor private struct SiteVisit: View {
  let visit: SitePrompt.Visit
  let tr: (String) -> String
  let finish: (Bool, Bool) -> Void
  @StateObject private var window: VerificationWindow
  @State private var committing = false
  @State private var message: String?
  init(visit: SitePrompt.Visit, tr: @escaping (String) -> String, finish: @escaping (Bool, Bool) -> Void) {
    self.visit = visit
    self.tr = tr
    self.finish = finish
    _window = StateObject(wrappedValue: VerificationWindow(visit.read))
  }
  @State private var opened = false
  @State private var ready = false
  @State private var failed = false
  var body: some View {
    VStack {
      if let url = URL(string: visit.read.url()), let host = url.host {
        Text(host).font(.headline)
        if opened {
          IsolatedSitePage(policy: .verification(url), verification: window, ready: $ready, failed: $failed)
          if failed { Text(tr("站点加载失败，请重试")) }
          if let message { Text(tr(message)) }
          let replay = visit.read.canReadAgain()
          Button(tr(replay ? "重新读取原内容" : "完成")) {
            guard replay else { finish(false, true); return }
            committing = true
            Task {
              defer { committing = false }
              do { try await window.commit(); finish(true, true) }
              catch VerificationState.pending { message = "站点验证暂未完成" }
              catch { message = "站点加载失败，请重试" }
            }
          }.disabled(!ready || failed || committing)
        } else {
          Button(tr("打开原站")) { opened = true }
        }
      }
      Button(tr("取消")) { finish(false, false) }
    }.padding()
  }
}
