package dev.digio.agentd_app.devicekey

import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.concurrent.Executors

/**
 * Channel `agentd/approvalkey`: the step-up approval key (alchemai-sentinel
 * ADR-010). A P-256 signing key in the AndroidKeyStore, separate from the team
 * device key, StrongBox when the device has it, else the TEE; a software key is
 * refused. Every signature needs a strong biometric (per-use authentication,
 * timeout 0) through BiometricPrompt with a CryptoObject, and the key is
 * invalidated when biometrics are enrolled again. Kotlin only does key
 * operations; the kid, request checks and every decision live in Dart
 * (lib/src/stepup/).
 *
 * Dart -> Android:
 *  - current -> null | {spki: bytes, level: strongbox|tee}
 *  - ensure  -> {spki, level} (creates the key if missing)
 *  - sign {message: bytes, title: String, subtitle: String} -> DER ECDSA over SHA-256(message)
 *  - delete  -> null
 * Errors: no_key, no_biometrics, no_biometric_hardware, locked_out, cancelled,
 * invalidated, software_key, busy, biometric, keystore, bad_args.
 */
class ApprovalKeyChannel(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    companion object {
        const val NAME = "agentd/approvalkey"
        private const val ALIAS = "agentd_stepup_approval_key_v1"
        private const val STORE = "AndroidKeyStore"
    }

    private class Failure(val code: String, message: String = "") : Exception(message)

    private val channel = MethodChannel(messenger, NAME)
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var prompting = false

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "current", "ensure", "delete" -> background(result) {
                when (call.method) {
                    "current" -> current()
                    "ensure" -> current() ?: create()
                    else -> {
                        keyStore().deleteEntry(ALIAS)
                        null
                    }
                }
            }
            "sign" -> {
                val message = call.argument<ByteArray>("message")
                    ?: return result.error("bad_args", "message is missing", null)
                val title = call.argument<String>("title") ?: "Aprobar"
                val subtitle = call.argument<String>("subtitle") ?: ""
                sign(message, title, subtitle, result)
            }
            else -> result.notImplemented()
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            try {
                val v = work()
                main.post { result.success(v) }
            } catch (e: Failure) {
                main.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                // The class name only: keystore messages may carry key ids.
                main.post { result.error("keystore", e.javaClass.simpleName, null) }
            }
        }
    }

    private fun keyStore(): KeyStore = KeyStore.getInstance(STORE).apply { load(null) }

    private fun current(): Map<String, Any>? {
        val ks = keyStore()
        val cert = ks.getCertificate(ALIAS) ?: return null
        val priv = ks.getKey(ALIAS, null) as? PrivateKey ?: return null
        return mapOf("spki" to cert.publicKey.encoded, "level" to level(priv))
    }

    /** Throws Failure unless a strong biometric can be used now. */
    private fun requireBiometrics() {
        when (BiometricManager.from(activity).canAuthenticate(BIOMETRIC_STRONG)) {
            BiometricManager.BIOMETRIC_SUCCESS -> {}
            BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> throw Failure("no_biometrics")
            else -> throw Failure("no_biometric_hardware")
        }
    }

    private fun create(): Map<String, Any> {
        requireBiometrics()
        val strongBox = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            activity.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)
        if (strongBox) {
            try {
                generate(true)
                return checked()
            } catch (e: Failure) {
                throw e
            } catch (e: Exception) {
                // StrongBox refused (P-256 or per-use auth): fall back to the TEE.
                keyStore().deleteEntry(ALIAS)
            }
        }
        generate(false)
        return checked()
    }

    /** The new key, refused (and deleted) unless it is hardware-backed and per-use. */
    private fun checked(): Map<String, Any> {
        val ks = keyStore()
        val priv = ks.getKey(ALIAS, null) as? PrivateKey ?: throw IllegalStateException("key not stored")
        val info = KeyFactory.getInstance(priv.algorithm, STORE).getKeySpec(priv, KeyInfo::class.java)
        val level = level(priv)
        @Suppress("DEPRECATION")
        val perUse = info.isUserAuthenticationRequired && info.userAuthenticationValidityDurationSeconds <= 0
        if (level == "software" || !perUse) {
            ks.deleteEntry(ALIAS)
            throw Failure(if (level == "software") "software_key" else "keystore", "key is not hardware-backed per-use")
        }
        return current() ?: throw IllegalStateException("key not stored")
    }

    private fun generate(strongBox: Boolean) {
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            spec.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        } else {
            @Suppress("DEPRECATION")
            spec.setUserAuthenticationValidityDurationSeconds(-1)
        }
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) spec.setIsStrongBoxBacked(true)
        val gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE)
        gen.initialize(spec.build())
        gen.generateKeyPair()
    }

    private fun sign(message: ByteArray, title: String, subtitle: String, result: MethodChannel.Result) {
        if (prompting) return result.error("busy", "a biometric prompt is already open", null)
        val signature: Signature
        try {
            val priv = keyStore().getKey(ALIAS, null) as? PrivateKey
                ?: return result.error("no_key", "no approval key", null)
            requireBiometrics()
            signature = Signature.getInstance("SHA256withECDSA")
            signature.initSign(priv)
        } catch (e: KeyPermanentlyInvalidatedException) {
            return result.error("invalidated", "biometrics changed since the key was made", null)
        } catch (e: Failure) {
            return result.error(e.code, e.message, null)
        } catch (e: Exception) {
            return result.error("keystore", e.javaClass.simpleName, null)
        }
        prompting = true
        var done = false
        fun finish(block: () -> Unit) {
            if (done) return
            done = true
            prompting = false
            block()
        }
        val prompt = BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(res: BiometricPrompt.AuthenticationResult) {
                finish {
                    try {
                        val s = res.cryptoObject?.signature ?: throw IllegalStateException("no crypto object")
                        s.update(message)
                        result.success(s.sign())
                    } catch (e: Exception) {
                        result.error("keystore", e.javaClass.simpleName, null)
                    }
                }
            }

            override fun onAuthenticationError(code: Int, msg: CharSequence) {
                val mapped = when (code) {
                    BiometricPrompt.ERROR_USER_CANCELED, BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                    BiometricPrompt.ERROR_CANCELED -> "cancelled"
                    BiometricPrompt.ERROR_LOCKOUT, BiometricPrompt.ERROR_LOCKOUT_PERMANENT -> "locked_out"
                    BiometricPrompt.ERROR_NO_BIOMETRICS -> "no_biometrics"
                    BiometricPrompt.ERROR_HW_NOT_PRESENT, BiometricPrompt.ERROR_HW_UNAVAILABLE -> "no_biometric_hardware"
                    else -> "biometric"
                }
                finish { result.error(mapped, "biometric prompt error $code", null) }
            }
        })
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(title)
            .setSubtitle(subtitle.ifEmpty { null })
            .setNegativeButtonText("Cancelar")
            .setAllowedAuthenticators(BIOMETRIC_STRONG)
            .setConfirmationRequired(true)
            .build()
        try {
            prompt.authenticate(info, BiometricPrompt.CryptoObject(signature))
        } catch (e: Exception) {
            finish { result.error("biometric", e.javaClass.simpleName, null) }
        }
    }

    /** strongbox | tee | software, from KeyInfo. */
    private fun level(priv: PrivateKey): String {
        val info = KeyFactory.getInstance(priv.algorithm, STORE).getKeySpec(priv, KeyInfo::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return when (info.securityLevel) {
                KeyProperties.SECURITY_LEVEL_STRONGBOX -> "strongbox"
                KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> "tee"
                else -> "software"
            }
        }
        @Suppress("DEPRECATION")
        return if (info.isInsideSecureHardware) "tee" else "software"
    }
}
