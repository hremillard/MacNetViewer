import CryptoKit
import Foundation
import Security

struct OpenAIIdentity: Decodable {
    let iss, sub, nonce: String
    let email: String?
    let exp: TimeInterval

    private struct Header: Decodable { let kid, alg: String }
    private struct KeySet: Decodable {
        struct Key: Decodable {
            let kid, kty: String
            let x5c: [String]?
            let alg, use: String?
        }
        let keys: [Key]
    }

    static func verify(_ token: String, jwks: Data, client: String, nonce: String) throws -> Self {
        let parts = token.components(separatedBy: ".")
        guard parts.count == 3, let headerData = Data(base64URL: parts[0]),
              let claims = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2])
        else { throw AnalyzerError.login }
        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: headerData)
        let keys = try decoder.decode(KeySet.self, from: jwks)
        // Trust only the certificate in OpenAI's HTTPS JWKS, never a token-supplied key or URL.
        guard header.alg == "RS256",
              let jwk = keys.keys.first(where: { $0.kid == header.kid && $0.kty == "RSA" }),
              (jwk.alg ?? "RS256") == "RS256", (jwk.use ?? "sig") == "sig",
              let encoded = jwk.x5c?.first, let der = Data(base64Encoded: encoded),
              let cert = SecCertificateCreateWithData(nil, der as CFData), let key = SecCertificateCopyKey(cert),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil)
        else { throw AnalyzerError.login }
        return try validate(claims, client: client, nonce: nonce)
    }

    static func validate(_ claims: Data, client: String, nonce: String) throws -> Self {
        let identity = try JSONDecoder().decode(Self.self, from: claims)
        let fields = try JSONSerialization.jsonObject(with: claims) as? [String: Any]
        let audience = fields?["aud"] as? [String] ?? [fields?["aud"] as? String ?? ""]
        let party = fields?["azp"] as? String
        guard identity.iss == AuthorizationAttempt.issuer, identity.nonce == nonce,
              !identity.sub.isEmpty, identity.exp > Date().timeIntervalSince1970,
              audience.contains(client), party == client || (party == nil && audience.count == 1)
        else { throw AnalyzerError.login }
        return identity
    }
}

struct ChatGPTAccount {
    struct Registration: Codable, Identifiable {
        let id: String
        let subjectHash: String
        var label: String { "ChatGPT · " + id.suffix(8) }
    }

    struct Model: Decodable, Identifiable {
        let slug, display_name, visibility: String
        var id: String { slug }
    }

    private struct Tokens: Decodable {
        let access_token, token_type: String
        let refresh_token, id_token, scope: String?
        let expires_in: TimeInterval
    }

    let registration: Registration
    let email: String?
    private(set) var access: String
    private var refresh: String?
    private var expiry: Date

    private static let issuer = AuthorizationAttempt.issuer
    private static let resource = AuthorizationAttempt.resource

    @MainActor static func connect(_ previous: Registration?) async throws -> Self {
        let defaults = UserDefaults.standard
        let hostID = defaults.string(forKey: "chatGPTHost") ?? "urn:uuid:" + UUID().uuidString.lowercased()
        defaults.set(hostID, forKey: "chatGPTHost")
        let attempt = AuthorizationAttempt(client: previous?.id, hostID: hostID)
        let listener = try BrowserSignIn()
        let grant = try await listener.run(attempt)
        try Task.checkCancellation()
        let tokens = try await exchange(["grant_type": "authorization_code", "client_id": grant.client,
                                         "redirect_uri": grant.redirect, "resource": resource,
                                         "code": grant.code, "code_verifier": attempt.verifier])
        guard let token = tokens.id_token else { throw AnalyzerError.login }
        let jwks = try await AnalyzerNetwork.fetch(URLRequest(url: URL(string: issuer + "/.well-known/jwks.json")!))
        let identity = try OpenAIIdentity.verify(token, jwks: jwks, client: grant.client, nonce: attempt.nonce)
        let hash = Data(SHA256.hash(data: Data(identity.sub.utf8))).base64URL
        guard previous == nil || previous?.subjectHash == hash else { throw AnalyzerError.login }
        return Self(registration: Registration(id: grant.client, subjectHash: hash), email: identity.email,
                    access: tokens.access_token, refresh: tokens.refresh_token,
                    expiry: Date().addingTimeInterval(tokens.expires_in))
    }

    private static func form(_ endpoint: String, _ values: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: issuer + "/api/accounts/oauth/" + endpoint)!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = values.map { key, value in key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }
        request.httpBody = Data(body.joined(separator: "&").utf8)
        return request
    }

    private static func exchange(_ fields: [String: String]) async throws -> Tokens {
        let (data, response) = try await AnalyzerNetwork.session.data(for: form("token", fields))
        if (response as? HTTPURLResponse)?.statusCode == 400 { throw AnalyzerError.expired }
        try AnalyzerNetwork.check(response)
        let tokens = try JSONDecoder().decode(Tokens.self, from: data)
        guard tokens.token_type.lowercased() == "bearer", !tokens.access_token.isEmpty, tokens.expires_in > 0
        else { throw AnalyzerError.login }
        if fields["grant_type"] == "authorization_code" || tokens.scope != nil {
            guard tokens.scope?.split(separator: " ").contains("chatgpt.tokens.use.direct") == true
            else { throw AnalyzerError.permission }
        }
        return tokens
    }

    mutating func renewIfNeeded() async throws {
        guard expiry.timeIntervalSinceNow < 90 else { return }
        guard let refresh else { throw AnalyzerError.expired }
        let next = try await Self.exchange(["grant_type": "refresh_token", "refresh_token": refresh,
                                            "resource": Self.resource, "client_id": registration.id])
        access = next.access_token
        self.refresh = next.refresh_token ?? refresh
        expiry = Date().addingTimeInterval(next.expires_in)
    }

    func revoke() async throws {
        guard let refresh else { return }
        let request = Self.form("revoke", ["client_id": registration.id, "token": refresh,
                                            "token_type_hint": "refresh_token"])
        do { _ = try await AnalyzerNetwork.fetch(request) }
        catch {
            try await Task.sleep(for: .seconds(1))
            _ = try await AnalyzerNetwork.fetch(request)
        }
    }

    func models() async throws -> [Model] {
        struct Catalog: Decodable { let models: [Model] }
        var request = URLRequest(url: URL(string: Self.resource + "/models")!)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let data = try await AnalyzerNetwork.fetch(request, limit: 8_000_000)
        let choices = try JSONDecoder().decode(Catalog.self, from: data).models.filter { $0.visibility == "list" }
        guard !choices.isEmpty else { throw AnalyzerError.permission }
        return choices
    }
}
