package com.pulsebt.android

import android.util.Base64
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** A video, circle or file kept on the server in encrypted pieces. The key travels only inside the encrypted message. */
data class MediaInfo(val id: String, val key: String, val size: Long, val name: String, val w: Int = 0, val h: Int = 0) {
    /** The other side fills this in, so nothing in it is trusted */
    val isValid: Boolean
        get() = idRule.matches(id) && size in 1..FileBox.LIMIT &&
            try { Base64.decode(key, Base64.DEFAULT).size == 32 } catch (_: IllegalArgumentException) { false }

    val safeName: String
        get() = name.map { if (it in "/\\:" || it.isISOControl()) '_' else it }.joinToString("").trimStart('.', ' ').takeLast(100).ifEmpty { "Файл" }

    val sizeText: String
        get() = when {
            size >= 1_000_000 -> "%.1f МБ".format(size / 1_000_000.0)
            size >= 1_000 -> "${size / 1_000} КБ"
            else -> "$size Б"
        }

    fun json(): JSONObject = JSONObject().put("id", id).put("key", key).put("size", size).put("name", name).apply {
        if (w > 0 && h > 0) put("w", w).put("h", h)
    }

    /** The same file for another upload */
    fun renewed() = create(size, name, w, h)

    companion object {
        private val idRule = Regex("[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")

        fun create(size: Long, name: String, w: Int = 0, h: Int = 0): MediaInfo {
            val key = ByteArray(32).also { SecureRandom().nextBytes(it) }
            return MediaInfo(UUID.randomUUID().toString(), Base64.encodeToString(key, Base64.NO_WRAP), size, name, w, h)
        }

        fun from(o: JSONObject) = MediaInfo(o.optString("id"), o.optString("key"), o.optLong("size"), o.optString("name"), o.optInt("w"), o.optInt("h"))
    }
}

class FileGone : Exception()
class FileRefused(message: String) : Exception(message)

/**
 * Pieces of 1 MB, each sealed with AES-GCM. The piece number is part of the seal, so pieces cannot be swapped or cut off.
 * Shared with iOS (Media.swift) and the server (/api/files). Calls block, so never use them on the main thread.
 */
object FileBox {
    const val PIECE = 1 shl 20
    const val LIMIT = 100L shl 20
    const val AUTO_LIMIT = 20L shl 20 // bigger files wait for a tap

    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS).writeTimeout(90, TimeUnit.SECONDS).readTimeout(90, TimeUnit.SECONDS).build()

    private fun count(size: Long) = maxOf(1, ((size + PIECE - 1) / PIECE).toInt())

    private fun cipher(mode: Int, info: MediaInfo, nonce: ByteArray, index: Int, total: Int): Cipher =
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(mode, SecretKeySpec(Base64.decode(info.key, Base64.DEFAULT), "AES"), GCMParameterSpec(128, nonce))
            updateAAD("$index/$total".toByteArray())
        }

    private fun call(method: String, path: String, token: String, body: RequestBody? = null): ByteArray {
        val req = Request.Builder().url("${OnlineRelayManager.HTTP}/api/files/$path").header("Authorization", "Bearer $token").method(method, body).build()
        client.newCall(req).execute().use { answer ->
            val data = answer.body?.bytes() ?: ByteArray(0)
            when (answer.code) {
                200 -> return data
                404 -> if (method == "GET") throw FileGone()
                400, 401, 403, 413, 507 -> Unit
                else -> throw IOException("HTTP ${answer.code}")
            }
            val text = try { JSONObject(String(data)).str("error") } catch (_: Exception) { null }
            throw FileRefused(text?.takeIf { answer.code == 413 || answer.code == 507 } ?: "Не удалось отправить файл")
        }
    }

    fun upload(source: File, info: MediaInfo, token: String, alive: () -> Boolean, progress: (Float) -> Unit) {
        val total = count(info.size)
        source.inputStream().use { input ->
            val piece = ByteArray(PIECE)
            for (index in 0 until total) {
                if (!alive()) return
                var length = 0
                while (length < PIECE) {
                    val got = input.read(piece, length, PIECE - length)
                    if (got < 0) break
                    length += got
                }
                val nonce = ByteArray(12).also { SecureRandom().nextBytes(it) }
                val sealed = nonce + cipher(Cipher.ENCRYPT_MODE, info, nonce, index, total).doFinal(piece, 0, length)
                call("PUT", "${info.id}/$index", token, sealed.toRequestBody("application/octet-stream".toMediaType()))
                progress((index + 1f) / total)
            }
        }
    }

    fun download(info: MediaInfo, target: File, token: String, alive: () -> Boolean, progress: (Float) -> Unit) {
        val total = count(info.size)
        val temp = File(target.path + ".part")
        try {
            temp.outputStream().use { out ->
                for (index in 0 until total) {
                    if (!alive()) return
                    val sealed = call("GET", "${info.id}/$index", token)
                    if (sealed.size < 28) throw FileGone()
                    val plain = try {
                        cipher(Cipher.DECRYPT_MODE, info, sealed.copyOf(12), index, total).doFinal(sealed, 12, sealed.size - 12)
                    } catch (_: GeneralSecurityException) {
                        throw FileGone()
                    }
                    out.write(plain)
                    progress((index + 1f) / total)
                }
            }
            if (!temp.renameTo(target)) throw IOException("rename")
        } finally {
            temp.delete()
        }
    }

    /** Best effort: the server removes old files by itself */
    fun delete(info: MediaInfo, token: String) {
        try { call("DELETE", info.id, token) } catch (_: Exception) {}
    }
}
