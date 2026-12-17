import Foundation

/// Loosely typed JSON, for APIs whose fields come and go by model and firmware
/// (Fronius, Shelly): `json["Body"]["Data"]["Site"]["P_PV"].double`.
public struct JSONValue: Sendable {
    let value: (any Sendable)?

    public init(_ data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw DeviceError("unexpected response")
        }
        value = Self.sendable(object)
    }

    init(value: (any Sendable)?) { self.value = value }

    private static func sendable(_ object: Any) -> (any Sendable)? {
        switch object {
        case let d as [String: Any]: return d.mapValues { sendable($0) } as [String: (any Sendable)?]
        case let a as [Any]: return a.map { sendable($0) } as [(any Sendable)?]
        case let n as NSNumber: return n.doubleValue
        case let s as String: return s
        default: return nil   // null
        }
    }

    public subscript(key: String) -> JSONValue {
        JSONValue(value: (value as? [String: (any Sendable)?])?[key] ?? nil)
    }

    public subscript(index: Int) -> JSONValue {
        guard let a = value as? [(any Sendable)?], a.indices.contains(index) else { return JSONValue(value: nil) }
        return JSONValue(value: a[index])
    }

    public var double: Double? { value as? Double }
    public var string: String? { value as? String }
    public var exists: Bool { value != nil }
    public var array: [JSONValue] { (value as? [(any Sendable)?])?.map { JSONValue(value: $0) } ?? [] }
    /// An object's entries, by key.
    public var entries: [(key: String, value: JSONValue)] {
        ((value as? [String: (any Sendable)?]) ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, JSONValue(value: $0.value)) }
    }
}
