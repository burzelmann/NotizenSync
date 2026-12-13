package de.thomas.notizensync.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.os.Build
import de.thomas.notizensync.core.NoteAttachment
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.security.MessageDigest

class AttachmentStore(private val directory: File) {
    companion object {
        private const val MAX_PIXEL_SIZE = 1600
        private const val JPEG_QUALITY = 80

        fun forContext(context: Context): AttachmentStore =
            AttachmentStore(File(context.applicationContext.filesDir, "attachments"))

        fun sha256Hex(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes)
                .joinToString("") { "%02x".format(it) }

        private fun sanitizedHash(raw: String): String =
            raw.lowercase().filter { it in '0'..'9' || it in 'a'..'f' }
    }

    init {
        if (!directory.exists()) directory.mkdirs()
    }

    fun fileFor(sha256: String): File = File(directory, "${sanitizedHash(sha256)}.jpg")

    fun hasAttachment(sha256: String): Boolean = fileFor(sha256).exists()

    fun readAttachment(sha256: String): ByteArray? =
        fileFor(sha256).takeIf { it.exists() }?.readBytes()

    fun saveRawAttachment(sha256: String, data: ByteArray) {
        val clean = sanitizedHash(sha256)
        val computed = sha256Hex(data)
        require(computed == clean) { "Anhang-Prüfsumme (SHA-256) stimmt nicht überein." }
        val target = fileFor(computed)
        if (!target.exists()) {
            directory.mkdirs()
            val tmp = File(directory, "$computed.tmp")
            tmp.writeBytes(data)
            tmp.renameTo(target)
        }
    }

    fun importImageStream(input: InputStream): NoteAttachment =
        importImageBytes(input.readBytes())

    fun importImageBytes(rawBytes: ByteArray): NoteAttachment {
        val decoded: Bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val src = ImageDecoder.createSource(rawBytes)
            ImageDecoder.decodeBitmap(src) { decoder, info, _ ->
                decoder.isMutableRequired = false
                val w = info.size.width
                val h = info.size.height
                val maxDim = maxOf(w, h)
                if (maxDim > MAX_PIXEL_SIZE && maxDim > 0) {
                    val scale = MAX_PIXEL_SIZE.toFloat() / maxDim.toFloat()
                    decoder.setTargetSize(
                        (w * scale).toInt().coerceAtLeast(1),
                        (h * scale).toInt().coerceAtLeast(1)
                    )
                }
            }
        } else {
            val raw = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size)
                ?: throw IllegalArgumentException("Die Bilddatei konnte nicht gelesen werden.")
            val maxDim = maxOf(raw.width, raw.height)
            if (maxDim > MAX_PIXEL_SIZE && maxDim > 0) {
                val scale = MAX_PIXEL_SIZE.toFloat() / maxDim.toFloat()
                Bitmap.createScaledBitmap(
                    raw,
                    (raw.width * scale).toInt().coerceAtLeast(1),
                    (raw.height * scale).toInt().coerceAtLeast(1),
                    true
                )
            } else {
                raw
            }
        }

        val out = ByteArrayOutputStream()
        if (!decoded.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)) {
            throw IllegalStateException("Das Bild konnte nicht komprimiert werden.")
        }
        val jpegBytes = out.toByteArray()
        val hash = sha256Hex(jpegBytes)
        val target = fileFor(hash)
        if (!target.exists()) {
            directory.mkdirs()
            val tmp = File(directory, "$hash.tmp")
            tmp.writeBytes(jpegBytes)
            tmp.renameTo(target)
        }

        return NoteAttachment(
            sha256 = hash,
            mimeType = "image/jpeg",
            width = decoded.width,
            height = decoded.height,
            sizeBytes = jpegBytes.size
        )
    }
}
