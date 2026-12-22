import AppKit
import CryptoKit
import Network

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        let base64 = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }
}

struct AuthorizationAttempt {
    static let resource = "https://api.openai.com/v1"
    static let issuer = "https://auth.openai.com"
    let client: String?
    let hostID: String
    let state = UUID().uuidString
    let nonce = UUID().uuidString
    let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64URL }

    struct Grant {
        let code, client, redirect: String
    }

    func authorize(redirect: String) -> URL {
        var url = URLComponents(string: Self.issuer + "/api/accounts/authorize")!
        var parameters = [
            "client_id": client ?? "dynamic_agent_client", "ext_agent_host_id": hostID,
            "response_type": "code", "redirect_uri": redirect, "resource": Self.resource,
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        ]
        if client == nil { parameters["agent_name_hint"] = "MacNetViewer" }
        url.queryItems = parameters.map(URLQueryItem.init)
        return url.url!
    }

    func grant(target: String, redirect: String) throws -> Grant {
        guard target.hasPrefix("/auth/callback?"),
              let items = URLComponents(string: target)?.queryItems else { throw AnalyzerError.login }
        var values = [String: String]()
        for item in items {
            guard values[item.name] == nil else { throw AnalyzerError.login }
            values[item.name] = item.value ?? ""
        }
        guard values["state"] == state, (values["iss"] ?? Self.issuer) == Self.issuer
        else { throw AnalyzerError.login }
        if values["error"] != nil { throw AnalyzerError.permission }
        guard let code = values["code"], !code.isEmpty,
              let issued = values["client_id"] ?? client, issued != "dynamic_agent_client", !issued.isEmpty,
              client == nil || issued == client else { throw AnalyzerError.login }
        return Grant(code: code, client: issued, redirect: redirect)
    }
}

/// One short-lived listener per sign-in, bound only to IPv4 loopback.
@MainActor final class BrowserSignIn {
    private let listener: NWListener
    private var continuation: CheckedContinuation<AuthorizationAttempt.Grant, Error>?
    private var timeout: Task<Void, Never>?
    private var connections = [NWConnection]()

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func run(_ attempt: AuthorizationAttempt,
             open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) async throws -> AuthorizationAttempt.Grant {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending in
                continuation = pending
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(180))
                    if !Task.isCancelled { self?.finish(.failure(AnalyzerError.timeout)) }
                }
                listener.stateUpdateHandler = { [weak self] state in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        switch state {
                        case .ready:
                            guard let port = self.listener.port,
                                  open(attempt.authorize(redirect: Self.redirect(port))) else {
                                self.finish(.failure(AnalyzerError.browser))
                                return
                            }
                        case .failed: self.finish(.failure(AnalyzerError.browser))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    MainActor.assumeIsolated {
                        guard let self, self.connections.count < 8, let port = self.listener.port else {
                            connection.cancel()
                            return
                        }
                        self.connections.append(connection)
                        connection.start(queue: .main)
                        self.receive(connection, Data(), attempt, port)
                    }
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private static func redirect(_ port: NWEndpoint.Port) -> String {
        "http://127.0.0.1:\(port.rawValue)/auth/callback"
    }

    private func receive(_ connection: NWConnection, _ prefix: Data, _ attempt: AuthorizationAttempt,
                         _ port: NWEndpoint.Port) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, ended, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                let data = prefix + (bytes ?? Data())
                guard error == nil, data.count <= 16384, !data.isEmpty else {
                    self.connections.removeAll { $0 === connection }
                    connection.cancel()
                    return
                }
                let text = String(decoding: data, as: UTF8.self)
                if !ended && !text.contains("\r\n\r\n") {
                    self.receive(connection, data, attempt, port)
                    return
                }
                self.connections.removeAll { $0 === connection }
                let lines = text.components(separatedBy: "\r\n")
                let request = lines[0].split(separator: " ")
                var result: Result<AuthorizationAttempt.Grant, Error>?
                if request.count == 3, request[0] == "GET",
                   lines.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port.rawValue)" }) {
                    do {
                        result = .success(try attempt.grant(target: String(request[1]), redirect: Self.redirect(port)))
                    } catch AnalyzerError.permission {
                        result = .failure(AnalyzerError.permission)
                    } catch { /* Ignore stray browser requests and invalid state. */ }
                }
                let status = result == nil ? "400 Bad Request" : "200 OK"
                let body = result == nil ? "Invalid callback." : "Return to MacNetViewer to check your sign-in."
                let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                if let result { self.finish(result) }
            }
        }
    }

    private func finish(_ result: Result<AuthorizationAttempt.Grant, Error>) {
        timeout?.cancel()
        listener.cancel()
        connections.forEach { $0.cancel() }
        connections.removeAll()
        continuation?.resume(with: result)
        continuation = nil
    }
}
