import Foundation
import CryptoKit

final class S3Client: Sendable {
    let endpoint: String
    let accessKey: String
    let secretKey: String
    let region: String
    private let session: URLSession

    init(endpoint: String, accessKey: String, secretKey: String, region: String = "fra1", session: URLSession = DemoNetwork.sharedSession) {
        self.endpoint = endpoint.hasPrefix("https://") ? endpoint : "https://\(endpoint)"
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.region = region
        self.session = session
    }

    // MARK: - S3 Operations

    func listObjects(bucket: String, prefix: String = "", delimiter: String = "/") async throws -> S3ListResult {
        var objects: [S3Object] = []
        var prefixes: [String] = []
        var seenKeys = Set<String>()
        var seenPrefixes = Set<String>()
        var seenTokens = Set<String>()
        var continuationToken: String?
        repeat {
            try Task.checkCancellation()
            var params = [("list-type", "2"), ("prefix", prefix)]
            if !delimiter.isEmpty { params.append(("delimiter", delimiter)) }
            if let continuationToken { params.append(("continuation-token", continuationToken)) }
            let query = params.sorted { $0.0 < $1.0 }
                .map { "\(uriEncode($0.0))=\(uriEncode($0.1))" }.joined(separator: "&")
            let data = try await request(method: "GET", bucket: bucket, path: "/", query: query)
            let page = try S3XMLParser.parseListResult(data)
            try Task.checkCancellation()
            objects += page.objects.filter { seenKeys.insert($0.key).inserted }
            prefixes += page.commonPrefixes.filter { seenPrefixes.insert($0).inserted }
            continuationToken = page.nextContinuationToken
            if let continuationToken, !seenTokens.insert(continuationToken).inserted {
                throw S3Error.invalidResponse
            }
        } while continuationToken != nil
        return S3ListResult(objects: objects, commonPrefixes: prefixes, nextContinuationToken: nil)
    }

    func listAllObjects(bucket: String, prefix: String) async throws -> [S3Object] {
        try await listObjects(bucket: bucket, prefix: prefix, delimiter: "").objects
    }

    func downloadObject(bucket: String, key: String) async throws -> Data {
        return try await request(method: "GET", bucket: bucket, path: "/\(key)")
    }

    static let maximumCopyBytes = 64 * 1024 * 1024

    static func validateCopySizes(_ objects: [S3Object]) throws {
        guard objects.allSatisfy({ $0.size >= 0 && $0.size <= maximumCopyBytes }) else {
            throw S3Error.copySizeLimit
        }
    }

