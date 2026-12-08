import Foundation

/// The typed resource a reserved IP is assigned to, as reported in `assigned_to`.
struct ReservedIPTarget: Equatable, Sendable {
    let id: String
    let name: String
    let kind: Kind

    enum Kind: String, Sendable { case instance, loadbalancer }

    init(id: String, name: String, kind: Kind = .instance) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.kind == rhs.kind }
}

/// What is known about the target of a reserved IP. Anything Civo reports that is not a known resource type
/// is `unrecognized`, never `unassigned`, and the public address is never used to guess a target.
enum ReservedIPAssignment: Equatable, Sendable {
    /// Civo did not report an assignment: a list entry without `assigned_to`, or a detail that is not loaded.
    case unknown
    /// Civo reported an empty `assigned_to`.
    case unassigned
    case assigned(ReservedIPTarget)
    /// Civo reported a target without a known type, id and name. Such targets cannot be told
    /// apart, so a confirmation never carries over to a reloaded unrecognized target.
    case unrecognized

    /// The only target type Civo accepted and reported back when the assignment was verified.
    static let instanceType = "instance"
}

struct CivoReservedIP: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// Missing until Civo has allocated the address.
    let ip: String?
    let assignment: ReservedIPAssignment

    private enum CodingKeys: String, CodingKey {
        case id, name, ip
        case assignedTo = "assigned_to"
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(id: String, name: String, ip: String?, assignment: ReservedIPAssignment) {
        self.id = id
        self.name = name
        self.ip = ip
        self.assignment = assignment
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        ip = try c.decodeIfPresent(String.self, forKey: .ip)
        assignment = try Self.assignment(in: c)
    }

    private static func assignment(in c: KeyedDecodingContainer<CodingKeys>) throws -> ReservedIPAssignment {
        guard c.contains(.assignedTo), try !c.decodeNil(forKey: .assignedTo) else { return .unknown }
        guard let fields = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: .assignedTo) else { return .unrecognized }
        guard !fields.allKeys.isEmpty else { return .unassigned }
        let type = try? fields.decodeIfPresent(String.self, forKey: AnyKey(stringValue: "type"))
        let id = try? fields.decodeIfPresent(String.self, forKey: AnyKey(stringValue: "id"))
        let name = try? fields.decodeIfPresent(String.self, forKey: AnyKey(stringValue: "name"))
        guard let type, let kind = ReservedIPTarget.Kind(rawValue: type), let id, !id.isEmpty, let name else { return .unrecognized }
        return .assigned(ReservedIPTarget(id: id, name: name, kind: kind))
    }
}

/// Civo's answer to creating or renaming a reserved IP. The address follows only on a later `GET`.
struct ReservedIPAck: Decodable, Equatable, Sendable {
    let id: String
    let name: String
}

/// Civo's answer to assigning, unassigning or releasing: `{ "result": "success" }`.
/// A missing or different result is not accepted as success.
struct ReservedIPActionResult: Decodable, Equatable, Sendable {
    let result: String?

    var isSuccess: Bool { result == "success" }
}

/// An instance the user can pick as the target. Only what the picker shows is decoded.
struct ReservedIPInstanceChoice: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let hostname: String?
    let publicIp: String?

    var name: String { hostname ?? id }

    private enum CodingKeys: String, CodingKey {
        case id, hostname
        case publicIp = "public_ip"
    }
}

extension ReservedIPAssignment {
    /// Shown for the assignment. Only `unassigned` ever reads "Not assigned", and nothing here calls it free.
    var summary: String {
        switch self {
        case .unknown: String(localized: "Assignment unknown")
        case .unassigned: String(localized: "Not assigned")
        case .assigned(let target):
            target.kind == .loadbalancer
                ? String(localized: "Assigned to load balancer \(target.name)")
                : String(localized: "Assigned to \(target.name)")
        case .unrecognized: String(localized: "Assigned (target not recognized)")
        }
    }
}
