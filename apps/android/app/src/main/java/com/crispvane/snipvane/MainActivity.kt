package com.crispvane.snipvane

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.windowsizeclass.ExperimentalMaterial3WindowSizeClassApi
import androidx.compose.material3.windowsizeclass.calculateWindowSizeClass
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.crispvane.snipvane.core.FallbackLocalEngineBridge
import com.crispvane.snipvane.core.SnippetRecord
import com.crispvane.snipvane.platform.FormFactorDetector
import com.crispvane.snipvane.ui.TextExpanderTheme
import com.crispvane.snipvane.ui.VaultScreen

class MainActivity : ComponentActivity() {
    @OptIn(ExperimentalMaterial3WindowSizeClassApi::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val profile = FormFactorDetector.detect(this)
        val bridge = FallbackLocalEngineBridge().apply {
            setFormFactor(profile.formFactor)
            upsertSnippet(SnippetRecord(trigger = ";date", replacement = "Today is {{date}}"), 1L)
            upsertSnippet(SnippetRecord(trigger = ";meet", replacement = "Notes {{date}}:\n- $|"), 2L)
        }

        setContent {
            val windowSizeClass = calculateWindowSizeClass(this)
            var eInkMode by remember { mutableStateOf(profile.isEInkDevice) }

            TextExpanderTheme(eInkMode = eInkMode) {
                VaultScreen(
                    bridge = bridge,
                    hostProfile = profile,
                    widthSizeClass = windowSizeClass.widthSizeClass,
                    eInkMode = eInkMode,
                    onToggleEInk = { eInkMode = it },
                )
            }
        }
    }
}
