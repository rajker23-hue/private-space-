package com.privatespace.vault

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.io.File
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class BadPinException(val attemptsLeft: Int) : Exception("bad pin")
class LockedOutException(val untilMs: Long) : Exception("locked out")

/**
 * Key hierarchy:
 *   masterKey (random 256-bit, never stored in clear)
 *     ├─ wrapped by PIN-derived key (PBKDF2, 210k iters)      -> PIN unlock
 *     └─ wrapped by Android Keystore key that needs biometric -> fingerprint unlock
 *   every vault file is sealed with masterKey (AES-GCM, filename bound as AAD)
 */
class VaultManager(ctx: Context) {
    private val prefs = ctx.applicationContext.getSharedPreferences("vault_meta", Context.MODE_PRIVATE)
    private val dir = File(ctx.applicationContext.filesDir, "vault").apply { mkdirs() }

    @Volatile private var master: ByteArray? = null
    private var backgroundedAt = 0L

    val isSetup get() = prefs.contains("pin_wrapped")
    val isUnlocked get() = master != null
    val biometricEnabled get() = prefs.contains("bio_wrapped")
    var autoLockMs: Long
        get() = prefs.getLong("auto_lock_ms", 30_000L)
        set(v) { prefs.edit().putLong("auto_lock_ms", v).apply() }
    val lockedUntilMs get() = prefs.getLong("lock_until", 0L)

    private fun b64(b: ByteArray) = Base64.encodeToString(b, Base64.NO_WRAP)
    private fun unb64(s: String) = Base64.decode(s, Base64.NO_WRAP)
    private fun requireMaster() = master ?: throw IllegalStateException("vault locked")

    // ---------- PIN ----------
    fun setup(pin: CharArray) {
        check(!isSetup) { "already set up" }
        require(pin.size >= 6) { "PIN must be at least 6 characters" }
        val m = VaultCrypto.randomBytes(32)
        storePinWrap(m, pin)
        master = m
    }

    private fun storePinWrap(m: ByteArray, pin: CharArray) {
        val salt = VaultCrypto.randomBytes(16)
        val iters = 210_000
        val k = VaultCrypto.deriveKey(pin, salt, iters)
        val wrapped = VaultCrypto.seal(k, m, "pin-wrap-v1".toByteArray())
        k.fill(0)
        prefs.edit()
            .putString("pin_salt", b64(salt)).putInt("pin_iters", iters)
            .putString("pin_wrapped", b64(wrapped)).apply()
    }

    fun unlockWithPin(pin: CharArray) {
        val now = System.currentTimeMillis()
        if (lockedUntilMs > now) throw LockedOutException(lockedUntilMs)
        val k = VaultCrypto.deriveKey(pin, unb64(prefs.getString("pin_salt", "")!!), prefs.getInt("pin_iters", 210_000))
        try {
            master = VaultCrypto.open(k, unb64(prefs.getString("pin_wrapped", "")!!), "pin-wrap-v1".toByteArray())
            prefs.edit().putInt("fails", 0).putLong("lock_until", 0).apply()
        } catch (e: AEADBadTagException) {
            val fails = prefs.getInt("fails", 0) + 1
            val ed = prefs.edit().putInt("fails", fails)
            if (fails >= 5) {
                val delay = minOf(30_000L shl minOf(fails - 5, 7), 3_600_000L)
                ed.putLong("lock_until", now + delay)
            }
            ed.apply()
            throw BadPinException(maxOf(0, 5 - fails))
        } finally {
            k.fill(0)
        }
    }

    fun changePin(oldPin: CharArray, newPin: CharArray) {
        require(newPin.size >= 6) { "PIN must be at least 6 characters" }
        lock()
        unlockWithPin(oldPin)
        storePinWrap(requireMaster(), newPin)
    }

    // ---------- Biometric ----------
    private val ksAlias = "private_space_bio_key"

    private fun bioKey(create: Boolean): SecretKey? {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (create) {
            ks.deleteEntry(ksAlias)
            val b = KeyGenParameterSpec.Builder(ksAlias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setUserAuthenticationRequired(true)
                .setInvalidatedByBiometricEnrollment(true)
            if (Build.VERSION.SDK_INT >= 30) {
                b.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
            }
            else {
                @Suppress("DEPRECATION")
                b.setUserAuthenticationValidityDurationSeconds(-1)
            }
            KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
                .apply { init(b.build()) }.generateKey()
        }
        return ks.getKey(ksAlias, null) as? SecretKey
    }

    /** Step 1 of enabling: cipher to hand to BiometricPrompt. Vault must be unlocked. */
    fun bioEnableCipher(): Cipher {
        requireMaster()
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, bioKey(create = true))
        return c
    }

    /** Step 2: called with the cipher returned by the authenticated prompt. */
    fun finishBioEnable(c: Cipher) {
        val wrapped = c.doFinal(requireMaster())
        prefs.edit().putString("bio_iv", b64(c.iv)).putString("bio_wrapped", b64(wrapped)).apply()
    }

    /** Throws KeyPermanentlyInvalidatedException if fingerprints changed (caller disables bio). */
    fun bioUnlockCipher(): Cipher {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, bioKey(false) ?: throw IllegalStateException("no key"),
            GCMParameterSpec(128, unb64(prefs.getString("bio_iv", "")!!)))
        return c
    }

    fun finishBioUnlock(c: Cipher) {
        master = c.doFinal(unb64(prefs.getString("bio_wrapped", "")!!))
    }

    fun disableBiometric() {
        prefs.edit().remove("bio_iv").remove("bio_wrapped").apply()
        runCatching { KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(ksAlias) }
    }

    // ---------- Locking ----------
    fun lock() { master?.fill(0); master = null }
    fun onBackground() { backgroundedAt = System.currentTimeMillis() }
    fun onForeground() {
        if (isUnlocked && System.currentTimeMillis() - backgroundedAt >= autoLockMs) lock()
    }

    // ---------- Encrypted storage ----------
    private fun fileFor(name: String) = File(dir, VaultCrypto.sha256Hex(name) + ".bin")

    fun put(name: String, data: ByteArray) {
        val blob = VaultCrypto.seal(requireMaster(), data, name.toByteArray())
        val f = fileFor(name); val tmp = File(dir, f.name + ".tmp")
        tmp.writeBytes(blob)
        check(tmp.renameTo(f)) { "write failed" }
    }

    fun get(name: String): ByteArray? {
        val f = fileFor(name)
        if (!f.exists()) return null
        return VaultCrypto.open(requireMaster(), f.readBytes(), name.toByteArray())
    }

    fun delete(name: String) { fileFor(name).delete() }
}
