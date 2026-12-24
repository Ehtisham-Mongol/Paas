package com.offlineshare.app

import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper

/** Takes a reply typed into a notification, even when the app is closed. */
class ReplyReceiver : BroadcastReceiver() {
    override fun onReceive(c: Context, intent: Intent) {
        val peer = intent.getStringExtra(Notifier.PEER) ?: return
        val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(Notifier.REPLY)?.toString()?.trim()
        if (text.isNullOrEmpty()) return
        EngineHost.get(c)
        EngineHost.bridge?.emit(mapOf("e" to "reply", "peer" to peer, "text" to text))
        Notifier.replied(c, peer, text)
        EngineHost.releaseSoon()
        // The app needs a moment to start and to save the message.
        val pending = goAsync()
        Handler(Looper.getMainLooper()).postDelayed({ pending.finish() }, 4_000)
    }
}
