package tv.km.nativeapp

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import tv.km.nativeapp.ui.KMNativeApp
import tv.km.nativeapp.ui.theme.KMTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            KMTheme {
                KMNativeApp()
            }
        }
    }
}
