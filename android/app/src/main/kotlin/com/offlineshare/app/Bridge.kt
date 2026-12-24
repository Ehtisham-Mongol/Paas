package com.offlineshare.app

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import javax.crypto.Cipher

/** Routes calls from Dart to Bluetooth, Wi-Fi and storage code. */
class Bridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val pool = Executors.newCachedThreadPool()
    private val methods = MethodChannel(messenger, "offline_share/methods")
    private val events = EventChannel(messenger, "offline_share/events")
    private var sink: EventChannel.EventSink? = null
    private val waiting = ArrayList<Map<String, Any?>>()

    private val bluetooth = BluetoothLink(activity, ::emit)
    private val wifi = WifiDirectLink(activity)
    private val files = Files(activity)
    private val hashes = RunningHashes(files::descriptor)
    private val voice = VoiceRecorder(activity)

    private var pickResult: MethodChannel.Result? = null
    private var permissionResult: MethodChannel.Result? = null
    private var enableResult: MethodChannel.Result? = null

    /** Tells Dart when Wi-Fi is switched on or off. */
    private val wifiSwitch = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) = emit(mapOf("e" to "wifi", "on" to wifi.isOn))
    }

    init {
        activity.registerReceiver(wifiSwitch, IntentFilter(WifiManager.WIFI_STATE_CHANGED_ACTION))
        methods.setMethodCallHandler { call, result -> handle(call, result) }
        events.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, s: EventChannel.EventSink) {
                sink = s
                waiting.forEach(s::success)
                waiting.clear()
            }

            override fun onCancel(args: Any?) {
                sink = null
            }
        })
    }

    private fun emit(event: Map<String, Any?>) {
        main.post { sink?.success(event) ?: waiting.add(event) }
    }

    /** Runs blocking work off the main thread and answers on it. */
    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        pool.execute {
            val answer = runCatching(work)
            main.post {
                answer.fold(
                    { result.success(if (it is Unit) null else it) },
                    { result.error("failed", it.message ?: it.javaClass.simpleName, null) },
                )
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        fun str(key: String) = call.argument<String>(key)!!
        fun bytes(key: String) = call.argument<ByteArray>(key)!!
        fun int(key: String) = call.argument<Int>(key)!!
        fun long(key: String) = (call.argument<Number>(key)!!).toLong()
        when (call.method) {
            "requestPermissions" -> requestPermissions(result)
            "enableBluetooth" -> enableBluetooth(result)
            "status" -> result.success(
                mapOf(
                    "bluetooth" to bluetooth.isOn,
                    "wifi" to wifi.isOn,
                    "ghz5" to wifi.supports5GHz,
                    "location" to Permissions.locationReady(activity),
                    "model" to Build.MODEL,
                ),
            )
            "openWifiSettings" -> {
                activity.startActivity(Intent(android.provider.Settings.Panel.ACTION_WIFI))
                result.success(null)
            }
            "openLocationSettings" -> {
                activity.startActivity(Intent(android.provider.Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                result.success(null)
            }
            "startVisible" -> background(result) { bluetooth.startVisible(str("id"), str("name")) }
            "stopVisible" -> background(result) { bluetooth.stopVisible() }
            "startScan" -> background(result) { bluetooth.startScan() }
            "stopScan" -> background(result) { bluetooth.stopScan() }
            "openPipe" -> background(result) { bluetooth.connect(str("address")) }
            "writePipe" -> background(result) { bluetooth.write(int("pipe"), bytes("bytes")) }
            "closePipe" -> background(result) { bluetooth.close(int("pipe")) }
            "seal" -> background(result) { Aes.run(Cipher.ENCRYPT_MODE, bytes("key"), bytes("nonce"), bytes("bytes")) }
            "unseal" -> background(result) { Aes.run(Cipher.DECRYPT_MODE, bytes("key"), bytes("nonce"), bytes("bytes")) }
            "wifiHost" -> background(result) { wifi.host(call.argument<Boolean>("ghz5")!!) }
            "wifiJoin" -> background(result) { wifi.join(str("ssid"), str("password"), int("frequency")) }
            "wifiLeave" -> background(result) { wifi.leave() }
            "setBusy" -> {
                TransferService.set(activity, call.argument<String>("text"))
                result.success(null)
            }
            "inbox" -> background(result) { files.inbox().path }
            "freeSpace" -> background(result) { files.freeSpace() }
            "publish" -> background(result) { files.publish(str("path")) }
            "openFile" -> background(result) { files.open(str("source")) }
            "thumbnail" -> background(result) { files.thumbnail(str("source")) }
            "hashStart" -> result.success(hashes.start(str("source")))
            "hashAvailable" -> {
                hashes.available(int("handle"), long("bytes"))
                result.success(null)
            }
            "hashFinish" -> background(result) { hashes.finish(int("handle"), long("bytes")) }
            "hashCancel" -> background(result) { hashes.cancel(int("handle")) }
            "sourceOpen" -> background(result) { files.openSource(str("source")) }
            "sourceRead" -> background(result) { files.read(int("handle"), long("offset"), int("count")) }
            "sourceClose" -> background(result) { files.closeSource(int("handle")) }
            "pickFiles" -> pick(result, call.argument<Boolean>("images") == true)
            "voiceStart" -> background(result) { voice.start() }
            "voiceStop" -> background(result) { voice.stop(call.argument<Boolean>("keep") == true) }
            "voicePlay" -> background(result) { voice.play(str("path")) }
            "voiceStopPlaying" -> background(result) { voice.stopPlaying() }
            else -> result.notImplemented()
        }
    }

    private fun requestPermissions(result: MethodChannel.Result) {
        val missing = Permissions.missing(activity)
        if (missing.isEmpty()) return result.success(true)
        permissionResult?.success(false)
        permissionResult = result
        activity.requestPermissions(missing.toTypedArray(), PERMISSIONS)
    }

    fun onPermissionsResult(code: Int) {
        if (code != PERMISSIONS) return
        permissionResult?.success(Permissions.requiredMissing(activity).isEmpty())
        permissionResult = null
    }

    private fun enableBluetooth(result: MethodChannel.Result) {
        if (bluetooth.isOn) return result.success(true)
        enableResult?.success(false)
        enableResult = result
        @Suppress("DEPRECATION")
        activity.startActivityForResult(
            Intent(android.bluetooth.BluetoothAdapter.ACTION_REQUEST_ENABLE), ENABLE,
        )
    }

    private fun pick(result: MethodChannel.Result, images: Boolean) {
        pickResult?.success(emptyList<Any>())
        pickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        if (images) intent.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
        @Suppress("DEPRECATION")
        activity.startActivityForResult(intent, PICK)
    }

    fun onActivityResult(code: Int, resultCode: Int, data: Intent?): Boolean {
        when (code) {
            ENABLE -> {
                enableResult?.success(resultCode == Activity.RESULT_OK)
                enableResult = null
            }
            PICK -> {
                val result = pickResult ?: return true
                pickResult = null
                val uris = if (resultCode == Activity.RESULT_OK) urisOf(data) else emptyList()
                background(result) {
                    uris.map {
                        runCatching {
                            activity.contentResolver.takePersistableUriPermission(
                                it, Intent.FLAG_GRANT_READ_URI_PERMISSION,
                            )
                        }
                        files.describe(it)
                    }
                }
            }
            else -> return false
        }
        return true
    }

    private fun urisOf(data: Intent?): List<Uri> {
        val clip = data?.clipData
        if (clip != null) return (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        return listOfNotNull(data?.data)
    }

    /** Files or text shared into the app from elsewhere. */
    fun onIntent(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND && intent?.action != Intent.ACTION_SEND_MULTIPLE) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val clip = intent.clipData
        // Only content: other apps must not make us send our own private files.
        val uris = (0 until (clip?.itemCount ?: 0))
            .mapNotNull { clip!!.getItemAt(it).uri }
            .filter { it.scheme == "content" }
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        intent.action = Intent.ACTION_MAIN
        pool.execute {
            val described = uris.mapNotNull { runCatching { files.describe(it) }.getOrNull() }
            if (described.isNotEmpty() || !text.isNullOrBlank()) {
                emit(mapOf("e" to "shared", "files" to described, "text" to if (uris.isEmpty()) text else null))
            }
        }
    }

    fun dispose() {
        runCatching { activity.unregisterReceiver(wifiSwitch) }
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        TransferService.set(activity, null)
        pool.execute {
            bluetooth.dispose()
            wifi.leave()
            voice.stop(false)
            voice.stopPlaying()
            hashes.cancelAll()
            files.closeAll()
        }
        pool.shutdown()
    }

    private companion object {
        const val PERMISSIONS = 41
        const val ENABLE = 42
        const val PICK = 43
    }
}
