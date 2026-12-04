package dev.textexpander.android.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val StandardLightColors = lightColorScheme(
    primary = Color(0xFF1D4ED8),
    onPrimary = Color.White,
    surface = Color(0xFFFFFFFF),
    background = Color(0xFFF8FAFC),
    onBackground = Color(0xFF0F172A),
    error = Color(0xFFB91C1C),
)

private val StandardDarkColors = darkColorScheme(
    primary = Color(0xFF38BDF8),
    onPrimary = Color(0xFF0F172A),
    surface = Color(0xFF1E293B),
    background = Color(0xFF0F172A),
    onBackground = Color(0xFFF8FAFC),
    error = Color(0xFFF87171),
)

/** High-contrast monochrome palette optimized for Android E-Ink tablets (Boox, Bigme). */
private val EInkHighContrastColors = lightColorScheme(
    primary = Color.Black,
    onPrimary = Color.White,
    secondary = Color.Black,
    onSecondary = Color.White,
    surface = Color.White,
    onSurface = Color.Black,
    background = Color.White,
    onBackground = Color.Black,
    surfaceVariant = Color(0xFFE5E5E5),
    onSurfaceVariant = Color.Black,
    outline = Color.Black,
    error = Color.Black,
)

@Composable
fun TextExpanderTheme(
    eInkMode: Boolean = false,
    darkTheme: Boolean = false,
    content: @Composable () -> Unit,
) {
    val scheme = when {
        eInkMode -> EInkHighContrastColors
        darkTheme -> StandardDarkColors
        else -> StandardLightColors
    }
    MaterialTheme(colorScheme = scheme, content = content)
}
