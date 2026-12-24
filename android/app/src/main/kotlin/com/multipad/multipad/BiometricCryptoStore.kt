package com.multipad.multipad

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Hardware-keystore biometric wrapper for the Vault Master Key.
 *
 * The AES-256-GCM wrapping key is generated inside Android Keystore (StrongBox when
 * available, TEE otherwise) with `setUserAuthenticationRequired(true)` and
 * `setInvalidatedByBiometricEnrollment(true)`, requiring per-use BiometricPrompt
 * CryptoObject authentication before the hardware keystore will encrypt or decrypt.
 */
object BiometricCryptoStore {
    private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    private const val KEY_ALIAS = "multipad_biometric_mk_hw_v1"
    private const val PREFS_NAME = "multipad_biometric_hw_store"
    private const val PREF_CIPHERTEXT = "wrapped_mk_ct_v1"
    private const val PREF_IV = "wrapped_mk_iv_v1"

    private fun isStrongBiometricAvailable(context: Context): Boolean {
        val manager = BiometricManager.from(context)
        return manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
            BiometricManager.BIOMETRIC_SUCCESS
    }

    private fun buildKeyGenSpec(useStrongBox: Boolean): KeyGenParameterSpec {
        val builder = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .setUserAuthenticationRequired(true)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setUserAuthenticationParameters(
                0,
                KeyProperties.AUTH_BIOMETRIC_STRONG,
            )
        } else {
            @Suppress("DEPRECATION")
            builder.setUserAuthenticationValidityDurationSeconds(-1)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            builder.setInvalidatedByBiometricEnrollment(true)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setUnlockedDeviceRequired(true)
            if (useStrongBox) {
                builder.setIsStrongBoxBacked(true)
            }
        }
        return builder.build()
    }

    private fun generateFreshKey(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        if (ks.containsAlias(KEY_ALIAS)) {
            ks.deleteEntry(KEY_ALIAS)
        }
        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            KEYSTORE_PROVIDER,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                keyGenerator.init(buildKeyGenSpec(useStrongBox = true))
                return keyGenerator.generateKey()
            } catch (_: Exception) {
                // StrongBox unavailable; fall back to TEE
            }
        }
        keyGenerator.init(buildKeyGenSpec(useStrongBox = false))
        return keyGenerator.generateKey()
    }

    private fun loadExistingKey(): SecretKey? {
        val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        return ks.getKey(KEY_ALIAS, null) as? SecretKey
    }

    fun clearMasterKey(context: Context) {
        try {
            val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            if (ks.containsAlias(KEY_ALIAS)) {
                ks.deleteEntry(KEY_ALIAS)
            }
        } catch (_: Exception) {
        }
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .remove(PREF_CIPHERTEXT)
            .remove(PREF_IV)
            .apply()
    }

    fun storeMasterKey(
        activity: FragmentActivity,
        masterKeyBase64: String,
        reason: String,
        onComplete: (Boolean) -> Unit,
    ) {
        if (masterKeyBase64.isBlank() || !isStrongBiometricAvailable(activity)) {
            onComplete(false)
            return
        }

        val cipher = try {
            val key = generateFreshKey()
            Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, key)
            }
        } catch (_: Exception) {
            clearMasterKey(activity.applicationContext)
            onComplete(false)
            return
        }

        val completed = AtomicBoolean(false)
        fun finishOnce(success: Boolean) {
            if (completed.compareAndSet(false, true)) {
                onComplete(success)
            }
        }

        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val authedCipher = result.cryptoObject?.cipher
                    if (authedCipher == null) {
                        clearMasterKey(activity.applicationContext)
                        finishOnce(false)
                        return
                    }
                    val plainBytes = masterKeyBase64.toByteArray(StandardCharsets.UTF_8)
                    try {
                        authedCipher.updateAAD(
                            AutofillAadSpec.BIOMETRIC_MK_V1.toByteArray(StandardCharsets.UTF_8),
                        )
                        val encrypted = authedCipher.doFinal(plainBytes)
                        val iv = authedCipher.iv
                        activity.applicationContext
                            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                            .edit()
                            .putString(PREF_CIPHERTEXT, Base64.encodeToString(encrypted, Base64.NO_WRAP))
                            .putString(PREF_IV, Base64.encodeToString(iv, Base64.NO_WRAP))
                            .apply()
                        finishOnce(true)
                    } catch (_: Exception) {
                        clearMasterKey(activity.applicationContext)
                        finishOnce(false)
                    } finally {
                        plainBytes.fill(0)
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    clearMasterKey(activity.applicationContext)
                    finishOnce(false)
                }
            },
        )

        val promptInfo = BiometricPrompt.PromptInfo.Builder()
            .setTitle("MultiPad")
            .setSubtitle(reason.ifBlank { "Biyometrik doğrulama" })
            .setNegativeButtonText("İptal")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .build()

        try {
            prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(cipher))
        } catch (_: Exception) {
            clearMasterKey(activity.applicationContext)
            finishOnce(false)
        }
    }

    fun retrieveMasterKey(
        activity: FragmentActivity,
        reason: String,
        onComplete: (Map<String, Any?>) -> Unit,
    ) {
        val prefs = activity.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val ctB64 = prefs.getString(PREF_CIPHERTEXT, null)
        val ivB64 = prefs.getString(PREF_IV, null)
        if (ctB64.isNullOrBlank() || ivB64.isNullOrBlank()) {
            onComplete(mapOf("status" to "missing"))
            return
        }
        if (!isStrongBiometricAvailable(activity)) {
            onComplete(mapOf("status" to "unsupported"))
            return
        }

        val cipher = try {
            val key = loadExistingKey()
            if (key == null) {
                clearMasterKey(activity.applicationContext)
                onComplete(mapOf("status" to "missing"))
                return
            }
            val iv = Base64.decode(ivB64, Base64.DEFAULT)
            Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            }
        } catch (_: KeyPermanentlyInvalidatedException) {
            clearMasterKey(activity.applicationContext)
            onComplete(mapOf("status" to "missing"))
            return
        } catch (e: Exception) {
            onComplete(mapOf("status" to "error", "error" to (e.localizedMessage ?: e.toString())))
            return
        }

        val completed = AtomicBoolean(false)
        fun finishOnce(payload: Map<String, Any?>) {
            if (completed.compareAndSet(false, true)) {
                onComplete(payload)
            }
        }

        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val authedCipher = result.cryptoObject?.cipher
                    if (authedCipher == null) {
                        finishOnce(mapOf("status" to "error", "error" to "Missing authenticated cipher"))
                        return
                    }
                    var plainBytes: ByteArray? = null
                    try {
                        val ct = Base64.decode(ctB64, Base64.DEFAULT)
                        authedCipher.updateAAD(
                            AutofillAadSpec.BIOMETRIC_MK_V1.toByteArray(StandardCharsets.UTF_8),
                        )
                        plainBytes = authedCipher.doFinal(ct)
                        val masterKeyB64 = String(plainBytes, StandardCharsets.UTF_8)
                        finishOnce(
                            mapOf(
                                "status" to "success",
                                "masterKeyBase64" to masterKeyB64,
                            ),
                        )
                    } catch (e: Exception) {
                        finishOnce(
                            mapOf(
                                "status" to "error",
                                "error" to (e.localizedMessage ?: e.toString()),
                            ),
                        )
                    } finally {
                        plainBytes?.fill(0)
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    val isCancel = errorCode == BiometricPrompt.ERROR_NEGATIVE_BUTTON ||
                        errorCode == BiometricPrompt.ERROR_USER_CANCELED ||
                        errorCode == BiometricPrompt.ERROR_CANCELED
                    finishOnce(
                        mapOf(
                            "status" to if (isCancel) "cancelled" else "error",
                            "error" to errString.toString(),
                        ),
                    )
                }
            },
        )

        val promptInfo = BiometricPrompt.PromptInfo.Builder()
            .setTitle("MultiPad")
            .setSubtitle(reason.ifBlank { "Kasayı açmak için doğrulayın" })
            .setNegativeButtonText("İptal")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .build()

        try {
            prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(cipher))
        } catch (e: Exception) {
            finishOnce(mapOf("status" to "error", "error" to (e.localizedMessage ?: e.toString())))
        }
    }
}
