//


import Foundation
import UIKit
import UserNotifications
import Combine
import os

enum InstallID_1 {
    private static let key = "install_id_1"
    
    static var value: String {
        if let id = UserDefaults.standard.string(forKey: key) {
            return id
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
}

private let pushLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "push", category: "push")

@MainActor
final class PushManager: NSObject, ObservableObject {
    
    static let shared = PushManager()
    
    nonisolated static let appGroupID = "group." + (Bundle.main.bundleIdentifier ?? "")
    
    nonisolated static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }
    
    private nonisolated static let backendURLKey = "backend_url"
    
    nonisolated static var backendURL: URL? {
        get { sharedDefaults.string(forKey: backendURLKey).flatMap(URL.init(string:)) }
        set {
            var base: URL?
            if let newValue {
                var components = URLComponents()
                components.scheme = newValue.scheme
                components.host = newValue.host
                components.port = newValue.port
                base = components.url
            }
            let old = sharedDefaults.string(forKey: backendURLKey)
            sharedDefaults.set(base?.absoluteString, forKey: backendURLKey)
            
            guard let new = base?.absoluteString, new != old else { return }
            Task { @MainActor in shared.backendURLDidChange() }
        }
    }
    
    private func backendURLDidChange() {
        Task { await sendCheck(reason: "задан backendURL") }
        Task { await flushEvents() }
    }
    
    
    static var checkURL: URL?  { backendURL?.appendingPathComponent("/api/push-token") }
    static var eventsURL: URL? { backendURL?.appendingPathComponent("v1/events") }
    
    private enum Keys {
        static let token           = "push_apns_token"
        static let loggedOut       = "push_logged_out"
        static let lastSentEnabled = "push_last_sent_notifications_enabled"
        static let pendingEvents   = "push_pending_events"
    }
    
    private let defaults = UserDefaults.standard
    private var retryScheduled = false
    private var isFlushingEvents = false
    private var eventsRetryScheduled = false
    
    @Published private(set) var apnsToken: String?
    
    private override init() {
        apnsToken = UserDefaults.standard.string(forKey: Keys.token)
        super.init()
    }
    
    private func migrateToAppGroup() {
        let shared = Self.sharedDefaults
        let standard = UserDefaults.standard
        guard shared !== standard else { return }
        
        if shared.string(forKey: Self.backendURLKey) == nil,
           let url = standard.string(forKey: Self.backendURLKey) {
            shared.set(url, forKey: Self.backendURLKey)
            standard.removeObject(forKey: Self.backendURLKey)
        }
        if let old = standard.array(forKey: Keys.pendingEvents) as? [[String: String]], !old.isEmpty {
            shared.set(pendingEvents + old, forKey: Keys.pendingEvents)
            standard.removeObject(forKey: Keys.pendingEvents)
        }
    }
    
    
    func start() {
        
        migrateToAppGroup()
        
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
        
        UIApplication.shared.registerForRemoteNotifications()
        
        Task { await flushEvents() }
    }
    
    @discardableResult
    func requestPermission() async -> Bool {
        var granted = false
        do {
            granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            pushLog.info("Разрешение на уведомления: \(granted ? "да" : "нет", privacy: .public)")
        } catch {
            pushLog.error("Ошибка запроса разрешения: \(error.localizedDescription, privacy: .public)")
        }
        await sendIfPermissionChanged()
        return granted
    }
    
    func didRegister(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        pushLog.info("APNs-токен: \(token, privacy: .public)")
        defaults.set(token, forKey: Keys.token)
        apnsToken = token
        Task { await sendCheck(reason: "токен APNs") }
    }
    
    func didFailToRegister(error: Error) {
        pushLog.error("APNs не выдал токен: \(error.localizedDescription, privacy: .public)")
    }
    
    
    func logout() {
        defaults.set(true, forKey: Keys.loggedOut)
        Task { await sendCheck(reason: "логаут") }
    }
    
