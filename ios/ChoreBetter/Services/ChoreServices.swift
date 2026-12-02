//
//  ChoreServices.swift
//  ChoreBetter
//

import Foundation
import Observation
import Supabase

enum SupabaseConfigurationError: LocalizedError {
    case missingURL
    case missingPublishableKey

    var errorDescription: String? {
        switch self {
        case .missingURL:
            "Add SUPABASE_URL to the app's Info settings."
        case .missingPublishableKey:
            "Add SUPABASE_PUBLISHABLE_KEY to the app's Info settings."
        }
    }
}

enum ChoreServices {
    static func makeSupabaseClient() throws -> SupabaseClient {
        guard
            let urlString = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String,
            let url = URL(string: urlString),
            url.scheme == "https",
            url.host != nil
        else {
            throw SupabaseConfigurationError.missingURL
        }

        guard
            let key = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_PUBLISHABLE_KEY") as? String,
            !key.isEmpty,
            !key.contains("YOUR_PUBLISHABLE_KEY")
        else {
            throw SupabaseConfigurationError.missingPublishableKey
        }

        return SupabaseClient(supabaseURL: url, supabaseKey: key)
    }
}

@MainActor
@Observable
final class SupabaseAuthModel {
    let client: SupabaseClient?
    private(set) var session: Session?
    private(set) var isLoading = true
    var errorMessage: String?
    var infoMessage: String?

    init() {
        do {
            client = try ChoreServices.makeSupabaseClient()
            observeAuthChanges()
        } catch {
            client = nil
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    func signIn(email: String, password: String) async {
        guard let client else { return }
        errorMessage = nil
        infoMessage = nil
        isLoading = true
        do {
            _ = try await client.auth.signIn(email: email, password: password)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    func createAccount(email: String, password: String) async {
        guard let client else { return }
        errorMessage = nil
        infoMessage = nil
        isLoading = true
        do {
            let response = try await client.auth.signUp(email: email, password: password)
            if response.session == nil {
                infoMessage = "Check your email for a confirmation link, then sign in."
                isLoading = false
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    func signOut() async {
        guard let client else { return }
        errorMessage = nil
        do {
            try await client.auth.signOut()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func observeAuthChanges() {
        guard let client else { return }
        Task {
            for await (event, session) in client.auth.authStateChanges {
                guard [.initialSession, .signedIn, .signedOut, .tokenRefreshed].contains(event) else {
                    continue
                }
                self.session = session
                self.isLoading = false
            }
        }
    }
}
