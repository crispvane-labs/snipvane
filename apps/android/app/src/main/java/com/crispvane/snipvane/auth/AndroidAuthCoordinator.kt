package com.crispvane.snipvane.auth

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.credentials.ClearCredentialStateRequest
import androidx.credentials.CredentialManager
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

enum class AndroidAuthStrategy {
    GMS_CREDENTIAL_MANAGER,
    SYSTEM_BROWSER_PKCE_FALLBACK,
}

data class PkceBundle(
    val codeVerifier: String,
    val codeChallenge: String,
    val state: String,
)

data class OAuthCallbackResult(
    val code: String,
    val state: String,
)

/**
 * Dual-path Google OAuth orchestrator:
 * 1. Standard GMS devices: Credential Manager + Google Identity `AuthorizationClient`.
 * 2. GMS-free forks (GrapheneOS, LineageOS, /e/OS) & Fire OS: System browser S256 PKCE via `com.crispvane.snipvane.oauth://callback`.
 *
 * Strictly enforces Non-Sensitive scopes (`openid` and `https://www.googleapis.com/auth/drive.appdata`).
 */
object AndroidAuthCoordinator {
    const val OPENID_SCOPE = "openid"
    const val DRIVE_APPDATA_SCOPE = "https://www.googleapis.com/auth/drive.appdata"
    val ALLOWED_SCOPES = setOf(OPENID_SCOPE, DRIVE_APPDATA_SCOPE)

    const val CUSTOM_SCHEME_REDIRECT = "com.crispvane.snipvane.oauth://callback"
    const val GOOGLE_AUTH_ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth"

    private const val KEY_VERIFIER = "oauth_pkce_verifier"
    private const val KEY_STATE = "oauth_csrf_state"
    private const val KEY_CLIENT_ID = "oauth_client_id"

    fun selectStrategy(hasGooglePlayServices: Boolean): AndroidAuthStrategy =
        if (hasGooglePlayServices) {
            AndroidAuthStrategy.GMS_CREDENTIAL_MANAGER
        } else {
            AndroidAuthStrategy.SYSTEM_BROWSER_PKCE_FALLBACK
        }

    fun validateRequestedScopes(scopes: Collection<String>): List<String> {
        require(scopes.isNotEmpty()) { "OAuth scopes must not be empty" }
        val distinct = scopes.distinct()
        for (s in distinct) {
            require(ALLOWED_SCOPES.contains(s)) { "Disallowed OAuth scope requested: $s" }
        }
        require(distinct.contains(OPENID_SCOPE) && distinct.contains(DRIVE_APPDATA_SCOPE)) {
            "Both openid and drive.appdata scopes are required"
        }
        return distinct
    }

    fun generatePkceBundle(): PkceBundle {
        val rng = SecureRandom()
        val verifierBytes = ByteArray(48)
        val stateBytes = ByteArray(24)
        rng.nextBytes(verifierBytes)
        rng.nextBytes(stateBytes)

        val enc = Base64.getUrlEncoder().withoutPadding()
        val codeVerifier = enc.encodeToString(verifierBytes)
        val state = enc.encodeToString(stateBytes)

        val digest = MessageDigest.getInstance("SHA-256")
            .digest(codeVerifier.toByteArray(StandardCharsets.US_ASCII))
        val codeChallenge = enc.encodeToString(digest)

        return PkceBundle(
            codeVerifier = codeVerifier,
            codeChallenge = codeChallenge,
            state = state,
        )
    }

    fun buildCustomSchemeAuthUrl(
        clientId: String,
        pkce: PkceBundle,
        redirectUri: String = CUSTOM_SCHEME_REDIRECT,
        scopes: Collection<String> = ALLOWED_SCOPES,
    ): String {
        val trimmedClientId = clientId.trim()
        require(trimmedClientId.isNotEmpty()) { "Google OAuth Client ID is required" }
        val safeScopes = validateRequestedScopes(scopes)
        require(redirectUri.startsWith("com.crispvane.snipvane.oauth://")) {
            "Custom scheme redirect URI must use com.crispvane.snipvane.oauth://"
        }

        val enc = { s: String -> URLEncoder.encode(s, StandardCharsets.UTF_8.name()) }
        return buildString {
            append(GOOGLE_AUTH_ENDPOINT)
            append("?client_id=").append(enc(trimmedClientId))
            append("&redirect_uri=").append(enc(redirectUri))
            append("&response_type=code")
            append("&scope=").append(enc(safeScopes.joinToString(" ")))
            append("&code_challenge=").append(enc(pkce.codeChallenge))
            append("&code_challenge_method=S256")
            append("&state=").append(enc(pkce.state))
            append("&prompt=select_account")
        }
    }

    fun parseCallbackAndVerifyCsrf(
        code: String?,
        state: String?,
        error: String?,
        expectedState: String,
    ): OAuthCallbackResult {
        if (!error.isNullOrBlank()) {
            throw IllegalStateException("OAuth authorization declined: $error")
        }
        if (expectedState.isBlank() || state != expectedState) {
            throw SecurityException("OAuth CSRF state mismatch")
        }
        val cleanCode = code?.takeIf { it.isNotBlank() }
            ?: throw IllegalStateException("Authorization code missing from OAuth callback")
        return OAuthCallbackResult(code = cleanCode, state = expectedState)
    }

    fun launchSystemBrowserPkce(context: Context, clientId: String) {
        val pkce = generatePkceBundle()
        KeystoreVault.putSecret(context, KEY_VERIFIER, pkce.codeVerifier)
        KeystoreVault.putSecret(context, KEY_STATE, pkce.state)
        KeystoreVault.putSecret(context, KEY_CLIENT_ID, clientId.trim())

        val authUrl = buildCustomSchemeAuthUrl(clientId, pkce)
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(authUrl)).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
    }

    fun handleRedirectCallback(context: Context, uri: Uri): OAuthCallbackResult {
        val expectedState = KeystoreVault.getSecret(context, KEY_STATE).orEmpty()
        return parseCallbackAndVerifyCsrf(
            code = uri.getQueryParameter("code"),
            state = uri.getQueryParameter("state"),
            error = uri.getQueryParameter("error"),
            expectedState = expectedState,
        )
    }

    suspend fun clearAllAuthState(context: Context) {
        try {
            CredentialManager.create(context).clearCredentialState(ClearCredentialStateRequest())
        } catch (_: Exception) {
            // Non-GMS devices omit Credential Manager state cleanly.
        }
        KeystoreVault.wipeAll(context)
    }
}
