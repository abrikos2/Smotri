package com.smotri.tv

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.smotri.tv.db.AppDataStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class KeyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != "com.smotri.tv.SET_YUMMY_KEY") return
        val key = intent.getStringExtra("yummy_key")?.trim() ?: return
        if (key.length !in 1..512 || key.any { it.code !in 33..126 }) return
        AppDataStore.initDataStore(context.applicationContext)
        val result = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                AppDataStore.saveYummyAppKey(key)
                result.resultCode = Activity.RESULT_OK
            } catch (_: Exception) {
                result.resultCode = Activity.RESULT_CANCELED
            } finally {
                result.finish()
            }
        }
    }
}