    func login() {
        defaults.set(false, forKey: Keys.loggedOut)
        Task { await sendCheck(reason: "логин") }
    }
    
    
    private func sendCheck(reason: String) async {
        
        guard let url = Self.checkURL else {
            pushLog.error("backendURL не задан, /api/push-token пропущен")
            return
        }
        
        let enabled = await notificationsEnabled()
        let token = defaults.bool(forKey: Keys.loggedOut) ? "" : defaults.string(forKey: Keys.token)
        let timezone = TimeZone.current.identifier
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        if let token { request.setValue(token, forHTTPHeaderField: "token") }
        request.setValue(timezone, forHTTPHeaderField: "timezone")
        request.setValue(enabled ? "true" : "false", forHTTPHeaderField: "notifications_enabled")
        request.setValue(InstallID_1.value, forHTTPHeaderField: "uni_id")
        
        print("🟡 В пушах: \(InstallID_1.value)")
        pushLog.info("""
            → POST \(url.absoluteString, privacy: .public) [\(reason, privacy: .public)] \
            token=\(token ?? "—", privacy: .public) timezone=\(timezone, privacy: .public) \
            notifications_enabled=\(enabled, privacy: .public)
            """)
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = String(data: data, encoding: .utf8) ?? ""
            pushLog.info("← /api/check \(code, privacy: .public) \(body, privacy: .public)")
            
            if (200..<300).contains(code) {
                defaults.set(enabled, forKey: Keys.lastSentEnabled)
            } else if code >= 500 {
                scheduleRetry()
            }
        } catch {
            pushLog.error("← /api/check ошибка: \(error.localizedDescription, privacy: .public)")
            scheduleRetry()
        }
    }
    
    private func scheduleRetry() {
        guard !retryScheduled else { return }
        retryScheduled = true
        pushLog.info("Повтор /api/check через 30 с")
        Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            retryScheduled = false
            await sendCheck(reason: "повтор")
        }
    }
    
    
    @objc private func appDidBecomeActive() {
        Task { await sendIfPermissionChanged() }
        Task { await flushEvents() }
    }
    
    private func sendIfPermissionChanged() async {
        guard let lastSent = defaults.object(forKey: Keys.lastSentEnabled) as? Bool else { return }
        let enabled = await notificationsEnabled()
        if enabled != lastSent {
            await sendCheck(reason: "изменилось разрешение")
        }
    }
    
    private func notificationsEnabled() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }
    
    
    func trackPush(_ event: PushEvent, userInfo: [AnyHashable: Any]) {
        guard let nid = Self.nid(from: userInfo) else {
            pushLog.info("Событие \(event.rawValue, privacy: .public) не создано — в пуше нет корректного nid")
            return
        }
        var item = ["nid": nid, "event": event.rawValue]
        if let sig = userInfo["sig"] as? String { item["sig"] = sig }   // если появится — без изменений
        
        guard !pendingEvents.contains(where: { $0["nid"] == nid && $0["event"] == event.rawValue }) else {
            pushLog.info("Событие \(describe(item), privacy: .public) уже в очереди")
            return
        }
        pendingEvents.append(item)
        pushLog.info("Событие \(describe(item), privacy: .public) создано, в очереди: \(self.pendingEvents.count, privacy: .public)")
        Task { await flushEvents() }
    }
    
    nonisolated static func nid(from userInfo: [AnyHashable: Any]) -> String? {
        let raw: String?
        if let s = userInfo["nid"] as? String {
            raw = s
        } else if let n = userInfo["nid"] as? NSNumber {
            raw = n.stringValue
        } else {
            raw = nil
        }
        guard let nid = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !nid.isEmpty, nid.count <= 64 else { return nil }
        return nid
    }
    
    private var pendingEvents: [[String: String]] {
        get { Self.sharedDefaults.array(forKey: Keys.pendingEvents) as? [[String: String]] ?? [] }
        set { Self.sharedDefaults.set(newValue, forKey: Keys.pendingEvents) }
    }
    
    private func flushEvents() async {
        guard !isFlushingEvents, !pendingEvents.isEmpty else { return }
        guard Self.eventsURL != nil else {
            pushLog.info("⚠️ backendURL ещё не задан — очередь событий подождёт")
            return
        }
        
        isFlushingEvents = true
        pushLog.info("Событие: отправляю очередь, в ней \(self.pendingEvents.count, privacy: .public)")
        while let event = pendingEvents.first {
            if let retryAfter = await sendEvent(event) {
                isFlushingEvents = false
                scheduleEventsRetry(after: retryAfter)
                return
            }
            pendingEvents.removeFirst()
        }
        isFlushingEvents = false
    }
    
    private func sendEvent(_ event: [String: String]) async -> TimeInterval? {
        
        guard let url = Self.eventsURL else {
            pushLog.error("backendURL не задан, /v1/events пропущен")
            return nil
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
        
        let json = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        pushLog.info("→ POST \(url.absoluteString, privacy: .public) \(json, privacy: .public)")
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            pushLog.info("← /v1/events \(code, privacy: .public) \(String(decoding: data, as: UTF8.self), privacy: .public)")
            switch code {
            case 200..<300:
                pushLog.info("Событие \(json, privacy: .public) отправлено")
                return nil
            case 429:
                pushLog.info("Событие \(json, privacy: .public) не принято (429) — останется в очереди")
                return http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 30
            case 500..<600 where code != 501:
                pushLog.info("Событие \(json, privacy: .public) не принято (\(code, privacy: .public)) — останется в очереди")
                return 30
            default:
                pushLog.info("Событие \(json, privacy: .public) отброшено (\(code, privacy: .public)) — повтор не поможет")
                return nil
            }
        } catch {
            pushLog.error("← /v1/events ошибка: \(error.localizedDescription, privacy: .public)")
            pushLog.info("Событие \(json, privacy: .public) не отправлено — останется в очереди")
            return 30
        }
    }
    
    private func scheduleEventsRetry(after seconds: TimeInterval) {
        guard !eventsRetryScheduled else { return }
        eventsRetryScheduled = true
        pushLog.info("Повтор /v1/events через \(Int(seconds), privacy: .public) с")
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            eventsRetryScheduled = false
            await flushEvents()
        }
    }
    
}


extension PushManager: UNUserNotificationCenterDelegate {
    
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        pushLog.info("Пуш получен (приложение открыто): \(describe(notification.request.content.userInfo), privacy: .public)")
        Task { @MainActor in PushManager.shared.trackPush(.delivered, userInfo: userInfo) }
        completionHandler([.banner, .list, .sound, .badge])
    }
    
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        pushLog.info("Тап по пушу: \(describe(userInfo), privacy: .public)")
        Task { @MainActor in PushManager.shared.trackPush(.opened, userInfo: userInfo) }
        completionHandler()
    }
}

private func describe(_ payload: [AnyHashable: Any]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
        return String(describing: payload)
    }
    return String(decoding: data, as: UTF8.self)
}

enum PushEvent: String {
    case delivered, opened
}

