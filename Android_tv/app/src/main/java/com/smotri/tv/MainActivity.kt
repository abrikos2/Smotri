package com.smotri.tv

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.navigation.AppNavHost
import com.smotri.tv.ui.theme.SmotriTheme

class MainActivity : ComponentActivity() {
    private val request = androidx.compose.runtime.mutableStateOf<android.content.Intent?>(null)

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        request.value = intent
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppDataStore.initDataStore(this@MainActivity)
        if (savedInstanceState == null) request.value = intent
        setContent {
            SmotriTheme {
                AppNavHost(request.value) { request.value = null }
            }
        }
    }
}
