package dev.textexpander.android.test

import dev.textexpander.android.auth.AndroidAuthCoordinator
import dev.textexpander.android.auth.AndroidAuthStrategy
import dev.textexpander.android.core.AndroidFormFactor
import dev.textexpander.android.core.CaseTransformMode
import dev.textexpander.android.core.FallbackLocalEngineBridge
import dev.textexpander.android.core.SnippetRecord
import dev.textexpander.android.core.TriggerBoundaryMode
import dev.textexpander.android.ime.ImeInputGuard
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Base64

class AndroidComplianceAndImeTest {

    @Test
    fun imeInputGuardBlocksPasswordsOtpIncognitoAndPasswordManagers() {
        val textPassword = ImeInputGuard.TYPE_CLASS_TEXT or ImeInputGuard.TYPE_TEXT_VARIATION_PASSWORD
        val webPassword = ImeInputGuard.TYPE_CLASS_TEXT or ImeInputGuard.TYPE_TEXT_VARIATION_WEB_PASSWORD
        val numberPin = ImeInputGuard.TYPE_CLASS_NUMBER or ImeInputGuard.TYPE_NUMBER_VARIATION_PASSWORD

        assertTrue(ImeInputGuard.isSensitiveEditorInfo(textPassword, 0, "com.example.notes"))
        assertTrue(ImeInputGuard.isSensitiveEditorInfo(webPassword, 0, "com.example.browser"))
        assertTrue(ImeInputGuard.isSensitiveEditorInfo(numberPin, 0, "com.example.bank"))
        assertTrue(
            ImeInputGuard.isSensitiveEditorInfo(
                ImeInputGuard.TYPE_CLASS_TEXT,
                ImeInputGuard.IME_FLAG_NO_PERSONALIZED_LEARNING,
                "com.example.browser",
            ),
        )
        assertTrue(
            ImeInputGuard.isSensitiveEditorInfo(
                ImeInputGuard.TYPE_CLASS_TEXT,
                0,
                "com.x8bit.bitwarden",
            ),
        )
        assertFalse(
            ImeInputGuard.isSensitiveEditorInfo(
                ImeInputGuard.TYPE_CLASS_TEXT,
                0,
                "com.example.notes",
            ),
        )
    }

    @Test
    fun softKeyboardHidesOnHardwareKeyboardsAndGooglebookDesktop() {
        assertFalse(ImeInputGuard.shouldShowSoftKeyboard(true, AndroidFormFactor.ANDROID))
        assertFalse(ImeInputGuard.shouldShowSoftKeyboard(false, AndroidFormFactor.GOOGLE_BOOK))
        assertTrue(ImeInputGuard.shouldShowSoftKeyboard(false, AndroidFormFactor.ANDROID))
        assertTrue(ImeInputGuard.shouldPassthroughShortcut(ctrlPressed = true, altPressed = false, metaPressed = false))
        assertFalse(ImeInputGuard.shouldPassthroughShortcut(ctrlPressed = false, altPressed = false, metaPressed = false))
    }

    @Test
    fun authCoordinatorEnforcesMinimalScopesPkceChallengeAndCsrf() {
        assertEquals(
            AndroidAuthStrategy.GMS_CREDENTIAL_MANAGER,
            AndroidAuthCoordinator.selectStrategy(true),
        )
        assertEquals(
            AndroidAuthStrategy.SYSTEM_BROWSER_PKCE_FALLBACK,
            AndroidAuthCoordinator.selectStrategy(false),
        )

        val pkce = AndroidAuthCoordinator.generatePkceBundle()
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(pkce.codeVerifier.toByteArray(StandardCharsets.US_ASCII))
        assertEquals(Base64.getUrlEncoder().withoutPadding().encodeToString(digest), pkce.codeChallenge)

        val authUrl = AndroidAuthCoordinator.buildCustomSchemeAuthUrl(
            clientId = "android-client.apps.googleusercontent.com",
            pkce = pkce,
        )
        assertTrue(authUrl.contains("code_challenge_method=S256"))
        assertTrue(authUrl.contains("drive.appdata"))
        assertTrue(authUrl.contains("openid"))

        val broadScope = "https://www.googleapis.com/auth/" + "drive"
        var rejected = false
        try {
            AndroidAuthCoordinator.validateRequestedScopes(listOf("openid", broadScope))
        } catch (_: IllegalArgumentException) {
            rejected = true
        }
        assertTrue(rejected)

        val cb = AndroidAuthCoordinator.parseCallbackAndVerifyCsrf(
            code = "authcode-1",
            state = pkce.state,
            error = null,
            expectedState = pkce.state,
        )
        assertEquals("authcode-1", cb.code)

        var csrfBlocked = false
        try {
            AndroidAuthCoordinator.parseCallbackAndVerifyCsrf("c", "tampered", null, pkce.state)
        } catch (_: SecurityException) {
            csrfBlocked = true
        }
        assertTrue(csrfBlocked)
    }

    @Test
    fun fallbackEngineHonorsFormFactorExclusionsMacrosCursorAndUndo() {
        val bridge = FallbackLocalEngineBridge("android-test-dev")
        bridge.setFormFactor(AndroidFormFactor.GOOGLE_BOOK)
        bridge.upsertSnippet(
            SnippetRecord(
                id = "1",
                trigger = ";gb",
                replacement = "desktop ok $| tail",
                boundary = TriggerBoundaryMode.WORD_BOUNDARY,
                caseMode = CaseTransformMode.PROPAGATE_CASE,
            ),
            100L,
        )
        bridge.upsertSnippet(
            SnippetRecord(
                id = "2",
                trigger = ";skip",
                replacement = "excluded",
                boundary = TriggerBoundaryMode.IMMEDIATE,
                platformExclusions = listOf("GoogleBook"),
            ),
            101L,
        )

        assertNull(bridge.expandByTrigger(";skip"))
        val direct = bridge.expandByTrigger(";gb")
        assertNotNull(direct)
        assertEquals("desktop ok  tail", direct!!.insertText)
        assertEquals(5, direct.cursorBackGraphemes)

        bridge.setSecureField(true)
        assertNull(bridge.processChar(';', 200L))
        bridge.setSecureField(false)

        for (ch in ";Gb") {
            assertNull(bridge.processChar(ch, 210L))
        }
        val expanded = bridge.processChar(' ', 220L)
        assertNotNull(expanded)
        assertEquals("Desktop ok  tail ", expanded!!.insertText)
    }
}