    func copyObject(bucket: String, key: String, to destination: S3Client, destinationBucket: String, destinationKey: String) async throws -> Int {
        let (_, response) = try await rawRequest(method: "HEAD", bucket: bucket, path: "/\(key)")
        guard let size = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init), size >= 0 else {
            throw S3Error.invalidResponse
        }
        guard size <= Self.maximumCopyBytes else { throw S3Error.copySizeLimit }
        // Override only the transport header so URLSession keeps compressed object bytes intact.
        let query = response.value(forHTTPHeaderField: "Content-Encoding") == nil ? "" : "response-content-encoding=identity"
        let precondition = response.value(forHTTPHeaderField: "ETag").map { ["if-match": $0] } ?? [:]
        let (data, _) = try await rawRequest(method: "GET", bucket: bucket, path: "/\(key)", query: query, metadata: precondition, maximumResponseBytes: Self.maximumCopyBytes)
        if data.count != size {
            throw S3Error.invalidResponse
        }
        let preserved = Set(["content-type", "content-encoding", "cache-control", "content-disposition", "content-language", "expires", "x-amz-website-redirect-location"])
        var metadata: [String: String] = ["x-amz-acl": "private"]
        for (name, value) in response.allHeaderFields {
            guard let name = name as? String, let value = value as? String else { continue }
            let key = name.lowercased()
            if preserved.contains(key) || key.hasPrefix("x-amz-meta-") { metadata[key] = value }
        }
        try Task.checkCancellation()
        let _ = try await destination.rawRequest(method: "PUT", bucket: destinationBucket, path: "/\(destinationKey)", body: data, contentType: metadata.removeValue(forKey: "content-type"), metadata: metadata)
        return data.count
    }

    func readObjectSecurity(bucket: String, key: String) async throws -> S3ObjectSecurity {
        let (acl, _) = try await rawRequest(method: "GET", bucket: bucket, path: "/\(key)", query: "acl=", maximumResponseBytes: 1024 * 1024)
        let (tags, _) = try await rawRequest(method: "GET", bucket: bucket, path: "/\(key)", query: "tagging=", maximumResponseBytes: 1024 * 1024)
        let security = S3ObjectSecurity(acl: acl, tags: tags)
        try security.validate()
        return security
    }

    func restoreObjectSecurity(_ security: S3ObjectSecurity, bucket: String, key: String) async throws {
        try security.validate()
        let current = try await readObjectSecurity(bucket: bucket, key: key)
        guard try current.ownerID() == security.ownerID() else { throw S3Error.securityMismatch }
        _ = try await rawRequest(method: "PUT", bucket: bucket, path: "/\(key)", query: "tagging=", body: security.tags, contentType: "application/xml")
        _ = try await rawRequest(method: "PUT", bucket: bucket, path: "/\(key)", query: "acl=", body: security.acl, contentType: "application/xml")
        guard try await readObjectSecurity(bucket: bucket, key: key).matches(security) else { throw S3Error.securityMismatch }
    }

    func headObject(bucket: String, key: String) async throws -> (size: Int, contentType: String) {
        let path = "/\(key)"
        let (_, response) = try await rawRequest(method: "HEAD", bucket: bucket, path: path)
        let size = Int(response.value(forHTTPHeaderField: "Content-Length") ?? "0") ?? 0
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        return (size, contentType)
    }

    func uploadObject(bucket: String, key: String, data: Data, contentType: String = "application/octet-stream") async throws {
        let path = "/\(key)"
        let _ = try await rawRequest(method: "PUT", bucket: bucket, path: path, body: data, contentType: contentType)
    }

    func deleteObject(bucket: String, key: String) async throws {
        let path = "/\(key)"
        let _ = try await rawRequest(method: "DELETE", bucket: bucket, path: path)
    }

    func deleteObjects(bucket: String, keys: [String]) async throws {
        for key in keys {
            try Task.checkCancellation()
            try await deleteObject(bucket: bucket, key: key)
        }
    }

    // MARK: - HTTP with AWS Signature V4

    private func request(method: String, bucket: String, path: String, query: String = "") async throws -> Data {
        let (data, _) = try await rawRequest(method: method, bucket: bucket, path: path, query: query)
        return data
    }

    private func rawRequest(method: String, bucket: String, path: String, query: String = "", body: Data? = nil, contentType: String? = nil, metadata: [String: String] = [:], maximumResponseBytes: Int? = nil) async throws -> (Data, HTTPURLResponse) {
        let host = endpoint.replacingOccurrences(of: "https://", with: "")
        let rawPath = "/\(bucket)\(path)"
        // Encode path for the HTTP URL (preserve /)
        let encodedPath = rawPath.components(separatedBy: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0 }
            .joined(separator: "/")
        let urlString = "https://\(host)\(encodedPath)\(query.isEmpty ? "" : "?\(query)")"
        guard let url = URL(string: urlString) else {
            throw S3Error.invalidURL(urlString)
        }

        let now = Date()
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        dateFormatter.timeZone = TimeZone(identifier: "UTC")
        let amzDate = dateFormatter.string(from: now)

        dateFormatter.dateFormat = "yyyyMMdd"
        let dateStamp = dateFormatter.string(from: now)

        let payload = body ?? Data()
        let payloadHash = sha256(payload)

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(host, forHTTPHeaderField: "Host")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.timeoutInterval = 30

        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        }

        for (name, value) in metadata { request.setValue(value, forHTTPHeaderField: name) }

        // Canonical URI: SigV4-encode each path segment
        let canonicalURI = rawPath.components(separatedBy: "/")
            .map { uriEncode($0) }
            .joined(separator: "/")

        // Canonical query string (already sorted and encoded by caller)
        let canonicalQuery = query

        // AWS Signature V4
        let headers = (request.allHTTPHeaderFields ?? [:]).map { name, value in
            (name.lowercased(), value.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " "))
        }.sorted { $0.0 < $1.0 }
        let signedHeaders = headers.map { $0.0 }.joined(separator: ";")
        let canonicalHeaders = headers.map { "\($0.0):\($0.1)\n" }.joined()
        let canonicalRequest = "\(method)\n\(canonicalURI)\n\(canonicalQuery)\n\(canonicalHeaders)\n\(signedHeaders)\n\(payloadHash)"

        let scope = "\(dateStamp)/\(region)/s3/aws4_request"
        let stringToSign = "AWS4-HMAC-SHA256\n\(amzDate)\n\(scope)\n\(sha256(canonicalRequest.data(using: .utf8)!))"

        let signingKey = getSignatureKey(secretKey, dateStamp: dateStamp, regionName: region, serviceName: "s3")
        let signature = hmacSHA256(key: signingKey, data: stringToSign.data(using: .utf8)!).map { String(format: "%02x", $0) }.joined()

        request.setValue("AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        if let maximumResponseBytes {
            let (bytes, streamedResponse) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard streamedResponse.expectedContentLength <= maximumResponseBytes else { throw S3Error.copySizeLimit }
            var buffer = Data()
            for try await byte in bytes {
                guard buffer.count < maximumResponseBytes else { throw S3Error.copySizeLimit }
                buffer.append(byte)
                if buffer.count % 65536 == 0 { try Task.checkCancellation() }
            }
            data = buffer
            response = streamedResponse
        } else {
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else {
            throw S3Error.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown"
            throw S3Error.httpError(http.statusCode, msg)
        }
        return (data, http)
    }

    // MARK: - URI Encoding (AWS SigV4 compliant)

    private func uriEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    // MARK: - Crypto helpers

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func hmacSHA256(key: Data, data: Data) -> Data {
        let hmac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return Data(hmac)
    }

    private func getSignatureKey(_ key: String, dateStamp: String, regionName: String, serviceName: String) -> Data {
        let kDate = hmacSHA256(key: "AWS4\(key)".data(using: .utf8)!, data: dateStamp.data(using: .utf8)!)
        let kRegion = hmacSHA256(key: kDate, data: regionName.data(using: .utf8)!)
        let kService = hmacSHA256(key: kRegion, data: serviceName.data(using: .utf8)!)
        return hmacSHA256(key: kService, data: "aws4_request".data(using: .utf8)!)
    }
}

