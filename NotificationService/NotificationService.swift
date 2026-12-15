//


import UserNotifications
import os

final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    
    private static let appBundleID: String = {
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.components(separatedBy: ".").dropLast().joined(separator: ".")
    }()
    
    private let appGroupID       = "group." + NotificationService.appBundleID
    private let backendURLKey    = "backend_url"
    private let pendingEventsKey = "push_pending_events"
    
    private let log  = Logger(subsystem: NotificationService.appBundleID, category: "push")
    private let lock = NSLock()
    
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNNotificationContent?
    private var event: [String: String]?
    private var finished = false
    
    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        self.content = request.content
        
        let userInfo = request.content.userInfo
        guard let nid = Self.nid(from: userInfo) else {
            log.info("NSE: в пуше нет корректного nid, delivered не отправлен")
            finish(requeue: false)
            return
        }
        
        var event = ["nid": nid, "event": "delivered"]
        if let sig = userInfo["sig"] as? String { event["sig"] = sig }
        self.event = event
        
        guard let base = UserDefaults(suiteName: appGroupID)?
            .string(forKey: backendURLKey)
            .flatMap(URL.init(string:)) else {
            log.error("NSE: backendURL не найден — delivered отложен до открытия приложения")
            finish(requeue: true)
            return
        }
        
        let url = base.appendingPathComponent("v1/events")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
        
        log.info("NSE: → POST \(url.absoluteString, privacy: .public) delivered nid=\(nid, privacy: .public)")
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                self.log.error("NSE: ← /v1/events ошибка: \(error.localizedDescription, privacy: .public)")
                self.finish(requeue: true)
                return
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            self.log.info("NSE: ← /v1/events \(code, privacy: .public) \(body, privacy: .public)")
            
            let retry = code == 429 || ((500..<600).contains(code) && code != 501)
            self.finish(requeue: retry)
        }.resume()
    }
    
    override func serviceExtensionTimeWillExpire() {
        log.info("NSE: время вышло — delivered отложен до открытия приложения")
        finish(requeue: true)
    }
    
    private func finish(requeue: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        
        if requeue, let event { enqueue(event) }
        if let content { contentHandler?(content) }
    }
    
    private func enqueue(_ event: [String: String]) {
        guard let defaults = UserDefaults(suiteName: appGroupID) else { return }
        var queue = defaults.array(forKey: pendingEventsKey) as? [[String: String]] ?? []
        guard !queue.contains(where: { $0["nid"] == event["nid"] && $0["event"] == event["event"] }) else { return }
        queue.append(event)
        defaults.set(queue, forKey: pendingEventsKey)
        log.info("NSE: delivered положен в очередь, в ней \(queue.count, privacy: .public)")
    }
    
    private static func nid(from userInfo: [AnyHashable: Any]) -> String? {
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
}
