package com.offlineshare.app

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.media.MediaScannerConnection
import android.media.ThumbnailUtils
import android.net.Uri
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.os.StatFs
import android.provider.OpenableColumns
import android.util.Size
import android.webkit.MimeTypeMap
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** Reads picked documents in place, without copying them, and saves received files. */
class Files(private val context: Context) {
    private class Source(val fd: ParcelFileDescriptor) {
        val channel = FileInputStream(fd.fileDescriptor).channel
    }

    private val open = ConcurrentHashMap<Int, Source>()
    private val next = AtomicInteger(1)

    fun inbox(): File {
        @Suppress("DEPRECATION")
        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        return File(downloads, "Offline Share").apply { mkdirs() }
    }

    fun freeSpace(): Long = StatFs(inbox().path).availableBytes

    private fun descriptor(source: String): ParcelFileDescriptor {
        if (source.startsWith("/")) {
            return ParcelFileDescriptor.open(File(source), ParcelFileDescriptor.MODE_READ_ONLY)
        }
        return context.contentResolver.openFileDescriptor(Uri.parse(source), "r")
            ?: throw IOException("Could not open the file")
    }

    fun describe(uri: Uri): Map<String, Any?> {
        var name = uri.lastPathSegment ?: "file"
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) name = it.getString(0) ?: name
        }
        // The provider's own size column can be missing or wrong.
        val size = descriptor(uri.toString()).use { it.statSize }
        if (size < 0) throw IOException("This file cannot be read directly")
        return mapOf(
            "source" to uri.toString(),
            "name" to name,
            "size" to size,
            "mime" to (context.contentResolver.getType(uri) ?: ""),
        )
    }

    fun openSource(source: String): Map<String, Any> {
        val fd = descriptor(source)
        val size = fd.statSize
        if (size < 0) {
            fd.close()
            throw IOException("This file cannot be read directly")
        }
        val handle = next.getAndIncrement()
        open[handle] = Source(fd)
        return mapOf("handle" to handle, "size" to size)
    }

    fun read(handle: Int, offset: Long, count: Int): ByteArray {
        val channel = open[handle]?.channel ?: throw IOException("The file is closed")
        val buffer = ByteBuffer.allocate(count)
        while (buffer.hasRemaining()) {
            if (channel.read(buffer, offset + buffer.position()) < 0) break
        }
        return if (buffer.hasRemaining()) buffer.array().copyOf(buffer.position()) else buffer.array()
    }

    fun closeSource(handle: Int) {
        open.remove(handle)?.let { runCatching { it.channel.close(); it.fd.close() } }
    }

    fun closeAll() = open.keys.toList().forEach(::closeSource)

    fun hash(source: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
        ParcelFileDescriptor.AutoCloseInputStream(descriptor(source)).use { input ->
            val buffer = ByteArray(1 shl 20)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun mimeOf(path: String) =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(File(path).extension.lowercase())

    /** Makes a received file show up in Gallery and Files. */
    fun publish(path: String): String? {
        val done = CompletableFuture<Uri?>()
        MediaScannerConnection.scanFile(context, arrayOf(path), arrayOf(mimeOf(path))) { _, uri -> done.complete(uri) }
        return runCatching { done.get(10, TimeUnit.SECONDS) }.getOrNull()?.toString()
    }

    fun open(source: String) {
        val uri = if (source.startsWith("/")) {
            if (!File(source).exists()) throw IOException("The file no longer exists")
            Uri.parse(publish(source) ?: throw IOException("Could not open the file"))
        } else {
            Uri.parse(source)
        }
        val type = context.contentResolver.getType(uri) ?: mimeOf(source) ?: "*/*"
        val view = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, type)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            context.startActivity(Intent.createChooser(view, null))
        } catch (e: RuntimeException) {
            throw IOException("No app can open this file")
        }
    }

    fun thumbnail(source: String): ByteArray? = runCatching {
        val size = Size(480, 480)
        val bitmap = if (source.startsWith("/")) {
            if (mimeOf(source)?.startsWith("video/") == true) {
                ThumbnailUtils.createVideoThumbnail(File(source), size, null)
            } else {
                ThumbnailUtils.createImageThumbnail(File(source), size, null)
            }
        } else {
            context.contentResolver.loadThumbnail(Uri.parse(source), size, null)
        }
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, 80, it) }.toByteArray()
    }.getOrNull()
}
