import SwiftUI

@main
struct ChoreBetterApp: App {
    @State private var auth = SupabaseAuthModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if auth.client == nil {
                    ContentUnavailableView(
                        "Supabase isn't configured",
                        systemImage: "key.horizontal",
                        description: Text(auth.errorMessage ?? "Add the project's Supabase settings to the app target.")
                    )
                } else if auth.isLoading {
                    ProgressView("Checking session…")
                } else if auth.session != nil {
                    ContentView()
                        .safeAreaInset(edge: .top, spacing: 0) {
                            HStack(spacing: 10) {
                                Image(systemName: "person.crop.circle.badge.checkmark")
                                Text("Signed in · chore data is still demo-only")
                                    .font(.footnote)
                                Spacer()
                                Button("Sign out") {
                                    Task { await auth.signOut() }
                                }
                                .font(.footnote.weight(.semibold))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color(.secondarySystemBackground))
                        }
                } else {
                    SupabaseSignInView(model: auth)
                }
            }
        }
    }
}
