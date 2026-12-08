import Foundation

struct CivoDomain: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let verified: Bool?
    let verifiedAt: String?
    let verificationRecordName: String?
    let verificationRecordValue: String?

    enum CodingKeys: String, CodingKey {
        case id, name, verified
        case verifiedAt = "verified_at"
        case verificationRecordName = "verification_record_name"
        case verificationRecordValue = "verification_record_value"
    }
}

struct CivoDomainRecord: Codable, Identifiable, Sendable {
    let id: String
    let name: String?
    let type: String?
    let value: String?
    let ttl: Int?
    let priority: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, type, value, ttl, priority
    }
}

struct DNSRecordDraft: Sendable {
    static let supportedTypes = ["A", "CNAME", "MX", "TXT", "SRV", "NS"]
    var recordType = "A"
    var name = ""
    var value = ""
    var ttl = "600"
    var priority = ""

    var usesPriority: Bool { recordType.uppercased() == "MX" || recordType.uppercased() == "SRV" }

    var validationError: String? {
        guard Self.supportedTypes.contains(recordType.uppercased()) else {
            return String(localized: "Choose a supported DNS record type.")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "Enter a record name and value.")
        }
        guard let seconds = Int(ttl.trimmingCharacters(in: .whitespacesAndNewlines)), seconds >= 600 else {
            return String(localized: "TTL must be a whole number of at least 600 seconds.")
        }
        if usesPriority && !priority.isEmpty {
            guard let number = Int(priority), (0...65535).contains(number) else {
                return String(localized: "Priority must be a whole number between 0 and 65535.")
            }
        }
        return nil
    }

    func requestBody() throws -> [String: Any] {
        if let message = validationError { throw ValidationError(message: message) }
        var body: [String: Any] = [
            "type": recordType.uppercased(), "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "value": recordType.uppercased() == "TXT" ? value : value.trimmingCharacters(in: .whitespacesAndNewlines), "ttl": Int(ttl.trimmingCharacters(in: .whitespacesAndNewlines))!,
        ]
        if usesPriority, let priority = Int(priority) { body["priority"] = priority }
        return body
    }

    private struct ValidationError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
