package com.offlineshare.app

import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** AES-GCM on the processor's own AES instructions, many times faster than in Dart. */
object Aes {
    fun run(mode: Int, key: ByteArray, nonce: ByteArray, bytes: ByteArray): ByteArray =
        Cipher.getInstance("AES/GCM/NoPadding").run {
            init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            doFinal(bytes)
        }
}
