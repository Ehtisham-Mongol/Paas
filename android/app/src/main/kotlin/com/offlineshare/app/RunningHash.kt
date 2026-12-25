package com.offlineshare.app

import android.os.ParcelFileDescriptor
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/** SHA-256 of files while they are still being sent or received. */
class RunningHashes(private val open: (String) -> ParcelFileDescriptor) {
    private inner class Hash(source: String) {
        private val lock = Object()
        private var available = 0L
        private var size = -1L
        private var stopped = false
        val result = CompletableFuture<String>()

        private val worker = thread(isDaemon = true) {
            try {
                result.complete(run(source))
            } catch (e: Exception) {
                result.completeExceptionally(e)
            }
        }

        /** How far may be read now, or -1 when all is done. */
        private fun next(at: Long): Long = synchronized(lock) {
            while (!stopped && at != size && at >= available) lock.wait()
            if (stopped) throw IOException("Stopped")
            if (at == size) -1 else available
        }

        private fun run(source: String): String {
            val digest = MessageDigest.getInstance("SHA-256")
            var at = 0L
            var limit = next(at)
            if (limit >= 0) {
                ParcelFileDescriptor.AutoCloseInputStream(open(source)).use { input ->
                    val buffer = ByteArray(1 shl 18)
                    while (limit >= 0) {
                        val n = input.read(buffer, 0, minOf(buffer.size.toLong(), limit - at).toInt())
                        if (n < 0) throw IOException("The file is shorter than expected")
                        digest.update(buffer, 0, n)
                        at += n
                        limit = next(at)
                    }
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        fun available(bytes: Long) = synchronized(lock) {
            available = maxOf(available, bytes)
            lock.notifyAll()
        }

        fun finish(bytes: Long): String {
            synchronized(lock) {
                size = bytes
                available = maxOf(available, bytes)
                lock.notifyAll()
            }
            try {
                return result.get()
            } catch (e: ExecutionException) {
                throw e.cause ?: e
            }
        }

        fun cancel() {
            synchronized(lock) {
                stopped = true
                lock.notifyAll()
            }
            worker.join()
        }
    }

    private val hashes = ConcurrentHashMap<Int, Hash>()
    private val next = AtomicInteger(1)

    fun start(source: String): Int = next.getAndIncrement().also { hashes[it] = Hash(source) }

    fun available(handle: Int, bytes: Long) {
        hashes[handle]?.available(bytes)
    }

    fun finish(handle: Int, size: Long): String {
        val hash = hashes[handle] ?: throw IOException("Stopped")
        try {
            return hash.finish(size)
        } finally {
            hashes.remove(handle)
        }
    }

    fun cancel(handle: Int) {
        hashes.remove(handle)?.cancel()
    }

    fun cancelAll() = hashes.keys.toList().forEach(::cancel)
}
