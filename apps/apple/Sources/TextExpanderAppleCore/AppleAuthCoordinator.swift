import CryptoKit
import Foundation
import Security

public struct ApplePkcePair: Sendable, Equatable {
    public let codeVerifier: String
    public let codeChallenge: String
    public let codeChallengeMethod: String
    public let state: String
}

public enum AppleAuthError: Error, Sendable, Equatable {
    case invalidClientID
    case invalidRedirectURI
    case disallowedScope(String)
    case missingRequiredScopes
    case callbackError(String)
    case csrfStateMismatch
    case missingAuthorizationCode
    case malformedIdToken
    case randomGenerationFailed(Int32)
}

/// Google OAuth 2.0 PKCE coordinator for `ASWebAuthenticationSession` (iOS/iPadOS/visionOS)
/// and RFC 8252 loopback (`127.0.0.1:<port>`) on macOS, requesting strictly `openid` + `drive.appdata`.
public enum AppleAuthCoordinator {
    public static let openIdScope = "openid"
    public static let driveAppDataScope = "https://www.googleapis.com/auth/drive.appdata"
    public static let allowedScopes = [openIdScope, driveAppDataScope]
    public static let customSchemePrefix = "com.crispvane.snipvane://"
    public static let googleAuthEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"

    public static func validateRequestedScopes(_ scopes: [String]) throws -> [String] {
        guard !scopes.isEmpty else {
            throw AppleAuthError.missingRequiredScopes
        }
        var unique: [String] = []
        for s in scopes {
            guard allowedScopes.contains(s) else {
                throw AppleAuthError.disallowedScope(s)
            }
            if !unique.contains(s) {
                unique.append(s)
            }
        }
        guard unique.contains(openIdScope), unique.contains(driveAppDataScope) else {
            throw AppleAuthError.missingRequiredScopes
        }
        return unique
    }

    public static func validateRedirectURI(_ uriString: String) throws -> String {
        let trimmed = uriString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("://") else {
            throw AppleAuthError.invalidRedirectURI
        }
        if trimmed.hasPrefix(customSchemePrefix) {
            return trimmed
        }
        if let url = URL(string: trimmed),
           url.scheme?.lowercased() == "http",
           let host = url.host?.lowercased(),
           (host == "127.0.0.1" || host == "localhost"),
           url.port != nil {
            return trimmed
        }
        throw AppleAuthError.invalidRedirectURI
    }

    public static func generatePkcePair() throws -> ApplePkcePair {
        let verifierBytes = try randomBytes(count: 48)
        let stateBytes = try randomBytes(count: 24)

        let verifier = base64UrlEncode(verifierBytes)
        let state = base64UrlEncode(stateBytes)
        let challengeDigest = Data(SHA256.hash(data: Data(verifier.utf8)))
        let challenge = base64UrlEncode(challengeDigest)

        return ApplePkcePair(
            codeVerifier: verifier,
            codeChallenge: challenge,
            codeChallengeMethod: "S256",
            state: state
        )
    }

    public static func buildAuthorizationURL(
        clientID: String,
        redirectURI: String,
        pkce: ApplePkcePair,
        scopes: [String] = allowedScopes
    ) throws -> URL {
        let cleanClient = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanClient.isEmpty else {
            throw AppleAuthError.invalidClientID
        }
        let safeRedirect = try validateRedirectURI(redirectURI)
        let safeScopes = try validateRequestedScopes(scopes)

        var components = URLComponents(string: googleAuthEndpoint)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: cleanClient),
            URLQueryItem(name: "redirect_uri", value: safeRedirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: safeScopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: pkce.codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "prompt", value: "select_account"),
        ]
        guard let finalURL = components.url else {
            throw AppleAuthError.invalidRedirectURI
        }
        return finalURL
    }

    public static func parseCallbackAndVerifyCSRF(
        callbackURL: URL,
        expectedState: String
    ) throws -> String {
        let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []

        if let errorValue = items.first(where: { $0.name == "error" })?.value, !errorValue.isEmpty {
            throw AppleAuthError.callbackError(errorValue)
        }
        let returnedState = items.first(where: { $0.name == "state" })?.value
        guard !expectedState.isEmpty, returnedState == expectedState else {
            throw AppleAuthError.csrfStateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw AppleAuthError.missingAuthorizationCode
        }
        return code
    }

    public static func buildTokenExchangeForm(
        clientID: String,
        redirectURI: String,
        code: String,
        codeVerifier: String
    ) throws -> [String: String] {
        let cleanClient = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanClient.isEmpty else {
            throw AppleAuthError.invalidClientID
        }
        let safeRedirect = try validateRedirectURI(redirectURI)
        return [
            "client_id": cleanClient,
            "redirect_uri": safeRedirect,
            "code": code,
            "code_verifier": codeVerifier,
            "grant_type": "authorization_code",
        ]
    }

    public static func extractSubjectFromIdToken(_ idToken: String) throws -> String {
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[1].isEmpty else {
            throw AppleAuthError.malformedIdToken
        }
        let payloadData = try base64UrlDecode(String(parts[1]))
        guard let object = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let sub = object["sub"] as? String,
              !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppleAuthError.malformedIdToken
        }
        return sub
    }

    /// Satisfies App Store Guideline 5.1.1(v): wipes Keychain credentials and shared App Group index.
    public static func performAccountDeletionWipe(
        keychain: any KeychainBacking,
        appGroupStore: AppGroupIndexStore
    ) throws {
        // A Keychain error must not leave snippet text on disk.
        let credentials = Result { try keychain.wipeAll() }
        try appGroupStore.wipeIndex()
        try credentials.get()
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { buf in
            SecRandomCopyBytes(kSecRandomDefault, count, buf.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw AppleAuthError.randomGenerationFailed(status)
        }
        return bytes
    }

    public static func base64UrlEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64UrlDecode(_ input: String) throws -> Data {
        var normalized = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder > 0 {
            normalized += String(repeating: "=", count: 4 - remainder)
        }
        guard let decoded = Data(base64Encoded: normalized) else {
            throw AppleAuthError.malformedIdToken
        }
        return decoded
    }
}
