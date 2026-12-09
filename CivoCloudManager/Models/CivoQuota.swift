import Foundation

/// Decodes an Int that may arrive as a JSON string or number (Civo API sends quota fields as strings).
private struct FlexibleInt: Codable, Sendable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intVal = try? container.decode(Int.self) {
            value = intVal
        } else if let strVal = try? container.decode(String.self), let parsed = Int(strVal) {
            value = parsed
        } else {
            value = 0
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

struct CivoQuota: Decodable, Sendable {
    let instanceCountLimit: Int
    let instanceCountUsage: Int
    let cpuCoreLimit: Int
    let cpuCoreUsage: Int
    let ramMbLimit: Int
    let ramMbUsage: Int
    let diskGbLimit: Int
    let diskGbUsage: Int
    let diskVolumeCountLimit: Int
    let diskVolumeCountUsage: Int
    let diskSnapshotCountLimit: Int
    let diskSnapshotCountUsage: Int
    let publicIpAddressLimit: Int
    let publicIpAddressUsage: Int
    let networkCountLimit: Int
    let networkCountUsage: Int
    let securityGroupLimit: Int
    let securityGroupUsage: Int
    let securityGroupRuleLimit: Int
    let securityGroupRuleUsage: Int
    let subnetCountLimit: Int
    let subnetCountUsage: Int
    let loadbalancerCountLimit: Int
    let loadbalancerCountUsage: Int
    let objectstoreGbLimit: Int
    let objectstoreGbUsage: Int
    let databaseCountLimit: Int
    let databaseCountUsage: Int
    let databaseCpuCoreLimit: Int
    let databaseCpuCoreUsage: Int
    let databaseRamMbLimit: Int
    let databaseRamMbUsage: Int
    let databaseDiskGbLimit: Int
    let databaseDiskGbUsage: Int
    let databaseSnapshotCountLimit: Int
    let databaseSnapshotCountUsage: Int

    enum CodingKeys: String, CodingKey {
        case instanceCountLimit = "instance_count_limit"
        case instanceCountUsage = "instance_count_usage"
        case cpuCoreLimit = "cpu_core_limit"
        case cpuCoreUsage = "cpu_core_usage"
        case ramMbLimit = "ram_mb_limit"
        case ramMbUsage = "ram_mb_usage"
        case diskGbLimit = "disk_gb_limit"
        case diskGbUsage = "disk_gb_usage"
        case diskVolumeCountLimit = "disk_volume_count_limit"
        case diskVolumeCountUsage = "disk_volume_count_usage"
        case diskSnapshotCountLimit = "disk_snapshot_count_limit"
        case diskSnapshotCountUsage = "disk_snapshot_count_usage"
        case publicIpAddressLimit = "public_ip_address_limit"
        case publicIpAddressUsage = "public_ip_address_usage"
        case networkCountLimit = "network_count_limit"
        case networkCountUsage = "network_count_usage"
        case securityGroupLimit = "security_group_limit"
        case securityGroupUsage = "security_group_usage"
        case securityGroupRuleLimit = "security_group_rule_limit"
        case securityGroupRuleUsage = "security_group_rule_usage"
        case subnetCountLimit = "subnet_count_limit"
        case subnetCountUsage = "subnet_count_usage"
        case loadbalancerCountLimit = "loadbalancer_count_limit"
        case loadbalancerCountUsage = "loadbalancer_count_usage"
        case objectstoreGbLimit = "objectstore_gb_limit"
        case objectstoreGbUsage = "objectstore_gb_usage"
        case databaseCountLimit = "database_count_limit"
        case databaseCountUsage = "database_count_usage"
        case databaseCpuCoreLimit = "database_cpu_core_limit"
        case databaseCpuCoreUsage = "database_cpu_core_usage"
        case databaseRamMbLimit = "database_ram_mb_limit"
        case databaseRamMbUsage = "database_ram_mb_usage"
        case databaseDiskGbLimit = "database_disk_gb_limit"
        case databaseDiskGbUsage = "database_disk_gb_usage"
        case databaseSnapshotCountLimit = "database_snapshot_count_limit"
        case databaseSnapshotCountUsage = "database_snapshot_count_usage"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instanceCountLimit = (try? c.decode(FlexibleInt.self, forKey: .instanceCountLimit).value) ?? 0
        instanceCountUsage = (try? c.decode(FlexibleInt.self, forKey: .instanceCountUsage).value) ?? 0
        cpuCoreLimit = (try? c.decode(FlexibleInt.self, forKey: .cpuCoreLimit).value) ?? 0
        cpuCoreUsage = (try? c.decode(FlexibleInt.self, forKey: .cpuCoreUsage).value) ?? 0
        ramMbLimit = (try? c.decode(FlexibleInt.self, forKey: .ramMbLimit).value) ?? 0
        ramMbUsage = (try? c.decode(FlexibleInt.self, forKey: .ramMbUsage).value) ?? 0
        diskGbLimit = (try? c.decode(FlexibleInt.self, forKey: .diskGbLimit).value) ?? 0
        diskGbUsage = (try? c.decode(FlexibleInt.self, forKey: .diskGbUsage).value) ?? 0
        diskVolumeCountLimit = (try? c.decode(FlexibleInt.self, forKey: .diskVolumeCountLimit).value) ?? 0
        diskVolumeCountUsage = (try? c.decode(FlexibleInt.self, forKey: .diskVolumeCountUsage).value) ?? 0
        diskSnapshotCountLimit = (try? c.decode(FlexibleInt.self, forKey: .diskSnapshotCountLimit).value) ?? 0
        diskSnapshotCountUsage = (try? c.decode(FlexibleInt.self, forKey: .diskSnapshotCountUsage).value) ?? 0
        publicIpAddressLimit = (try? c.decode(FlexibleInt.self, forKey: .publicIpAddressLimit).value) ?? 0
        publicIpAddressUsage = (try? c.decode(FlexibleInt.self, forKey: .publicIpAddressUsage).value) ?? 0
        networkCountLimit = (try? c.decode(FlexibleInt.self, forKey: .networkCountLimit).value) ?? 0
        networkCountUsage = (try? c.decode(FlexibleInt.self, forKey: .networkCountUsage).value) ?? 0
        securityGroupLimit = (try? c.decode(FlexibleInt.self, forKey: .securityGroupLimit).value) ?? 0
        securityGroupUsage = (try? c.decode(FlexibleInt.self, forKey: .securityGroupUsage).value) ?? 0
        securityGroupRuleLimit = (try? c.decode(FlexibleInt.self, forKey: .securityGroupRuleLimit).value) ?? 0
        securityGroupRuleUsage = (try? c.decode(FlexibleInt.self, forKey: .securityGroupRuleUsage).value) ?? 0
        subnetCountLimit = (try? c.decode(FlexibleInt.self, forKey: .subnetCountLimit).value) ?? 0
        subnetCountUsage = (try? c.decode(FlexibleInt.self, forKey: .subnetCountUsage).value) ?? 0
        loadbalancerCountLimit = (try? c.decode(FlexibleInt.self, forKey: .loadbalancerCountLimit).value) ?? 0
        loadbalancerCountUsage = (try? c.decode(FlexibleInt.self, forKey: .loadbalancerCountUsage).value) ?? 0
        objectstoreGbLimit = (try? c.decode(FlexibleInt.self, forKey: .objectstoreGbLimit).value) ?? 0
        objectstoreGbUsage = (try? c.decode(FlexibleInt.self, forKey: .objectstoreGbUsage).value) ?? 0
        databaseCountLimit = (try? c.decode(FlexibleInt.self, forKey: .databaseCountLimit).value) ?? 0
        databaseCountUsage = (try? c.decode(FlexibleInt.self, forKey: .databaseCountUsage).value) ?? 0
        databaseCpuCoreLimit = (try? c.decode(FlexibleInt.self, forKey: .databaseCpuCoreLimit).value) ?? 0
        databaseCpuCoreUsage = (try? c.decode(FlexibleInt.self, forKey: .databaseCpuCoreUsage).value) ?? 0
        databaseRamMbLimit = (try? c.decode(FlexibleInt.self, forKey: .databaseRamMbLimit).value) ?? 0
        databaseRamMbUsage = (try? c.decode(FlexibleInt.self, forKey: .databaseRamMbUsage).value) ?? 0
        databaseDiskGbLimit = (try? c.decode(FlexibleInt.self, forKey: .databaseDiskGbLimit).value) ?? 0
        databaseDiskGbUsage = (try? c.decode(FlexibleInt.self, forKey: .databaseDiskGbUsage).value) ?? 0
        databaseSnapshotCountLimit = (try? c.decode(FlexibleInt.self, forKey: .databaseSnapshotCountLimit).value) ?? 0
        databaseSnapshotCountUsage = (try? c.decode(FlexibleInt.self, forKey: .databaseSnapshotCountUsage).value) ?? 0
    }
}

/// Short usage numbers for the quota rings, which have room for about nine characters.
/// From one thousand on, values are shortened with `k` and `M` and cut, never rounded up, so a
/// ring never shows the limit as reached early. The decimal separator and digits follow the locale.
enum QuotaNumberFormat {
    /// Decimal, so cutting `4,350` to two decimals gives `4.35k` and not `4.34k` from a binary fraction.
    private static let units: [(divisor: Decimal, suffix: String)] = [(1_000_000, "M"), (1_000, "k")]
    /// Below this scaled value one decimal is shown, so `1.1k` but `12k`.
    private static let decimalLimit: Decimal = 10
    /// The most decimals a shortened value gets when usage and limit would otherwise read the same.
    private static let maxDecimals = 6

    static func compact(_ value: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let scaled = abs(Decimal(value)) / unit(for: value).divisor
        return compact(value, decimals: scaled < decimalLimit ? 1 : 0, locale: locale)
    }

    /// `usage/limit` for the ring. Different values never read the same: when shortening would make them equal,
    /// the plain numbers or more decimals are shown, whichever is shorter.
    static func usage(_ usage: Int, of limit: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let short = pair(compact(usage, locale: locale), compact(limit, locale: locale))
        guard usage != limit, short.isAmbiguous else { return short.text }
        let plain = pair(exact(usage, locale: locale), exact(limit, locale: locale))
        let finer = (1...maxDecimals).lazy
            .map { pair(compact(usage, decimals: $0, locale: locale), compact(limit, decimals: $0, locale: locale)) }
            .first { !$0.isAmbiguous } ?? plain
        return finer.text.count < plain.text.count ? finer.text : plain.text
    }

    private static func pair(_ usage: String, _ limit: String) -> (text: String, isAmbiguous: Bool) {
        ("\(usage)/\(limit)", usage == limit)
    }

    private static func unit(for value: Int) -> (divisor: Decimal, suffix: String) {
        units.first { abs(Decimal(value)) >= $0.divisor } ?? (1, "")
    }

    private static func exact(_ value: Int, locale: Locale) -> String {
        value.formatted(.number.grouping(.never).locale(locale))
    }

    /// `value` shortened with up to `decimals` decimals, cut toward zero; trailing zeros are dropped.
    private static func compact(_ value: Int, decimals: Int, locale: Locale) -> String {
        let unit = unit(for: value)
        guard unit.divisor > 1 else { return exact(value, locale: locale) }
        let style = Decimal.FormatStyle.number
            .precision(.fractionLength(0...decimals))
            .rounded(rule: .towardZero)
            .grouping(.never)
            .locale(locale)
        return (Decimal(value) / unit.divisor).formatted(style) + unit.suffix
    }
}

struct QuotaItem: Identifiable, Sendable {
    let id: String
    let label: LocalizedStringResource
    let usage: Int
    let limit: Int
    let icon: String

    var percentage: Double {
        guard limit > 0 else { return 0 }
        return Double(usage) / Double(limit)
    }
}

extension CivoQuota {
    var items: [QuotaItem] {
        [
            QuotaItem(id: "instances", label: "Instances", usage: instanceCountUsage, limit: instanceCountLimit, icon: "desktopcomputer"),
            QuotaItem(id: "cpu", label: "CPU Cores", usage: cpuCoreUsage, limit: cpuCoreLimit, icon: "cpu"),
            QuotaItem(id: "ram", label: "RAM (GB)", usage: ramMbUsage / 1024, limit: ramMbLimit / 1024, icon: "memorychip"),
            QuotaItem(id: "disk", label: "Disk (GB)", usage: diskGbUsage, limit: diskGbLimit, icon: "externaldrive"),
            QuotaItem(id: "volumes", label: "Volumes", usage: diskVolumeCountUsage, limit: diskVolumeCountLimit, icon: "cylinder"),
            QuotaItem(id: "publicIps", label: "Public IPs", usage: publicIpAddressUsage, limit: publicIpAddressLimit, icon: "network"),
            QuotaItem(id: "networks", label: "Networks", usage: networkCountUsage, limit: networkCountLimit, icon: "point.3.connected.trianglepath.dotted"),
            QuotaItem(id: "loadbalancers", label: "Load Balancers", usage: loadbalancerCountUsage, limit: loadbalancerCountLimit, icon: "arrow.triangle.branch"),
            QuotaItem(id: "objectstore", label: "Object Store (GB)", usage: objectstoreGbUsage, limit: objectstoreGbLimit, icon: "tray.2"),
            QuotaItem(id: "databases", label: "Databases", usage: databaseCountUsage, limit: databaseCountLimit, icon: "cylinder.split.1x2"),
            QuotaItem(id: "dbCpu", label: "DB CPU Cores", usage: databaseCpuCoreUsage, limit: databaseCpuCoreLimit, icon: "cpu"),
            QuotaItem(id: "dbRam", label: "DB RAM (GB)", usage: databaseRamMbUsage / 1024, limit: databaseRamMbLimit / 1024, icon: "memorychip"),
            QuotaItem(id: "dbDisk", label: "DB Disk (GB)", usage: databaseDiskGbUsage, limit: databaseDiskGbLimit, icon: "externaldrive"),
        ]
    }
}
