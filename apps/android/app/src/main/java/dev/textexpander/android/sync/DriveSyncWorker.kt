package dev.textexpander.android.sync

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import dev.textexpander.android.auth.KeystoreVault
import dev.textexpander.android.core.FallbackLocalEngineBridge
import java.util.concurrent.TimeUnit

/**
 * Background WorkManager worker synchronizing encrypted deltas with Google Drive `appDataFolder`
 * only when device network connectivity is available.
 */
class DriveSyncWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        val accessToken = KeystoreVault.getSecret(applicationContext, KEY_ACCESS_TOKEN)
        val accountSub = KeystoreVault.getSecret(applicationContext, KEY_ACCOUNT_SUB)
        if (accessToken.isNullOrBlank() || accountSub.isNullOrBlank()) {
            return Result.success()
        }

        val passphrase = KeystoreVault.getSecret(applicationContext, KEY_SYNC_PASSPHRASE)
        val bridge = FallbackLocalEngineBridge()
        return try {
            bridge.syncWithGoogleDrive(accessToken, accountSub, passphrase)
            Result.success()
        } catch (_: Exception) {
            Result.retry()
        }
    }

    companion object {
        private const val WORK_NAME = "text_expander_drive_sync"
        private const val KEY_ACCESS_TOKEN = "drive_access_token"
        private const val KEY_ACCOUNT_SUB = "drive_account_sub"
        private const val KEY_SYNC_PASSPHRASE = "drive_sync_passphrase"

        fun schedulePeriodicSync(context: Context, intervalMinutes: Long = 15L) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val safeMinutes = intervalMinutes.coerceAtLeast(15L)
            val req = PeriodicWorkRequestBuilder<DriveSyncWorker>(safeMinutes, TimeUnit.MINUTES)
                .setConstraints(constraints)
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                WORK_NAME,
                ExistingPeriodicWorkPolicy.UPDATE,
                req,
            )
        }

        fun cancelAllSync(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(WORK_NAME)
        }
    }
}
