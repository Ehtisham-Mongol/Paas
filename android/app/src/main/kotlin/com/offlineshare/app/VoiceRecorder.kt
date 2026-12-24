package com.offlineshare.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.media.MediaRecorder
import java.io.File
import java.io.IOException

class VoiceRecorder(private val context: Context) {
    private var recorder: MediaRecorder? = null
    private var file: File? = null
    private var player: MediaPlayer? = null

    /** False means the microphone permission was just asked for. */
    @Synchronized
    fun start(activity: Activity): Boolean {
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            activity.runOnUiThread { activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 44) }
            return false
        }
        stop(false)
        val target = File(File(context.filesDir, "voice").apply { mkdirs() }, "voice-${System.currentTimeMillis()}.m4a")
        @Suppress("DEPRECATION")
        val r = MediaRecorder()
        try {
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioEncodingBitRate(64_000)
            r.setAudioSamplingRate(44_100)
            r.setOutputFile(target)
            r.prepare()
            r.start()
        } catch (e: Exception) {
            r.release()
            target.delete()
            throw IOException("Could not use the microphone")
        }
        recorder = r
        file = target
        return true
    }

    @Synchronized
    fun stop(keep: Boolean): String? {
        val r = recorder ?: return null
        // stop() throws when nothing was recorded yet.
        val good = runCatching { r.stop() }.isSuccess
        r.release()
        recorder = null
        val f = file
        file = null
        if (keep && good) return f?.path
        f?.delete()
        return null
    }

    @Synchronized
    fun play(path: String) {
        stopPlaying()
        player = MediaPlayer().apply {
            setDataSource(path)
            prepare()
            start()
        }
    }

    @Synchronized
    fun stopPlaying() {
        player?.release()
        player = null
    }
}
