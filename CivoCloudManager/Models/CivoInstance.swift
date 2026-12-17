import Foundation

struct CivoInstance: Codable, Identifiable, Sendable {
    let id: String
    let hostname: String?
    let size: String?
    let status: String?
    let publicIp: String?
    let cpuCores: Int?
    let ramMb: Int?
    let diskGb: Int?
    let firewallId: String?
    let networkId: String?
    let region: String?
    let createdAt: String?
    let tags: [String]?

    let initialPassword: String?
    let privateIp: String?
    let reverseDns: String?
    let initialUser: String?
    let sshKeyId: String?

    var name: String { hostname ?? id }

    enum CodingKeys: String, CodingKey {
        case id, hostname, size, status, tags, region
        case publicIp = "public_ip"
        case privateIp = "private_ip"
        case cpuCores = "cpu_cores"
        case ramMb = "ram_mb"
        case diskGb = "disk_gb"
        case firewallId = "firewall_id"
        case networkId = "network_id"
        case createdAt = "created_at"
        case initialPassword = "initial_password"
        case reverseDns = "reverse_dns"
        case initialUser = "initial_user"
        case sshKeyId = "ssh_key_id"
    }
}

extension CivoInstance {
    /// The status as shown in badges, upper-cased like Civo's own values ("ACTIVE"). Only the shown text is
    /// translated; comparisons and filters keep using `status`. A status not listed here is shown as Civo sent it.
    static func statusLabel(for status: String?, bundle: Bundle = .main) -> String {
        guard let status else { return String(localized: "Unknown", bundle: bundle) }
        let label: String? = switch status.uppercased() {
        case "ACTIVE": String(localized: "Active", bundle: bundle)
        case "BUILDING": String(localized: "Building", bundle: bundle)
        case "SHUTOFF": String(localized: "Shutoff", bundle: bundle)
        case "REBOOTING": String(localized: "Rebooting", bundle: bundle)
        case "RESCUE": String(localized: "Rescue", bundle: bundle)
        case "DELETING": String(localized: "Deleting", bundle: bundle)
        case "ERROR": String(localized: "Error", bundle: bundle)
        case "SUSPENDED": String(localized: "Suspended", bundle: bundle)
        default: nil
        }
        return label?.localizedUppercase ?? status
    }
}
