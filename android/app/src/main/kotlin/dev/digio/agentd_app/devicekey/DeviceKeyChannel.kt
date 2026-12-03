package dev.digio.agentd_app.devicekey

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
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
 * Channel `agentd/devicekey`: the team device key (ES256, P-256) in the
 * AndroidKeyStore, one per app install. StrongBox when the device has it,
 * else the TEE. Never exported, no user-authentication binding. Kotlin only
 * does key operations; the kid and every decision live in Dart
 * (lib/src/team/device_key_channel.dart).
 *
 * Dart -> Android:
 *  - current -> null | {spki: bytes, hw: bool, level: strongbox|tee|software}
 *  - ensure  -> {spki, hw, level} (creates the key if missing)
 *  - sign {message: bytes} -> DER ECDSA signature over SHA-256(message)
 *  - delete  -> null
 * Errors: no_key (sign without a key), keystore, bad_args.
 * Keystore work runs on a single background thread; replies on the main thread.
 */
class DeviceKeyChannel(private val ctx: Context, messenger: BinaryMessenger) {
    companion object {
        const val NAME = "agentd/devicekey"
        private const val ALIAS = "agentd_team_device_key_v1"
        private const val STORE = "AndroidKeyStore"
    }

    private val channel = MethodChannel(messenger, NAME)
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "current", "ensure", "sign", "delete" -> {}
            else -> return result.notImplemented()
        }
        val message = if (call.method == "sign") {
            call.argument<ByteArray>("message") ?: return result.error("bad_args", "message is missing", null)
        } else null
        worker.execute {
            try {
                val value: Any? = when (call.method) {
                    "current" -> current()
                    "ensure" -> current() ?: create()
                    "sign" -> sign(message!!)
                    else -> {
                        keyStore().deleteEntry(ALIAS)
                        null
                    }
                }
                main.post { result.success(value) }
            } catch (e: NoKeyException) {
                main.post { result.error("no_key", "no device key", null) }
            } catch (e: Exception) {
                // The class name only: keystore messages may carry key material ids.
                main.post { result.error("keystore", e.javaClass.simpleName, null) }
            }
        }
    }

    private class NoKeyException : Exception()

    private fun keyStore(): KeyStore = KeyStore.getInstance(STORE).apply { load(null) }

    private fun current(): Map<String, Any>? {
        val ks = keyStore()
        val cert = ks.getCertificate(ALIAS) ?: return null
        val priv = ks.getKey(ALIAS, null) as? PrivateKey ?: return null
        val level = level(priv)
        return mapOf("spki" to cert.publicKey.encoded, "hw" to (level != "software"), "level" to level)
    }

    private fun create(): Map<String, Any> {
        val strongBox = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            ctx.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)
        if (strongBox) {
            try {
                generate(true)
                return current() ?: throw IllegalStateException("key not stored")
            } catch (e: Exception) {
                // StrongBoxUnavailableException (or a StrongBox that refuses
                // P-256): drop any half-made entry and fall back to the TEE.
                keyStore().deleteEntry(ALIAS)
            }
        }
        generate(false)
        return current() ?: throw IllegalStateException("key not stored")
    }

    private fun generate(strongBox: Boolean) {
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setUserAuthenticationRequired(false)
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) spec.setIsStrongBoxBacked(true)
        val gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE)
        gen.initialize(spec.build())
        gen.generateKeyPair()
    }

    private fun sign(message: ByteArray): ByteArray {
        val priv = keyStore().getKey(ALIAS, null) as? PrivateKey ?: throw NoKeyException()
        return Signature.getInstance("SHA256withECDSA").run {
            initSign(priv)
            update(message)
            sign()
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
