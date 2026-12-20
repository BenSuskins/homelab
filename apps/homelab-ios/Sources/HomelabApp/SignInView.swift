import HomelabCore
import SwiftUI
import UIKit
import AuthenticationServices
import CryptoKit

struct SignInView: View {
    let message: String?
    @AppStorage("serverOrigin") private var address = ""
    @State private var failure: String?
    @State private var login = BrowserLogin()
    @State private var busy = false


    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()

            ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 14) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(palette.accent)

                    Text("Homelab")
                        .font(Typeface.title)
                        .foregroundStyle(palette.textPrimary)

                    Text("Run the workflows, merge the pull requests, and watch the hosts.")
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                }

                VStack(spacing: 12) {
                    if let message = failure ?? message {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                            Text(message)
                                .font(Typeface.caption)
                                .multilineTextAlignment(.leading)
                        }
                        .foregroundStyle(palette.warning)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: Metrics.innerCorner, style: .continuous)
                                .fill(palette.warning.opacity(0.1))
                        )
                    }

                    TextField("https://homelab.example.org", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Backend address")
                        .disabled(busy)
                    Button {
                        busy = true
                        failure = nil
                        Task {
                            defer { busy = false }
                            do {
                                let backend = try await login.connect(address)
                                session.useBackend(backend)
                            } catch {
                                failure = "Could not sign in. Check the server address and your Authelia access."
                            }
                        }
                    } label: {
                        Text(busy ? "Connecting…" : "Sign in with Authelia")
                            .font(Typeface.body)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(
                                RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                                    .fill(palette.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(busy || address.isEmpty)
                    .frame(minHeight: 52)

                    Button("Explore demo") { session.startDemo() }.disabled(busy)
                        .font(Typeface.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)

                    Text("Enter the HTTPS address of your Homelab server.")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity, minHeight: 520)
            .padding(.vertical, 24)
            }
        }
    }
}

/// The device flow's middle step. The user code is the whole screen, because
/// the user is about to copy it onto another device by eye.
struct DeviceCodeView: View {
    let grant: DeviceCodeGrant

    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    @State private var hasCopied = false

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()

            VStack(spacing: 22) {
                Spacer()

                Text("Enter this code on GitHub")
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)

                // Tappable, because the next thing that happens is that you
                // leave for Safari and have to reproduce it there.
                Button {
                    UIPasteboard.general.string = grant.userCode
                    withAnimation { hasCopied = true }
                } label: {
                    VStack(spacing: 6) {
                        Text(grant.userCode)
                            .font(.largeTitle.monospaced().weight(.bold))
                            .foregroundStyle(palette.textPrimary)
                            .tracking(3)

                        HStack(spacing: 4) {
                            Image(systemName: hasCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 9, weight: .bold))
                            Text(hasCopied ? "Copied" : "Tap to copy")
                                .font(Typeface.footnote)
                        }
                        .foregroundStyle(hasCopied ? palette.positive : palette.textTertiary)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .background(
                        RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                            .fill(palette.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: Metrics.hairline)
                    )
                }
                .buttonStyle(.plain)
                .frame(minHeight: 56)
                .accessibilityLabel("Copy code \(grant.userCode)")

                Button {
                    openURL(grant.verificationURL)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "safari")
                            .font(.system(size: 12))
                        Text("Open github.com/login/device")
                            .font(Typeface.body)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                            .fill(palette.accent)
                    )
                }
                .buttonStyle(.plain)
                .frame(minHeight: 52)

                VStack(spacing: 6) {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini).tint(palette.textTertiary)
                        Text("Waiting for authorisation…")
                            .font(Typeface.caption)
                            .foregroundStyle(palette.textSecondary)
                    }

                    // The flow survives being backgrounded now, so a failed
                    // poll is worth a line rather than a trip back to sign-in.
                    Text(
                        session.authorisationNotice
                            ?? "Leaving the app is fine — this keeps waiting."
                    )
                    .font(Typeface.footnote)
                    .foregroundStyle(
                        session.authorisationNotice == nil
                            ? palette.textTertiary
                            : palette.warning
                    )
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Button("Cancel") {
                    session.cancelSignIn()
                }
                .font(Typeface.caption)
                .foregroundStyle(palette.textSecondary)
                .padding(.bottom, 32)
            }
            .padding(.horizontal, 28)
        }
    }
}

@MainActor
private final class BrowserLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var browser: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? UIWindow()
    }

    func connect(_ address: String) async throws -> Backend {
        guard let origin = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              origin.scheme == "https", origin.host != nil, origin.user == nil, origin.password == nil,
              origin.query == nil, origin.fragment == nil, ["", "/"].contains(origin.path) else {
            throw URLError(.badURL)
        }
        struct Bootstrap: Decodable { let version: Int }
        let (data, response) = try await Backend.network.data(from: origin.appendingPathComponent("v1/bootstrap"))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              try JSONDecoder().decode(Bootstrap.self, from: data).version == 1 else {
            throw URLError(.badServerResponse)
        }
        let verifier = UUID().uuidString + UUID().uuidString
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = origin.appendingPathComponent("v1/login").appending(queryItems: [
            URLQueryItem(name: "challenge", value: challenge)
        ])
        defer { browser = nil }
        let code: String = try await withCheckedThrowingContinuation { continuation in
            let flow = ASWebAuthenticationSession(url: url, callbackURLScheme: "homelab") { result, error in
                guard let result, result.host == "login",
                      let code = URLComponents(url: result, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "code" })?.value else {
                    continuation.resume(throwing: error ?? URLError(.cancelled))
                    return
                }
                continuation.resume(returning: code)
            }
            browser = flow
            flow.presentationContextProvider = self
            if !flow.start() { continuation.resume(throwing: URLError(.cannotConnectToHost)) }
        }
        return try await Backend.connect(origin: origin, code: code, verifier: verifier)
    }
}
