package com.smotri.tv.db

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object AccountSecrets {
    private const val alias = "smotri.accounts"
    private const val transformation = "AES/GCM/NoPadding"

    private val key: SecretKey by lazy {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        store.getKey(alias, null) as? SecretKey ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build())
            generateKey()
        }
    }

    fun seal(value: String, name: String): String = Cipher.getInstance(transformation).run {
        init(Cipher.ENCRYPT_MODE, key)
        updateAAD(name.toByteArray())
        Base64.encodeToString(iv + doFinal(value.toByteArray()), Base64.NO_WRAP)
    }

    fun open(value: String, name: String): String? = try {
        val bytes = Base64.decode(value, Base64.NO_WRAP)
        require(bytes.size >= 28)
        Cipher.getInstance(transformation).run {
            init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, 12))
            updateAAD(name.toByteArray())
            doFinal(bytes, 12, bytes.size - 12).decodeToString()
        }
    } catch (_: GeneralSecurityException) {
        null // The key may no longer exist after restoring a device backup.
    } catch (_: IllegalArgumentException) {
        null
    }
}
