package app.helmetalk.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color

/** Colours from the app logo: black, white/lavender and a violet gradient (same as the iPhone app). */
object Theme {
    val background = Color.Black
    val card = Color(0xFF14121A)
    val text = Color(0xFFF2EEFB)
    val secondary = Color(0xFFB3A6CC)
    val violet = Color(0xFF8E63F2)
    val violetDeep = Color(0xFF5D3ECD)
    val violetLight = Color(0xFFC77DFA)
    val muted = Color(0xFFDB4261)
    val gradient = Brush.horizontalGradient(listOf(violetDeep, violet, violetLight))
}

@Composable
fun HelmetalkTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = darkColorScheme(
            primary = Theme.violet, onPrimary = Color.White, secondary = Theme.violetLight,
            background = Theme.background, surface = Theme.card, onSurface = Theme.text, onBackground = Theme.text,
            surfaceVariant = Theme.card, onSurfaceVariant = Theme.secondary,
        ),
        content = content,
    )
}
