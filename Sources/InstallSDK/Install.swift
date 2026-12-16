import CommonCrypto
import Foundation
import Security

#if !COCOAPODS
import InstallCore
#endif

#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppTrackingTransparency)
import AppTrackingTransparency
#endif
#if canImport(AdSupport)
import AdSupport
#endif
#if canImport(StoreKit)
import StoreKit
#endif
#if canImport(AdServices)
import AdServices
#endif

public struct InstallOptions {
    public var endpoint: String
    public var edge: String
    public var debug: Bool
    public var consentRequired: Bool
    public var attWaitTimeout: TimeInterval
    public var skan: [String: Int]
    public init(endpoint: String = "https://ingest.getinstall.co", edge: String = "https://edge.getinstall.co", debug: Bool = false, consentRequired: Bool = false, attWaitTimeout: TimeInterval = 60, skan: [String: Int] = [:]) {
        self.endpoint = endpoint
        self.edge = edge
        self.debug = debug
        self.consentRequired = consentRequired
        self.attWaitTimeout = attWaitTimeout
        self.skan = skan
    }
}

public struct InstallDeepLink: Equatable {
    public var path: String
    public var params: [String: String]
    public var matchType: String
    public var deferred: Bool
}

public final class Install {
    public static var onDeepLink: ((InstallDeepLink) -> Void)?
    public static var onDeferredDeepLink: ((InstallDeepLink) -> Void)?
    public static var onReferralReward: (([String: Any]) -> Void)?

