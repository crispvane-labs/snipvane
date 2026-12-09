package com.crispvane.snipvane.sync

import com.crispvane.snipvane.core.FallbackLocalEngineBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import javax.crypto.AEADBadTagException

class DriveSyncRunTest {
    private val engine = FallbackLocalEngineBridge("android-test-dev")
    private val signedIn = mapOf(
        DriveSyncRun.KEY_ACCESS_TOKEN to "token",
        DriveSyncRun.KEY_ACCOUNT_SUB to "sub",
    )

    @Test
    fun theFallbackEngineDoesNotReportASyncItCannotDo() {
        val attempt = runCatching { engine.syncWithGoogleDrive("token", "sub", null) }
        assertTrue("A sync that did not happen was reported: ${attempt.getOrNull()}", attempt.isFailure)
        assertEquals("Sync is not available in this version", attempt.exceptionOrNull()?.message)
    }

    @Test
    fun aRunThatCannotSyncIsNotReportedAsSynced() {
        assertEquals(DriveSyncOutcome.UNAVAILABLE, DriveSyncRun.run(engine) { signedIn[it] })
    }

    @Test
    fun aSignInTheKeystoreCannotDecryptCountsAsSignedOut() {
        val outcome = runCatching {
            DriveSyncRun.run(engine) { throw AEADBadTagException("The Keystore key no longer decrypts the token") }
        }
        assertEquals(DriveSyncOutcome.SIGNED_OUT, outcome.getOrElse { it })
    }

    @Test
    fun noStoredSignInIsSignedOut() {
        assertEquals(DriveSyncOutcome.SIGNED_OUT, DriveSyncRun.run(engine) { null })
    }
}
