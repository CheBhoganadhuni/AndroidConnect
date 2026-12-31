package com.connect.androidconnect.core

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext

/**
 * This phone's permanent identity: a private key and self-signed certificate made on first run.
 * The Mac remembers the certificate's fingerprint when it pairs, so no other device can pose as
 * this phone later. The key never leaves the app's private storage.
 */
class Identity private constructor(val sslContext: SSLContext, val fingerprint: ByteArray) {

    companion object {
        private val PASS = "android-connect".toCharArray()
        private const val ALIAS = "phone"

        fun loadOrCreate(file: File): Identity {
            val ks = KeyStore.getInstance("PKCS12")
            val loaded = file.isFile && runCatching {
                file.inputStream().use { ks.load(it, PASS) }
                ks.containsAlias(ALIAS)
            }.getOrDefault(false)
            if (!loaded) {
                ks.load(null, PASS)
                val pair = KeyPairGenerator.getInstance("EC")
                    .apply { initialize(ECGenParameterSpec("secp256r1"), SecureRandom()) }
                    .generateKeyPair()
                ks.setKeyEntry(ALIAS, pair.private, PASS, arrayOf(selfSign(pair)))
                file.parentFile?.mkdirs()
                val tmp = File(file.path + ".tmp")
                tmp.outputStream().use { ks.store(it, PASS) }
                if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
            }
            val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
            kmf.init(ks, PASS)
            val ctx = SSLContext.getInstance("TLS")
            ctx.init(kmf.keyManagers, null, SecureRandom())
            return Identity(ctx, sha256(ks.getCertificate(ALIAS).encoded))
        }

        // A minimal X.509 v3 certificate, DER-encoded by hand to avoid a crypto library dependency.
        private fun selfSign(pair: java.security.KeyPair): X509Certificate {
            val algorithm = der(0x30, der(0x06, "2a8648ce3d040302".unhex()))   // ecdsa-with-SHA256
            val name = der(0x30, der(0x31, der(0x30,
                der(0x06, "550403".unhex()) + der(0x0c, "Android Connect".toByteArray()))))
            val validity = der(0x30,
                der(0x17, "200101000000Z".toByteArray()) + der(0x17, "491231235959Z".toByteArray()))
            val serial = BigInteger(63, SecureRandom()).add(BigInteger.ONE)
            val tbs = der(0x30,
                der(0xa0, der(0x02, byteArrayOf(2))) + der(0x02, serial.toByteArray()) +
                    algorithm + name + validity + name + pair.public.encoded)
            val signature = Signature.getInstance("SHA256withECDSA")
                .apply { initSign(pair.private); update(tbs) }.sign()
            val cert = der(0x30, tbs + algorithm + der(0x03, byteArrayOf(0) + signature))
            return CertificateFactory.getInstance("X.509")
                .generateCertificate(ByteArrayInputStream(cert)) as X509Certificate
        }

        private fun der(tag: Int, body: ByteArray): ByteArray {
            val out = ByteArrayOutputStream()
            out.write(tag)
            when {
                body.size < 0x80 -> out.write(body.size)
                body.size < 0x100 -> { out.write(0x81); out.write(body.size) }
                else -> { out.write(0x82); out.write(body.size shr 8); out.write(body.size and 0xff) }
            }
            out.write(body)
            return out.toByteArray()
        }
    }
}
