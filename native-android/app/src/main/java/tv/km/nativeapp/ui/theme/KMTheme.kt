package tv.km.nativeapp.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val KMColors = darkColorScheme(
    primary = Color(0xFFE50914),
    onPrimary = Color.White,
    secondary = Color(0xFFB91C1C),
    background = Color(0xFF080808),
    surface = Color(0xFF151515),
    onBackground = Color(0xFFF5F5F5),
    onSurface = Color(0xFFF5F5F5)
)

@Composable
fun KMTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = KMColors,
        content = content
    )
}
