package com.offlineshare.app

import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine = EngineHost.get(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        EngineHost.attach(this)
        // A recreated screen gets its old intent again.
        if (savedInstanceState == null) EngineHost.bridge?.onIntent(intent)
    }

    override fun onDestroy() {
        super.onDestroy()
        EngineHost.detach(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        EngineHost.bridge?.onIntent(intent)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (EngineHost.bridge?.onActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        EngineHost.bridge?.onPermissionsResult(code)
    }
}
