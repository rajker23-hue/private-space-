package com.privatespace

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.view.WindowManager
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import com.privatespace.vault.*
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import android.os.Handler
import android.os.Looper
import javax.crypto.Cipher

class MainActivity : FlutterFragmentActivity() {
    private lateinit var vault: VaultManager
    private val io = Executors.newSingleThreadExecutor()
    private val ui = Handler(Looper.getMainLooper())

    /** Runs slow work (PBKDF2, file crypto) off the UI thread so the app never freezes. */
    private fun async(res: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            try {
                val r = work()
                ui.post { res.success(r) }
            } catch (e: BadPinException) {
                ui.post { res.error("BAD_PIN", "Wrong PIN", e.attemptsLeft) }
            } catch (e: LockedOutException) {
                ui.post { res.error("LOCKED_OUT", "Too many attempts", e.untilMs) }
            } catch (e: Exception) {
                ui.post { res.error("ERROR", e.message, null) }
            }
        }
    }

    private val screenOff = object : BroadcastReceiver() {
        override fun onReceive(c: Context?, i: Intent?) { vault.lock() }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Blocks screenshots and hides content in the recents screen.
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        vault = VaultManager(this)
        super.onCreate(savedInstanceState)
        registerReceiver(screenOff, IntentFilter(Intent.ACTION_SCREEN_OFF))
    }

    override fun onStop() { super.onStop(); vault.onBackground() }
    override fun onStart() { super.onStart(); vault.onForeground() }
    override fun onDestroy() { unregisterReceiver(screenOff); vault.lock(); super.onDestroy() }

    private fun bioAvailable() = BiometricManager.from(this)
        .canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS

    private fun prompt(cipher: Cipher, title: String, onOk: (Cipher) -> Unit, onErr: (String) -> Unit) {
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(title).setNegativeButtonText("Use PIN")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG).build()
        val p = BiometricPrompt(this, ContextCompat.getMainExecutor(this),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                    val c = r.cryptoObject?.cipher
                    if (c == null) onErr("NO_CIPHER") else onOk(c)
                }
                override fun onAuthenticationError(code: Int, msg: CharSequence) { onErr(msg.toString()) }
            })
        p.authenticate(info, BiometricPrompt.CryptoObject(cipher))
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "com.privatespace/vault")
            .setMethodCallHandler { call, res ->
                try {
                    when (call.method) {
                        "status" -> res.success(mapOf(
                            "isSetup" to vault.isSetup, "unlocked" to vault.isUnlocked,
                            "biometricEnabled" to vault.biometricEnabled,
                            "biometricAvailable" to bioAvailable(),
                            "lockedUntilMs" to vault.lockedUntilMs,
                            "autoLockMs" to vault.autoLockMs))
                        "setup" -> { val pin = call.argument<String>("pin")!!.toCharArray(); async(res) { vault.setup(pin); true } }
                        "unlockPin" -> { val pin = call.argument<String>("pin")!!.toCharArray(); async(res) { vault.unlockWithPin(pin); true } }
                        "changePin" -> {
                            val o = call.argument<String>("old")!!.toCharArray()
                            val n = call.argument<String>("new")!!.toCharArray()
                            async(res) { vault.changePin(o, n); true }
                        }
                        "lock" -> { vault.lock(); res.success(true) }
                        "setAutoLockMs" -> { vault.autoLockMs = call.argument<Number>("ms")!!.toLong(); res.success(true) }
                        "enableBiometric" -> prompt(vault.bioEnableCipher(), "Enable fingerprint unlock",
                            { c -> try { vault.finishBioEnable(c); res.success(true) } catch (e: Exception) { res.error("BIO_FAIL", e.message, null) } },
                            { m -> res.error("BIO_CANCELLED", m, null) })
                        "unlockBiometric" -> {
                            val c = try { vault.bioUnlockCipher() } catch (e: KeyPermanentlyInvalidatedException) {
                                vault.disableBiometric(); res.error("BIO_INVALIDATED", "Fingerprints changed; use PIN", null); return@setMethodCallHandler
                            }
                            prompt(c, "Unlock Private Space",
                                { cc -> try { vault.finishBioUnlock(cc); res.success(true) } catch (e: Exception) { res.error("BIO_FAIL", e.message, null) } },
                                { m -> res.error("BIO_CANCELLED", m, null) })
                        }
                        "disableBiometric" -> { vault.disableBiometric(); res.success(true) }
                        "put" -> { val nm = call.argument<String>("name")!!; val d = call.argument<ByteArray>("data")!!; async(res) { vault.put(nm, d); true } }
                        "get" -> { val nm = call.argument<String>("name")!!; async(res) { vault.get(nm) } }
                        "delete" -> { vault.delete(call.argument<String>("name")!!); res.success(true) }
                        else -> res.notImplemented()
                    }
                } catch (e: BadPinException) {
                    res.error("BAD_PIN", "Wrong PIN", e.attemptsLeft)
                } catch (e: LockedOutException) {
                    res.error("LOCKED_OUT", "Too many attempts", e.untilMs)
                } catch (e: IllegalStateException) {
                    res.error("STATE", e.message, null)
                } catch (e: Exception) {
                    res.error("ERROR", e.message, null)
                }
            }
    }
}
