import Foundation
import UserNotifications

/// 證書到期提醒與狀態異常通知（全本地，不上傳任何資料）。
enum CertNotifications {
    private static let expiryPrefix = "cert-expiry-"
    private static let statusPrefix = "cert-status-"

    static func requestAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// 依目前證書清單重排到期提醒：到期前 30 / 7 / 1 天上午 9 點。
    static func rescheduleExpiryReminders(certificates: [CertificateSet]) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let oldIDs = requests.map(\.identifier).filter { $0.hasPrefix(expiryPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: oldIDs)
            let calendar = Calendar.current
            for cert in certificates {
                guard let expiration = cert.expirationDate else { continue }
                for days in [30, 7, 1] {
                    guard let fireDay = calendar.date(byAdding: .day, value: -days, to: expiration) else { continue }
                    var components = calendar.dateComponents([.year, .month, .day], from: fireDay)
                    components.hour = 9
                    components.minute = 0
                    guard let fireDate = calendar.date(from: components), fireDate > Date() else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = L("證書即將到期")
                    content.body = L("「%@」將於 %@ 天後到期（%@），請提前續約以免 App 無法開啟。", String(describing: (cert.name)), String(describing: (days)), String(describing: (expiration.formatted(date: .abbreviated, time: .omitted))))
                    content.sound = .default
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    let request = UNNotificationRequest(identifier: "\(expiryPrefix)\(cert.id.uuidString)-\(days)",
                                                        content: content, trigger: trigger)
                    center.add(request)
                }
            }
        }
    }

    /// 狀態異常通知：同一組證書一天最多一次，避免重複轟炸。
    static func notifyStatusAbnormal(cert: CertificateSet) {
        let key = "certStatusNotified-\(cert.id.uuidString)"
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: key) as? Date,
           Calendar.current.isDateInToday(last) { return }
        defaults.set(Date(), forKey: key)
        let content = UNMutableNotificationContent()
        content.title = L("證書狀態異常")
        content.body = L("「%@」狀態異常，請聯絡客服確認。", String(describing: (cert.name)))
        content.sound = .default
        let request = UNNotificationRequest(identifier: "\(statusPrefix)\(cert.id.uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