// MARK: - Models

struct S3ListResult: Sendable {
    let objects: [S3Object]
    let commonPrefixes: [String]
    let nextContinuationToken: String?
}

struct S3Object: Identifiable, Sendable {
    let key: String
    let size: Int
    let lastModified: String

    var id: String { key }

    var name: String {
        key.components(separatedBy: "/").last ?? key
    }

    var sizeDisplay: String {
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return "\(size / 1024) KB" }
        if size < 1024 * 1024 * 1024 { return "\(size / (1024 * 1024)) MB" }
        return String(format: "%.1f GB", Double(size) / (1024 * 1024 * 1024))
    }
}

// MARK: - XML Parser

enum S3XMLParser {
    static func parseListResult(_ data: Data) throws -> S3ListResult {
        let parser = XMLParser(data: data)
        let delegate = ListParser()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), delegate.hasRoot, !delegate.invalid,
              !delegate.isTruncated || delegate.token != nil else {
            throw S3Error.invalidResponse
        }
        return S3ListResult(objects: delegate.objects, commonPrefixes: delegate.prefixes, nextContinuationToken: delegate.token)
    }

    private final class ListParser: NSObject, XMLParserDelegate {
        var objects: [S3Object] = []
        var prefixes: [String] = []
        var token: String?
        var isTruncated = false
        var hasRoot = false
        var invalid = false
        private var elements: [String] = []
        private var text = ""
        private var key: String?
        private var size: Int?
        private var modified = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            if elements.isEmpty { hasRoot = elementName == "ListBucketResult" }
            elements.append(elementName)
            text = ""
            if elementName == "Contents" { key = nil; size = nil; modified = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard let value = String(data: CDATABlock, encoding: .utf8) else { invalid = true; return }
            text += value
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let parent = elements.dropLast().last
            if parent == "Contents" {
                switch elementName {
                case "Key": key = text
                case "Size": size = Int(text)
                case "LastModified": modified = text
                default: break
                }
            } else if parent == "CommonPrefixes", elementName == "Prefix" {
                prefixes.append(text)
            } else if parent == "ListBucketResult" {
                switch elementName {
                case "NextContinuationToken": token = text.isEmpty ? nil : text
                case "IsTruncated": isTruncated = text == "true"
                case "Contents":
                    if let key, !key.isEmpty, let size, size >= 0 {
                        objects.append(S3Object(key: key, size: size, lastModified: modified))
                    } else { invalid = true }
                default: break
                }
            }
            elements.removeLast()
            text = ""
        }
    }
}

