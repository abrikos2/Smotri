package com.smotri.tv

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.navigation.AppNavHost
import com.smotri.tv.ui.theme.SmotriTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppDataStore.initDataStore(this@MainActivity)
        setContent {
            SmotriTheme {
                AppNavHost()
            }
        }
    }
}
