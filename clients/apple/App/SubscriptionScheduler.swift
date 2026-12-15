#if os(iOS)
  import BackgroundTasks
  import Network
  import Combine
  import ParkCore
  import UIKit
  import UserNotifications

  @MainActor final class ParkAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
      let scene = window?.windowScene
      if let scene, let orientations = ReaderSceneOrientation.Monitor.owners.object(forKey: scene)?.requestedOrientations { return orientations }
      return ReaderSceneOrientation.Monitor.systemMask(scene)
    }
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
      UNUserNotificationCenter.current().delegate = SubscriptionNotifications.shared
      BGTaskScheduler.shared.register(forTaskWithIdentifier:DownloadScheduler.identifier,using:.main) { task in
        guard let task=task as? BGProcessingTask else { task.setTaskCompleted(success:false); return }
        Task { @MainActor in DownloadScheduler.shared.begin(task) }
      }
      BGTaskScheduler.shared.register(forTaskWithIdentifier: SubscriptionScheduler.identifier, using: .main) { task in
        guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
        Task { @MainActor in SubscriptionScheduler.shared.begin(refresh) }
      }
      return true
    }
  }

  @MainActor final class SubscriptionScheduler: ObservableObject {
    static let shared = SubscriptionScheduler()
    static let identifier = "com.hentaipark.subscriptions"
    private let hoursKey = "parkSubscriptionHours"
    private var current: BGAppRefreshTask?
    private var worker: Task<Void, Never>?
    private var scheduleVersion = UUID()
    @Published private(set) var schedulingFailed = false

    func schedule(hours: Int) async {
      if hours == 0 { worker?.cancel() }
      await updateRequest(hours: hours)
    }

    private func updateRequest(hours: Int) async {
      let version = UUID()
      scheduleVersion = version
      let scheduler = BGTaskScheduler.shared
      schedulingFailed = false
      guard hours > 0 else {
        scheduler.cancel(taskRequestWithIdentifier: Self.identifier)
        UserDefaults.standard.set(0, forKey: hoursKey)
        return
      }
      let requests = await scheduler.pendingTaskRequests()
      guard scheduleVersion == version else { return }
      if requests.contains(where: { $0.identifier == Self.identifier }),
        UserDefaults.standard.integer(forKey: hoursKey) == hours { return }
      let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
      request.earliestBeginDate = Date(timeIntervalSinceNow: Double(hours) * 3600)
      do {
        try scheduler.submit(request)
        UserDefaults.standard.set(hours, forKey: hoursKey)
      } catch { schedulingFailed = true }
    }

    func begin(_ task: BGAppRefreshTask) {
      guard current == nil else { task.setTaskCompleted(success: false); return }
      current = task
      task.expirationHandler = { [weak self, weak task] in
        Task { @MainActor in
          guard let self, let task, self.current === task else { return }
          self.worker?.cancel()
        }
      }
      worker = Task {
        var session: ProgressSession?
        var success = false
        do {
          // 冷启动时即使书库暂时受系统数据保护，也保留下次调度机会。
          let previous = UserDefaults.standard.integer(forKey: hoursKey)
          if previous > 0 { await updateRequest(hours: previous) }
          try Task.checkCancellation()
          let opened = try await ProgressSession.openApplicationLibrary()
          session = opened
          let hours = try await opened.privacySettings().subscriptionHours
          if hours != previous { await updateRequest(hours: hours) }
          try Task.checkCancellation()
          if hours > 0, let library = InstalledSources.library {
            success = try await opened.checkSubscriptions(library, force: false)
            try await SubscriptionNotifications.shared.deliver(opened)
          } else { success = hours == 0 }
        } catch { success = false }
        await session?.close()
        task.expirationHandler = nil
        current = nil
        worker = nil
        task.setTaskCompleted(success: success && !Task.isCancelled)
      }
    }
  }
