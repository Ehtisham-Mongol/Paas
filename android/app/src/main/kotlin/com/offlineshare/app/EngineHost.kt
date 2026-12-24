package com.offlineshare.app

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * Owns the running app, so that it can go on without a screen. It ends once
 * there is neither a screen nor a connection. Main thread only.
 */
@SuppressLint("StaticFieldLeak") // Holds the application context only.
object EngineHost {
    private const val GRACE_MS = 5_000L
    private val main = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var screen: MainActivity? = null
    private val release = Runnable { releaseIfIdle() }

    var bridge: Bridge? = null
        private set

    /** Whether there is a connection to keep. */
    var busy = false
        set(value) {
            field = value
            if (!value) releaseSoon()
        }

    fun get(c: Context): FlutterEngine {
        main.removeCallbacks(release)
        return engine ?: FlutterEngine(c.applicationContext).also {
            engine = it
            bridge = Bridge(c.applicationContext, it.dartExecutor.binaryMessenger)
            it.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        }
    }

    fun attach(a: MainActivity) {
        main.removeCallbacks(release)
        screen = a
        bridge?.activity = a
    }

    fun detach(a: MainActivity) {
        if (screen !== a) return
        screen = null
        bridge?.activity = null
        releaseSoon()
    }

    /** Leaves time to save, or to come straight back. */
    fun releaseSoon() {
        main.removeCallbacks(release)
        main.postDelayed(release, GRACE_MS)
    }

    private fun releaseIfIdle() {
        if (screen != null || busy) return
        bridge?.dispose()
        bridge = null
        engine?.destroy()
        engine = null
    }
}
