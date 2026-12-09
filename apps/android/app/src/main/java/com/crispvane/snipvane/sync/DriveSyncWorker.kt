package com.crispvane.snipvane.sync

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.crispvane.snipvane.auth.KeystoreVault
import com.crispvane.snipvane.core.FallbackLocalEngineBridge
import java.util.concurrent.TimeUnit

/**
 * Background WorkManager worker synchronizing encrypted deltas with Google Drive `appDataFolder`
 * only when device network connectivity is available.
 */
class DriveSyncWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result =
        when (DriveSyncRun.run(FallbackLocalEngineBridge()) { KeystoreVault.getSecret(applicationContext, it) }) {
            DriveSyncOutcome.SIGNED_OUT, DriveSyncOutcome.SYNCED -> Result.success()
            // This build cannot sync, so the run fails rather than reporting a sync that did not happen.
            DriveSyncOutcome.UNAVAILABLE -> Result.failure()
            DriveSyncOutcome.RETRY -> Result.retry()
        }

    companion object {
        private const val WORK_NAME = "text_expander_drive_sync"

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
