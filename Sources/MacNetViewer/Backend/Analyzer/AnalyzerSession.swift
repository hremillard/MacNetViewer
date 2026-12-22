import SwiftUI

/// Shared between snapshots. The app never saves access or refresh tokens to disk.
@MainActor final class AnalyzerSession: ObservableObject {
    @Published var catalogs: Catalogs?
    @Published private(set) var account: ChatGPTAccount?
    @Published private(set) var models: [ChatGPTAccount.Model] = []
    @Published var model = ""
    @Published var busy: String?
    @Published private(set) var registrations: [ChatGPTAccount.Registration] = {
        guard let data = UserDefaults.standard.data(forKey: "chatGPTRegistrations") else { return [] }
        return (try? JSONDecoder().decode([ChatGPTAccount.Registration].self, from: data)) ?? []
    }()

    func connect(_ registration: ChatGPTAccount.Registration?) async throws {
        let connected = try await ChatGPTAccount.connect(registration)
        try Task.checkCancellation()
        let saved = connected.registration
        if let existing = registrations.first(where: { $0.id == saved.id }) {
            guard existing.subjectHash == saved.subjectHash else { throw AnalyzerError.login }
        } else {
            registrations.append(saved)
            UserDefaults.standard.set(try JSONEncoder().encode(registrations), forKey: "chatGPTRegistrations")
        }
        account = connected
        try await loadModels()
    }

    func loadModels() async throws {
        let choices = try await authorized().models()
        try Task.checkCancellation()
        models = choices
        model = choices.first?.slug ?? ""
    }

    func authorized() async throws -> ChatGPTAccount {
        guard var current = account else { throw AnalyzerError.expired }
        try await current.renewIfNeeded()
        account = current
        return current
    }

    func disconnect() async throws {
        let old = account
        account = nil
        model = ""
        models = []
        try await old?.revoke()
    }
}
