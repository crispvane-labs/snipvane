package dev.textexpander.android

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import dev.textexpander.android.auth.AndroidAuthCoordinator
import dev.textexpander.android.sync.DriveSyncWorker

/**
 * Receives `dev.textexpander.oauth://callback` redirects for GMS-free Android forks
 * (GrapheneOS, LineageOS, /e/OS) and Fire OS during OAuth 2.0 PKCE authentication.
 */
class OAuthRedirectActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uri = intent?.data
        if (uri != null) {
            runCatching {
                AndroidAuthCoordinator.handleRedirectCallback(this, uri)
                DriveSyncWorker.schedulePeriodicSync(this)
            }
        }
        startActivity(
            Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            },
        )
        finish()
    }
}
