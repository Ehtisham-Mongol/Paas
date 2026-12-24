package com.offlineshare.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Person
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.net.Uri

/** Shows messages, one notification for each phone. Main thread only. */
object Notifier {
    const val CONNECTION = "connection"
    private const val MESSAGES = "messages"
    private const val SENT = "sent"
    const val PEER = "peer"
    const val REPLY = "reply"

    private class Line(val id: String, val text: String, val mine: Boolean, val time: Long)

    private val lines = HashMap<String, ArrayList<Line>>()
    private val names = HashMap<String, String>()

    private fun manager(c: Context) = c.getSystemService(NotificationManager::class.java)

    fun createChannels(c: Context) = manager(c).run {
        createNotificationChannel(
            NotificationChannel(MESSAGES, "Messages", NotificationManager.IMPORTANCE_HIGH),
        )
        createNotificationChannel(
            NotificationChannel(SENT, "Sent and delivered", NotificationManager.IMPORTANCE_LOW),
        )
        createNotificationChannel(
            NotificationChannel(CONNECTION, "Connection", NotificationManager.IMPORTANCE_LOW)
                .apply { setShowBadge(false) },
        )
        // From version 1.
        deleteNotificationChannel("transfer")
    }

    /** The address keeps the intents of different phones apart. */
    private fun address(peer: String) = Uri.fromParts("paas", peer, null)

    private fun open(c: Context, peer: String) = PendingIntent.getActivity(
        c, 1,
        Intent(c, MainActivity::class.java)
            .setData(address(peer)).putExtra(PEER, peer)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    fun message(c: Context, peer: String, name: String, id: String, text: String) {
        names[peer] = name
        lines.getOrPut(peer) { ArrayList() }.add(Line(id, text, false, System.currentTimeMillis()))
        show(c, peer, quiet = false)
    }

    /** Also ends the spinner that Android shows after a reply. */
    fun replied(c: Context, peer: String, text: String) {
        lines.getOrPut(peer) { ArrayList() }.add(Line("", text, true, System.currentTimeMillis()))
        show(c, peer, quiet = true)
    }

    private fun show(c: Context, peer: String, quiet: Boolean) {
        createChannels(c)
        val all = lines[peer] ?: return
        while (all.size > 8) all.removeAt(0)
        val sender = Person.Builder().setName(names[peer] ?: "Phone").setKey(peer).build()
        val style = Notification.MessagingStyle(Person.Builder().setName("You").build())
        for (l in all) style.addMessage(l.text, l.time, if (l.mine) null else sender)
        val reply = PendingIntent.getBroadcast(
            c, 0,
            Intent(c, ReplyReceiver::class.java).setData(address(peer)).putExtra(PEER, peer),
            // Android fills in what was typed.
            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(c, MESSAGES)
            .setSmallIcon(R.drawable.ic_stat_paas)
            .setColor(c.getColor(R.color.paas_blue))
            .setStyle(style)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setContentIntent(open(c, peer))
            .setAutoCancel(true)
            .setOnlyAlertOnce(quiet)
            .addAction(
                Notification.Action.Builder(null, "Reply", reply)
                    .addRemoteInput(RemoteInput.Builder(REPLY).setLabel("Message").build())
                    .setAllowGeneratedReplies(true)
                    .build(),
            )
            .build()
        manager(c).notify("message:$peer", 2, notification)
    }

    fun sent(c: Context, peer: String, name: String, text: String) {
        createChannels(c)
        manager(c).notify(
            "sent:$peer", 3,
            Notification.Builder(c, SENT)
                .setSmallIcon(R.drawable.ic_stat_paas)
                .setColor(c.getColor(R.color.paas_blue))
                .setContentTitle(name)
                .setContentText(text)
                .setContentIntent(open(c, peer))
                .setAutoCancel(true)
                .build(),
        )
    }

    /** Takes back a message that was deleted. */
    fun remove(c: Context, peer: String, id: String) {
        val all = lines[peer] ?: return
        if (!all.removeAll { it.id == id }) return
        if (all.any { !it.mine }) show(c, peer, quiet = true) else clear(c, peer)
    }

    fun clear(c: Context, peer: String) {
        lines.remove(peer)
        manager(c).cancel("message:$peer", 2)
        manager(c).cancel("sent:$peer", 3)
    }
}