    private static var sdkKey = ""
    private static var options = InstallOptions()
    private static var started = false
    private static var integrity: [String: Any]?
    private static var flushing = false
    private static let work = DispatchQueue(label: "co.getinstall.sdk")
    private static let store: EventStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return EventStore(file: base.appendingPathComponent("install-queue.json"))
    }()

    public static func start(sdkKey: String, options: InstallOptions = InstallOptions()) {
        self.sdkKey = sdkKey
        self.options = options
        if installId() == nil { saveInstallId(UUID().uuidString.replacingOccurrences(of: "-", with: "")) }
        started = true
        registerSkanBaseline()
        reportInstallIfNeeded()
        flush()
        #if canImport(UIKit) && !os(watchOS)
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in flush() }
        #endif
    }

    public static func handle(url: URL) { resolve(url.absoluteString, deferred: false) }
    public static func handle(userActivity: NSUserActivity) {
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb, let url = userActivity.webpageURL else { return }
        handle(url: url)
    }

    /// Records an event. It is saved to disk first, then sent in batches of up to 50 with retries.
    public static func track(name: String, props: [String: Any] = [:], revenue: Double? = nil, currency: String? = nil) {
        guard started else { return log("track(\(name)) called before Install.start; the event was ignored.") }
        guard canSend() else { return }
        if let problem = EventRules.problem(name: name, revenue: revenue, currency: currency) {
            return log("Event not recorded: \(problem)")
        }
        store.append(EventPayload.make(name: name, props: props, revenue: revenue, currency: currency))
        if let value = ConversionValue.value(for: name, schema: options.skan) { updateConversionValue(value) }
        flush()
    }

    public static func setUserId(_ id: String?) { UserDefaults.standard.set(id, forKey: "install.user") }
    public static func identify(traits: [String: Any]) {
        post(path: "/v1/identify", body: ["installId": installId() ?? "", "userId": UserDefaults.standard.string(forKey: "install.user") ?? "", "traits": traits])
    }

    /// `ads` controls whether events are forwarded to ad platforms such as Meta and TikTok. It defaults to `analytics`.
    public static func setConsent(analytics: Bool, ads: Bool? = nil) {
        UserDefaults.standard.set(analytics, forKey: "install.consent")
        post(path: "/v1/consent", body: ["installId": installId() ?? "", "analytics": analytics, "ads": ads ?? analytics])
        if analytics {
            reportInstallIfNeeded()
            flush()
        }
    }

    /// Creates a short link. The request is signed with the app key and the completion runs on the main thread.
    public static func createLink(path: String, params: [String: String] = [:], campaign: String? = nil, channel: String? = nil, completion: @escaping (Result<String, Error>) -> Void) {
        create(path: path, params: params, campaign: campaign, channel: channel, referral: false, completion: completion)
    }

    /// Creates a personal invite link. `programId` sets `install_program`; without it, Install uses the app's first active program.
    public static func createReferralLink(userId: String, path: String, params: [String: String] = [:], programId: String? = nil, campaign: String? = nil, completion: @escaping (Result<String, Error>) -> Void) {
        var merged = params
        merged["install_ref"] = userId
        if let programId, !programId.isEmpty { merged["install_program"] = programId }
        create(path: path, params: merged, campaign: campaign ?? "referral", channel: nil, referral: true, completion: completion)
    }

    /// Pass a Play Integrity or App Attest result. `challenge` comes from `POST /v1/attest/challenge`. The token is sent with the install.
    public static func setIntegrity(provider: String, token: String, challenge: String, keyId: String? = nil) {
        var value: [String: Any] = ["provider": provider, "token": token, "challenge": challenge]
        if let keyId, !keyId.isEmpty { value["keyId"] = keyId }
        integrity = value
    }

    public static func requestATT() {
        #if os(iOS)
        if #available(iOS 14, *) { ATTrackingManager.requestTrackingAuthorization { _ in flush() } }
        #endif
    }

    public static func optOut() {
        UserDefaults.standard.set(true, forKey: "install.optout")
        store.clear()
    }

    public static func deleteData(completion: @escaping (Error?) -> Void) {
        let userId = UserDefaults.standard.string(forKey: "install.user") ?? ""
        post(path: "/v1/delete", body: ["installId": installId() ?? "", "userId": userId]) { error in
            if error == nil {
                deleteInstallId()
                saveInstallId(UUID().uuidString.replacingOccurrences(of: "-", with: ""))
                UserDefaults.standard.removeObject(forKey: "install.installReported")
                UserDefaults.standard.removeObject(forKey: "install.user")
                UserDefaults.standard.removeObject(forKey: "install.attribution")
                store.clear()
                reportInstallIfNeeded()
            }
            completion(error)
        }
    }

    public static func attribution() -> InstallDeepLink? {
        guard let data = UserDefaults.standard.data(forKey: "install.attribution"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return InstallDeepLink(path: json["path"] as? String ?? "", params: json["params"] as? [String: String] ?? [:], matchType: json["matchType"] as? String ?? "organic", deferred: true)
    }

    private static func canSend() -> Bool {
        if UserDefaults.standard.bool(forKey: "install.optout") { return false }
        if options.consentRequired && !UserDefaults.standard.bool(forKey: "install.consent") { return false }
        return true
    }

    private static func reportInstallIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: "install.installReported"), canSend() else { return }
        request(path: "/v1/config", method: "GET", body: nil) { status, json in
            let enabled = status.map { (200..<300).contains($0) } ?? false
            let referrer = enabled && json["pasteboardEnabled"] as? Bool == true ? clipboardReferrer() : nil
            sendInstall(referrer: referrer)
        }
    }

    private static func sendInstall(referrer: String?) {
        guard !UserDefaults.standard.bool(forKey: "install.installReported"), canSend() else { return }
        let device = deviceContext()
        var body: [String: Any] = [
            "installId": installId() ?? "",
            "ts": Int(Date().timeIntervalSince1970 * 1000),
            "os": "ios",
            "osVersion": device["osVersion"] ?? "",
            "lang": Locale.current.identifier,
            "tz": TimeZone.current.identifier,
            "trackingEnabled": device["att"] as? String == "authorized",
            "consent": true,
            "device": device,
        ]
        if let model = device["model"] { body["model"] = model }
        if let screen = device["screen"] { body["screen"] = screen }
        if let referrer { body["referrer"] = referrer }
        if let token = appleAdsToken() { body["appleAdsToken"] = token }
        if let integrity { body["attestation"] = integrity }
        request(path: "/v1/install", method: "POST", body: body) { status, json in
            guard let status, (200..<300).contains(status) else { return }
            UserDefaults.standard.set(true, forKey: "install.installReported")
            if json["matched"] as? Bool == true { deliver(json, deferred: true) }
        }
    }

    /// The link page copies this string. Reading it shows the iPhone paste banner, so it runs only when the app turned matching on.
    private static func clipboardReferrer() -> String? {
        #if os(iOS)
        guard UIPasteboard.general.hasStrings else { return nil }
        let value = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard value.contains("install_click_id="), value.count <= 2000, !value.contains("\n") else { return nil }
        return value
        #else
        return nil
        #endif
    }

    private static func resolve(_ url: String, deferred: Bool) {
        guard let encoded = url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return }
        let install = (installId() ?? "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        request(path: "/v1/resolve?url=\(encoded)&installId=\(install)", method: "GET", body: nil) { _, json in
            deliver(json, deferred: deferred)
        }
    }

    private static func deliver(_ json: [String: Any], deferred: Bool) {
        guard let link = json["linkData"] as? [String: Any] else { return }
        let deepLink = InstallDeepLink(path: link["deepLinkPath"] as? String ?? "/", params: link["params"] as? [String: String] ?? [:], matchType: json["matchType"] as? String ?? "direct", deferred: deferred)
        if let data = try? JSONSerialization.data(withJSONObject: ["path": deepLink.path, "params": deepLink.params, "matchType": deepLink.matchType]) {
            UserDefaults.standard.set(data, forKey: "install.attribution")
        }
        if deferred { onDeferredDeepLink?(deepLink) } else { onDeepLink?(deepLink) }
    }

    /// Sends one batch at a time. Only events the server answered for are removed, so a failed request loses nothing.
    private static func flush() {
        work.async {
            guard started, !flushing, canSend() else { return }
            let batch = store.batch()
            guard !batch.isEmpty else { return }
            flushing = true
            var body: [String: Any] = ["installId": installId() ?? "", "events": batch, "device": deviceContext()]
            if let user = UserDefaults.standard.string(forKey: "install.user"), !user.isEmpty { body["userId"] = user }
            let ids = Set(batch.compactMap { $0["eventId"] as? String })
            request(path: "/v1/events", method: "POST", body: body) { status, json in
                if let rejected = json["rejected"] as? [[String: Any]] {
                    rejected.forEach { log("Event \($0["eventId"] ?? "?") rejected: \($0["error"] ?? "unknown error")") }
                }
                if let warnings = json["warnings"] as? [[String: Any]] {
                    warnings.forEach { log("Event \($0["eventId"] ?? "?"): \($0["warning"] ?? "")") }
                }
                if let rewards = json["rewards"] as? [[String: Any]] { rewards.forEach { onReferralReward?($0) } }
                if let skan = json["skan"] as? [String: Any], let fine = skan["fine"] as? Int {
                    updateConversion(fine: fine, coarse: skan["coarse"] as? String, lock: skan["lockWindow"] as? Bool ?? false)
                }
                let outcome = FlushOutcome.from(status: status)
                if outcome == .drop { log("Install rejected a batch (\(json["error"] ?? "HTTP \(status ?? 0)")); it was dropped.") }
                work.async {
                    flushing = false
                    switch outcome {
                    case .remove, .drop:
                        store.remove(ids: ids)
                        if store.count > 0 { flush() }
                    case .keep:
                        if status != nil { log("Events kept for retry (HTTP \(status!)).") }
                    }
                }
            }
        }
    }

    private static func deviceContext() -> [String: Any] {
        var device: [String: Any] = ["os": "ios", "locale": Locale.current.identifier, "tz": TimeZone.current.identifier]
        let info = Bundle.main.infoDictionary ?? [:]
        if let version = info["CFBundleShortVersionString"] as? String { device["appVersion"] = version }
        if let build = info["CFBundleVersion"] as? String { device["appBuild"] = build }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        device["osVersion"] = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        if !model.isEmpty { device["model"] = model }
        #if canImport(UIKit) && !os(watchOS)
        let bounds = UIScreen.main.bounds
        device["screen"] = "\(Int(bounds.width))x\(Int(bounds.height))"
        #endif
        device["att"] = attStatus()
        #if canImport(UIKit) && !os(watchOS)
        if let vendor = UIDevice.current.identifierForVendor?.uuidString { device["idfv"] = vendor }
        #endif
        #if canImport(AdSupport) && os(iOS)
        if device["att"] as? String == "authorized" {
            let idfa = ASIdentifierManager.shared().advertisingIdentifier.uuidString
            if idfa != "00000000-0000-0000-0000-000000000000" { device["adId"] = idfa }
        }
        #endif
        return device
    }

    private static func attStatus() -> String {
        #if os(iOS)
        if #available(iOS 14, *) {
            switch ATTrackingManager.trackingAuthorizationStatus {
            case .authorized: return "authorized"
            case .denied: return "denied"
            case .restricted: return "restricted"
            case .notDetermined: return "not_determined"
            @unknown default: return "not_determined"
            }
        }
        return "not_applicable"
        #else
        return "not_applicable"
        #endif
    }

    private static func create(path: String, params: [String: String], campaign: String?, channel: String?, referral: Bool, completion: @escaping (Result<String, Error>) -> Void) {
        guard started else {
            completion(.failure(NSError(domain: "Install", code: -1, userInfo: [NSLocalizedDescriptionKey: "Call Install.start before creating a link"])))
            return
        }
        var body: [String: Any] = ["deepLinkPath": path, "params": params, "isReferral": referral]
        if let campaign { body["campaign"] = campaign }
        if let channel { body["channel"] = channel }
        request(path: "/api/links", method: "POST", body: body, host: options.edge) { status, json in
            if let url = json["url"] as? String, let status, (200..<300).contains(status) {
                completion(.success(url))
            } else {
                completion(.failure(NSError(domain: "Install", code: status ?? -1, userInfo: [NSLocalizedDescriptionKey: json["error"] as? String ?? "Could not create the link"])))
            }
        }
    }

    private static func post(path: String, body: [String: Any], completion: ((Error?) -> Void)? = nil) {
        request(path: path, method: "POST", body: body) { status, json in
            if let rewards = json["rewards"] as? [[String: Any]] { rewards.forEach { onReferralReward?($0) } }
            let failed = status.map { !(200..<300).contains($0) } ?? true
            completion?(failed ? NSError(domain: "Install", code: status ?? -1, userInfo: [NSLocalizedDescriptionKey: json["error"] as? String ?? "Request failed"]) : nil)
        }
    }

    /// Calls back on the main thread with the HTTP status (nil on network failure) and the decoded JSON body.
    private static func request(path: String, method: String, body: [String: Any]?, host: String? = nil, completion: @escaping (Int?, [String: Any]) -> Void) {
        let raw = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let message = method == "GET" ? path : String(data: raw, encoding: .utf8) ?? ""
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        let base = (host ?? options.endpoint).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + path) else { return completion(nil, [:]) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue(sdkKey, forHTTPHeaderField: "X-Sdk-Key")
        request.setValue(ts, forHTTPHeaderField: "X-Timestamp")
        request.setValue(hmac(key: sdkKey, message: "\(ts).\(message)"), forHTTPHeaderField: "X-Signature")
        if method != "GET" {
            request.httpBody = raw
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            let json = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            DispatchQueue.main.async { completion(status, json) }
        }.resume()
    }

    private static func log(_ message: String) {
        if options.debug { print("[Install] \(message)") }
    }

    /// Registers the install with SKAdNetwork at first launch so ad networks get a postback even before an event fires.
    private static func registerSkanBaseline() {
        guard !UserDefaults.standard.bool(forKey: "install.skanRegistered") else { return }
        updateConversionValue(0)
        UserDefaults.standard.set(true, forKey: "install.skanRegistered")
    }

    private static func appleAdsToken() -> String? {
        #if os(iOS)
        if #available(iOS 14.3, *) {
            return try? AAAttribution.attributionToken()
        }
        #endif
        return nil
    }

    private static func updateConversion(fine: Int, coarse: String?, lock: Bool) {
        #if os(iOS)
        if #available(iOS 16.1, *), let coarse {
            let value: SKAdNetwork.CoarseConversionValue = coarse == "high" ? .high : coarse == "medium" ? .medium : .low
            SKAdNetwork.updatePostbackConversionValue(fine, coarseValue: value, lockWindow: lock) { _ in }
            return
        }
        #endif
        updateConversionValue(fine)
    }

    private static func updateConversionValue(_ value: Int) {
        #if os(iOS)
        if #available(iOS 16.1, *) {
            SKAdNetwork.updatePostbackConversionValue(value) { _ in }
        } else if #available(iOS 15.4, *) {
            SKAdNetwork.updatePostbackConversionValue(value)
        }
        #endif
    }

    private static func hmac(key: String, message: String) -> String {
        let keyData = Data(key.utf8)
        let messageData = Data(message.utf8)
        var mac = [UInt8](repeating: 0, count: 32)
        keyData.withUnsafeBytes { keyBytes in
            messageData.withUnsafeBytes { messageBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256), keyBytes.baseAddress, keyData.count, messageBytes.baseAddress, messageData.count, &mac)
            }
        }
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    private static func installId() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: "install.install", kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func saveInstallId(_ id: String) {
        deleteInstallId()
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: "install.install", kSecValueData as String: Data(id.utf8)]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func deleteInstallId() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: "install.install"]
        SecItemDelete(query as CFDictionary)
    }
}
