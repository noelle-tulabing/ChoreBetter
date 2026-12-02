import SwiftUI

struct SupabaseSignInView: View {
    @Bindable var model: SupabaseAuthModel
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var isCreatingAccount = false

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 42, weight: .medium))
                Text("ChoreBetter")
                    .font(.largeTitle.bold())
                Text(isCreatingAccount ? "Create an account for your household" : "Sign in with your household account")
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 14) {
                TextField("Email", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("supabaseEmail")

                SecureField("Password", text: $password)
                    .textContentType(isCreatingAccount ? .newPassword : .password)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("supabasePassword")

                if isCreatingAccount {
                    SecureField("Confirm password", text: $confirmPassword)
                        .textContentType(.newPassword)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("supabaseConfirmPassword")
                }

                if let message = model.errorMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("supabaseAuthError")
                }

                if let message = model.infoMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("supabaseAuthInfo")
                }

                Button {
                    Task {
                        if isCreatingAccount {
                            await model.createAccount(email: email, password: password)
                        } else {
                            await model.signIn(email: email, password: password)
                        }
                    }
                } label: {
                    HStack {
                        if model.isLoading { ProgressView().tint(.white) }
                        Text(isCreatingAccount ? "Create account" : "Sign in")
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isLoading || email.isEmpty || password.isEmpty || (isCreatingAccount && (confirmPassword.isEmpty || password != confirmPassword)))
                .accessibilityIdentifier("supabaseSignIn")

                Button(isCreatingAccount ? "Already have an account? Sign in" : "Don't have an account? Create one") {
                    isCreatingAccount.toggle()
                    confirmPassword = ""
                    model.errorMessage = nil
                    model.infoMessage = nil
                }
                .font(.footnote.weight(.medium))
                .disabled(model.isLoading)
                .accessibilityIdentifier("supabaseToggleAccountMode")
            }
            .frame(maxWidth: 360)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}
