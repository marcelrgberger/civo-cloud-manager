import Foundation

struct CivoRegion: Codable, Identifiable, Sendable {
    let code: String
    let name: String
    let country: String?
    let countryName: String?
    let isDefault: Bool?

    var features: [String: Bool]? = nil
    var outOfCapacity: Bool? = nil

    var id: String { code }
    var isCurrent: Bool { code == CivoConfig.shared.region }
    var countryDisplay: String { countryName ?? country ?? "" }

    enum CodingKeys: String, CodingKey {
        case code, name, country, features
        case outOfCapacity = "out_of_capacity"
        case countryName = "country_name"
        case isDefault = "default"
    }
}
