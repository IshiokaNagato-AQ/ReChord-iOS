// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

struct RootView: View {
    @State private var auth = AuthStore()

    var body: some View {
        Group {
            if auth.isRestoring {
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView("Checking account…")
                        .foregroundStyle(.white)
                }
            } else if auth.isAuthenticated {
                ContentView(auth: auth)
            } else {
                LoginView(auth: auth)
            }
        }
        .task {
            if auth.isRestoring {
                await auth.restore()
            }
        }
    }
}

struct LoginView: View {
    let auth: AuthStore

    @State private var isRegistering = false
    @State private var email = ""
    @State private var password = ""
    @State private var displayName = ""

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.12, green: 0.11, blue: 0.24),
                    Color(red: 0.05, green: 0.06, blue: 0.10),
                    Color(red: 0.03, green: 0.03, blue: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 8) {
                        Image(systemName: "music.note.house.fill")
                            .font(.system(size: 46))
                            .foregroundStyle(Color.accentColor)
                        Text("ReChord")
                            .font(.largeTitle.bold())
                        Text(isRegistering ? "Create your account" : "Sign in to your music")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 56)

                    VStack(spacing: 14) {
                        fieldLabel("Server URL")
                        TextField("http://192.168.1.10:8787", text: Bindable(auth).serverURLText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .textFieldStyle(.roundedBorder)

                        fieldLabel("Email")
                        TextField("you@example.com", text: $email)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.emailAddress)
                            .textFieldStyle(.roundedBorder)

                        if isRegistering {
                            fieldLabel("Display Name")
                            TextField("Your name", text: $displayName)
                                .textFieldStyle(.roundedBorder)
                        }

                        fieldLabel("Password")
                        SecureField("At least 8 characters", text: $password)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(18)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if let errorMessage = auth.errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }

                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            if auth.isBusy {
                                ProgressView().controlSize(.small)
                            }
                            Text(auth.isBusy ? "Please wait…" : (isRegistering ? "Create Account" : "Sign In"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(auth.isBusy || email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)

                    Button(isRegistering ? "I already have an account" : "New here? Create an account") {
                        isRegistering.toggle()
                        auth.clearError()
                    }
                    .font(.footnote)
                    .disabled(auth.isBusy)

                    Text("The server is the ReChord backend in the `backend` folder. On a phone, use your computer's LAN address, like http://192.168.1.10:8787.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func submit() async {
        if isRegistering {
            await auth.register(email: email, password: password, displayName: displayName)
        } else {
            await auth.login(email: email, password: password)
        }
    }
}