#elseif os(macOS)
  import Foundation
  import ParkCore

  @MainActor final class SubscriptionScheduler {
    static let shared = SubscriptionScheduler()
    private var scheduledHours = 0
    private var version = UUID()
    private var activity: NSBackgroundActivityScheduler?
    private var worker: Task<Bool, Never>?

    func schedule(hours: Int) async {
      guard hours != scheduledHours else { return }
      activity?.invalidate()
      activity = nil
      worker?.cancel()
      worker = nil
      version = UUID()
      scheduledHours = hours
      guard hours > 0 else { return }
      let scheduler = NSBackgroundActivityScheduler(identifier: "com.hentaipark.subscriptions")
      scheduler.interval = TimeInterval(hours) * 3600
      scheduler.repeats = true
      activity = scheduler
      Self.register(scheduler, version: version)
    }

    private nonisolated static func register(_ scheduler: NSBackgroundActivityScheduler, version: UUID) {
      scheduler.schedule { complete in
        Task { @MainActor in
          let result = await shared.check(version: version)
          complete(result ? .finished : .deferred)
        }
      }
    }

    private func check(version request: UUID) async -> Bool {
      guard request == version, let activity, !activity.shouldDefer, worker == nil else { return false }
      let next = Task {
        guard let library = InstalledSources.library,
              let session = try? await ProgressSession.openApplicationLibrary() else { return false }
        let result: Bool
        do {
          try Task.checkCancellation()
          result = try await session.checkSubscriptions(library, force: false)
        } catch { result = false }
        await session.close()
        return result
      }
      worker = next
      let result = await next.value
      if request == version { worker = nil }
      return result
    }
  }
#endif

#if os(iOS)
@MainActor final class DownloadScheduler:ObservableObject {
  static let shared=DownloadScheduler()
  static let identifier="com.hentaipark.downloads"
  @Published private(set) var failed=false
  private var worker:Task<Void,Never>?
  private var active:BGProcessingTask?
  private var enabled:Bool { UserDefaults.standard.bool(forKey:"park.backgroundDownloads") }
  func schedule() {
    guard enabled else { return }
    let request=BGProcessingTaskRequest(identifier:Self.identifier)
    request.requiresNetworkConnectivity=true
    request.earliestBeginDate=Date(timeIntervalSinceNow:300)
    do { try BGTaskScheduler.shared.submit(request); failed=false }
    catch { failed=true }
  }
  func foreground() {
    worker?.cancel()
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:Self.identifier)
  }
  func disable() { foreground(); failed=false }
  func begin(_ task:BGProcessingTask) {
    guard enabled,active==nil,UIApplication.shared.applicationState == .background else {
      task.setTaskCompleted(success:false); return
    }
    active=task
    schedule()
    task.expirationHandler={ [weak self,weak task] in
      Task { @MainActor in
        guard let self,let task,self.active===task else { return }
        self.worker?.cancel()
      }
    }
    worker=Task {
      var session:ProgressSession?
      var success=false
      let monitor=NWPathMonitor()
      let paths=AsyncStream<Bool>(bufferingPolicy:.bufferingNewest(1)) { events in
        monitor.pathUpdateHandler={ path in
          events.yield(path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive && !path.isConstrained)
        }
      }
      monitor.start(queue:DispatchQueue(label:"park.background.network"))
      defer {
        monitor.cancel()
        task.expirationHandler=nil
        active=nil; worker=nil
        task.setTaskCompleted(success:success && !Task.isCancelled)
      }
      var iterator=paths.makeAsyncIterator()
      guard await iterator.next()==true,!Task.isCancelled,let library=InstalledSources.library else { return }
      let watcher=Task {
        for await wifi in paths where !wifi {
          if active===task { worker?.cancel() }
          return
        }
      }
      defer { watcher.cancel() }
      do {
        let opened=try await ProgressSession.openApplicationLibrary()
        session=opened
        try Task.checkCancellation()
        try await opened.processDownloads(library,wifi:true,scheduling:{ (nil,true) }) {}
        try Task.checkCancellation()
        let remaining=try await opened.libraryWorks().contains { $0.downloadStatus==0 || $0.downloadStatus==1 }
        if !remaining && !Task.isCancelled { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:Self.identifier) }
        success=true
      } catch { success=false }
      await session?.close()
    }
  }
}
#endif
