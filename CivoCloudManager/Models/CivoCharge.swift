import Foundation
import SwiftUI

struct CivoCharge: Codable, Identifiable, Sendable {
    let id: Int
    let code: String
    let label: String
    let from: String
    let to: String?
    let numHours: Double
    let sizeGb: Double?
    let nodes: Int?
    let region: String?
    let size: Double?
    let unit: String?
    let productId: String?
    let previousChargeId: Int?
    let parentProductId: String?

    // MARK: - Pricing (user-editable, stored in UserDefaults)

    static let defaultHourlyRates: [String: Double] = [
        // Databases (0 additional nodes)
        "database-g3.db.small": 0.059524,
        "database-g3.db.medium": 0.119048,
        "database-g3.db.large": 0.238095,
        "database-g3.db.xlarge": 0.476190,
        "database-g3.db.2xlarge": 0.952381,
        // K8s Standard nodes (g4s)
        "kube-node-g4s.kube.xsmall": 0.007440,
        "kube-node-g4s.kube.small": 0.014881,
        "kube-node-g4s.kube.medium": 0.029762,
        "kube-node-g4s.kube.large": 0.059524,
        // K8s Performance nodes
        "kube-node-g4s.kube.small-perf": 0.119048,
        "kube-node-g4s.kube.medium-perf": 0.238095,
        "kube-node-g4s.kube.large-perf": 0.476190,
        "kube-node-g4s.kube.xlarge-perf": 0.952381,
        // K8s CPU Optimized
        "kube-node-g4s.kube.small-cpu": 0.190476,
        "kube-node-g4s.kube.medium-cpu": 0.380952,
        "kube-node-g4s.kube.large-cpu": 0.761905,
        "kube-node-g4s.kube.xlarge-cpu": 1.523810,
        // K8s RAM Optimized
        "kube-node-g4s.kube.small-ram": 0.107143,
        "kube-node-g4s.kube.medium-ram": 0.214286,
        "kube-node-g4s.kube.large-ram": 0.428571,
        "kube-node-g4s.kube.xlarge-ram": 0.857143,
        // Compute Standard
        "instance-g3.xsmall": 0.007440,
        "instance-g3.small": 0.014881,
        "instance-g3.medium": 0.029762,
        "instance-g3.large": 0.059524,
        "instance-g3.xlarge": 0.119048,
        "instance-g3.2xlarge": 0.238095,
        // Load Balancer
        "loadbalancer": 0.014881,
    ]

    private static let ratesKey = "CivoHourlyRates"

    /// Hours in the estimated month used for every monthly cost shown.
    static let hoursPerMonth = 730.0

    /// Decimal places an hourly rate is shown with.
    static let hourlyPriceFractionDigits = 4
    /// One locale-correct USD format for hourly rates, so a size card and a cost estimate show a price alike.
    /// Rounds like `displayedHourlyRate(_:)`, so a value computed from shown rates matches what is shown.
    static let hourlyPriceFormat = FloatingPointFormatStyle<Double>.Currency(code: "USD")
        .precision(.fractionLength(2...hourlyPriceFractionDigits))
        .rounded(rule: .toNearestOrAwayFromZero)

    /// The decimal value a `Double` stands for, from its shortest decimal representation.
    static func decimal(_ value: Double) -> Decimal {
        Decimal(string: "\(value)", locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(value)
    }

    /// An hourly rate rounded to the decimals it is shown with.
    /// Rounds in `Decimal` from the shortest decimal representation of the value, so a boundary such as
    /// 0.00015 rounds to 0.0002 exactly as the currency format shows it (in binary `Double` it is
    /// 0.00014999…, and multiplying by 10,000 would round it down to 0.0001).
    static func displayedHourlyRate(_ rate: Double) -> Double {
        var value = decimal(rate)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, hourlyPriceFractionDigits, .plain)
        return Double("\(rounded)") ?? NSDecimalNumber(decimal: rounded).doubleValue
    }
    /// Whole dollars, for a rough monthly figure.
    static let monthlyPriceFormat = FloatingPointFormatStyle<Double>.Currency(code: "USD").precision(.fractionLength(0))
    /// Dollars and cents, for the spent and projected costs in the cost view.
    static let costFormat = FloatingPointFormatStyle<Double>.Currency(code: "USD").precision(.fractionLength(2))

