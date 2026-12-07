package com.crispvane.snipvane

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import com.crispvane.snipvane.auth.AndroidAuthCoordinator
import com.crispvane.snipvane.sync.DriveSyncWorker

/**
 * Receives `com.crispvane.snipvane.oauth://callback` redirects for GMS-free Android forks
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
