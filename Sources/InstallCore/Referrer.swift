import Foundation

public struct ParsedReferrer: Equatable {
    public var clickId: String?
    public var params: [String: String]
}

public enum Referrer {
    public static func parse(_ referrer: String) -> ParsedReferrer {
        var params: [String: String] = [:]
        for part in referrer.split(separator: "&") {
            let pieces = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard let key = pieces.first?.removingPercentEncoding else { continue }
            params[key] = (pieces.count > 1 ? pieces[1] : "").removingPercentEncoding ?? ""
        }
        return ParsedReferrer(clickId: params["install_click_id"], params: params)
    }

    public static func playReferrer(clickId: String, params: [String: String], campaign: String? = nil, path: String? = nil, ts: Int64? = nil) -> String {
        func enc(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value }
        var parts = ["install_click_id=\(enc(clickId))"]
        if let ts { parts.append("install_ts=\(ts)") }
        if let path, !path.isEmpty { parts.append("install_path=\(enc(path))") }
        for key in ["install_ref", "install_program", "install_ref_device"] {
            if let value = params[key], !value.isEmpty { parts.append("\(enc(key))=\(enc(value))") }
        }
        if let campaign { parts.append("utm_campaign=\(enc(campaign))") }
        for (key, value) in params where !key.hasPrefix("install_") {
            parts.append("\(enc(key))=\(enc(value))")
        }
        return parts.joined(separator: "&")
    }
}

public struct ConversionValue {
    public static func value(for event: String, schema: [String: Int]) -> Int? {
        schema[event]
    }
}