    /// The hourly rate of a size such as `g3.small`, matched exactly or by a rate key containing the
    /// size name. nil when no positive rate is known, so a missing rate never reads as $0.
    static func hourlyRate(forSize sizeName: String, in rates: [String: Double] = hourlyRates) -> Double? {
        let rate = rates[sizeName] ?? rates.first { key, _ in key.contains(sizeName) }?.value
        return rate.flatMap { $0 > 0 ? $0 : nil }
    }

    static var hourlyRates: [String: Double] {
        get {
            if let data = AppEnvironment.defaults.data(forKey: ratesKey),
               let rates = try? JSONDecoder().decode([String: Double].self, from: data) {
                return rates
            }
            // First launch: seed with defaults
            saveHourlyRates(defaultHourlyRates)
            return defaultHourlyRates
        }
    }

    static func saveHourlyRates(_ rates: [String: Double]) {
        if let data = try? JSONEncoder().encode(rates) {
            AppEnvironment.defaults.set(data, forKey: ratesKey)
        }
    }

    static func resetToDefaultRates() {
        saveHourlyRates(defaultHourlyRates)
    }

    var estimatedHourlyCost: Double {
        // Exact match
        if let rate = Self.hourlyRates[code] {
            return rate
        }
        // Fuzzy match: try matching the size suffix
        for (key, rate) in Self.hourlyRates where code.contains(key.components(separatedBy: ".").last ?? "") {
            // Only match if the prefix type also matches
            if code.hasPrefix(key.components(separatedBy: "-").first ?? "") || code.hasPrefix(key.components(separatedBy: ".").first ?? "") {
                return rate
            }
        }
        // Volume: $0.11/GB/month = $0.000149/GB/hour
        if code == "volume" || code.contains("volume") {
            return (sizeGb ?? Double(size ?? 0)) * 0.000149
        }
        // Object Store: $0.01086/GB/month = $0.000015/GB/hour
        if code == "objectstore" || code.contains("object") {
            return (sizeGb ?? Double(size ?? 0)) * 0.000015
        }
        return 0
    }

    var totalCost: Double {
        numHours * estimatedHourlyCost
    }

    var resourceType: String {
        if code.contains("database") { return "Database" }
        if code.contains("loadbalancer") { return "Load Balancer" }
        if code.contains("kube") { return "Kubernetes" }
        if code.contains("instance") { return "Instance" }
        if code == "volume" { return "Volume" }
        if code == "objectstore" { return "Object Store" }
        if code.contains("ip") { return "IP Address" }
        if code.contains("snapshot") { return "Snapshot" }
        return "Other"
    }

    /// The localized name of a `resourceType`, which itself stays an English grouping key.
    static func displayName(ofResourceType type: String) -> String {
        switch type {
        case "Database": String(localized: "Database")
        case "Load Balancer": String(localized: "Load Balancer")
        case "Kubernetes": String(localized: "Kubernetes")
        case "Instance": String(localized: "Instance")
        case "Volume": String(localized: "Volume")
        case "Object Store": String(localized: "Object Store")
        case "IP Address": String(localized: "IP Address")
        case "Snapshot": String(localized: "Snapshot")
        default: String(localized: "Other")
        }
    }

    var icon: String {
        switch resourceType {
        case "Kubernetes": return "helm"
        case "Database": return "cylinder.split.1x2"
        case "Instance": return "desktopcomputer"
        case "Volume": return "cylinder"
        case "Object Store": return "tray.2"
        case "Load Balancer": return "arrow.triangle.branch"
        case "IP Address": return "network"
        case "Snapshot": return "camera"
        default: return "dollarsign.circle"
        }
    }

    var iconColor: Color {
        switch resourceType {
        case "Kubernetes": return .blue
        case "Database": return .purple
        case "Instance": return .green
        case "Volume": return .orange
        case "Object Store": return .cyan
        case "Load Balancer": return .indigo
        case "IP Address": return .teal
        case "Snapshot": return .mint
        default: return .secondary
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, code, label, from, to, nodes, region, size, unit
        case numHours = "num_hours"
        case sizeGb = "size_gb"
        case productId = "product_id"
        case previousChargeId = "previous_charge_id"
        case parentProductId = "parent_product_id"
    }
}