// MARK: - Errors

enum S3Error: LocalizedError {
    case copySizeLimit
    case securityMismatch
    case invalidURL(String)
    case invalidResponse
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .securityMismatch: return String(localized: "Object ownership, permissions or tags could not be preserved. Backup data has been kept.")
        case .copySizeLimit: return String(localized: "Pause and restore support objects up to 64 MiB each. No source data was deleted. Use an external S3 transfer tool for larger objects.")
        case .invalidURL(let url): return "Invalid S3 URL: \(url)"
        case .invalidResponse: return "Invalid S3 response"
        case .httpError(let code, let msg): return "S3 error (\(code)): \(msg)"
        }
    }
}

struct S3ObjectSecurity: Codable, Equatable, Sendable {
    let acl: Data
    let tags: Data

    private struct Grant: Hashable {
        let type: String
        let identity: String
        let permission: String
    }

    private func root(_ data: Data, named name: String) throws -> XMLElement {
        guard let text = String(data: data, encoding: .utf8),
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
              let root = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]).rootElement(),
              root.localName == name else { throw S3Error.invalidResponse }
        return root
    }

    private func policy() throws -> (owner: String, grants: Set<Grant>) {
        let root = try root(acl, named: "AccessControlPolicy")
        guard let owner = root.elements(forName: "Owner").first?.elements(forName: "ID").first?.stringValue, !owner.isEmpty,
              let list = root.elements(forName: "AccessControlList").first else { throw S3Error.invalidResponse }
        var grants: Set<Grant> = []
        for grant in list.elements(forName: "Grant") {
            guard let grantee = grant.elements(forName: "Grantee").first,
                  let type = grantee.attributes?.first(where: { $0.localName == "type" })?.stringValue,
                  let field = ["CanonicalUser": "ID", "Group": "URI", "AmazonCustomerByEmail": "EmailAddress"][type],
                  let identity = grantee.elements(forName: field).first?.stringValue, !identity.isEmpty,
                  let permission = grant.elements(forName: "Permission").first?.stringValue,
                  ["FULL_CONTROL", "READ", "WRITE", "READ_ACP", "WRITE_ACP"].contains(permission) else { throw S3Error.invalidResponse }
            grants.insert(Grant(type: type, identity: identity, permission: permission))
        }
        guard !grants.isEmpty else { throw S3Error.invalidResponse }
        return (owner, grants)
    }

    private func tagSet() throws -> [String: String] {
        let root = try root(tags, named: "Tagging")
        guard let set = root.elements(forName: "TagSet").first else { throw S3Error.invalidResponse }
        var result: [String: String] = [:]
        for tag in set.elements(forName: "Tag") {
            guard let key = tag.elements(forName: "Key").first?.stringValue, !key.isEmpty,
                  let value = tag.elements(forName: "Value").first?.stringValue,
                  result.updateValue(value, forKey: key) == nil else { throw S3Error.invalidResponse }
        }
        return result
    }

    func validate() throws { _ = try policy(); _ = try tagSet() }
    func ownerID() throws -> String { try policy().owner }
    func isPrivate() throws -> Bool {
        let policy = try policy()
        return policy.grants == [Grant(type: "CanonicalUser", identity: policy.owner, permission: "FULL_CONTROL")]
    }
    func matches(_ other: S3ObjectSecurity) throws -> Bool {
        let first = try policy(), second = try other.policy()
        return try first.owner == second.owner && first.grants == second.grants && tagSet() == other.tagSet()
    }
}
