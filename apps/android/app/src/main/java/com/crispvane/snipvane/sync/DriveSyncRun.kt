package com.crispvane.snipvane.sync

import com.crispvane.snipvane.core.DriveSyncUnavailableException
import com.crispvane.snipvane.core.TextExpanderBridge

/** What one background sync run did. */
internal enum class DriveSyncOutcome { SIGNED_OUT, UNAVAILABLE, SYNCED, RETRY }

/** One background sync run. It is kept apart from [DriveSyncWorker] so that it can be tested on the JVM. */
internal object DriveSyncRun {
    const val KEY_ACCESS_TOKEN = "drive_access_token"
    const val KEY_ACCOUNT_SUB = "drive_account_sub"
    const val KEY_SYNC_PASSPHRASE = "drive_sync_passphrase"

    private class SignIn(val accessToken: String, val accountSub: String, val passphrase: String?)

    /** [readSecret] reads a secret that the Android Keystore protects, as `KeystoreVault.getSecret` does. */
    fun run(bridge: TextExpanderBridge, readSecret: (String) -> String?): DriveSyncOutcome {
        val signIn = readSignIn(readSecret) ?: return DriveSyncOutcome.SIGNED_OUT
        if (!bridge.supportsDriveSync) {
            return DriveSyncOutcome.UNAVAILABLE
        }
        return try {
            bridge.syncWithGoogleDrive(signIn.accessToken, signIn.accountSub, signIn.passphrase)
            DriveSyncOutcome.SYNCED
        } catch (_: DriveSyncUnavailableException) {
            DriveSyncOutcome.UNAVAILABLE
        } catch (_: Exception) {
            DriveSyncOutcome.RETRY
        }
    }

    /**
     * The stored sign-in, or null when there is none. Reading throws when the Keystore key can no longer decrypt the
     * secrets (for example after the key was invalidated); that sign-in cannot be used, so it counts as none.
     */
    private fun readSignIn(readSecret: (String) -> String?): SignIn? =
        try {
            val accessToken = readSecret(KEY_ACCESS_TOKEN)
            val accountSub = readSecret(KEY_ACCOUNT_SUB)
            if (accessToken.isNullOrBlank() || accountSub.isNullOrBlank()) {
                null
            } else {
                SignIn(accessToken, accountSub, readSecret(KEY_SYNC_PASSPHRASE))
            }
        } catch (_: Exception) {
            null
        }
}
