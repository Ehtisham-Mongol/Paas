package com.offlineshare.app

import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import javax.crypto.Cipher

/** Routes calls from Dart to Bluetooth, Wi-Fi and storage code. */
class Bridge(private val context: Context, messenger: BinaryMessenger) {
    /** The screen, while there is one. */
    var activity: Activity? = null
        set(value) {
            field = value
            if (value == null) forgetQuestions()
        }

    private val main = Handler(Looper.getMainLooper())
    private val pool = Executors.newCachedThreadPool()
    private val methods = MethodChannel(messenger, "offline_share/methods")
    private val events = EventChannel(messenger, "offline_share/events")
    private var sink: EventChannel.EventSink? = null
    private val waiting = ArrayList<Map<String, Any?>>()

    private val bluetooth = BluetoothLink(context, ::emit)
    private val wifi = WifiDirectLink(context)
    private val files = Files(context)
    private val hashes = RunningHashes(files::descriptor)
    private val voice = VoiceRecorder(context)

    private var pickResult: MethodChannel.Result? = null
    private var permissionResult: MethodChannel.Result? = null
    private var enableResult: MethodChannel.Result? = null

    /** Tells Dart when Wi-Fi is switched on or off. */
    private val wifiSwitch = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) = emit(mapOf("e" to "wifi", "on" to wifi.isOn))
    }

    /** Android ends searching and visibility with Bluetooth, so both start afresh. */
    private val bluetoothSwitch = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            val state = i.getIntExtra(BluetoothAdapter.EXTRA_STATE, 0)
            if (state != BluetoothAdapter.STATE_ON && state != BluetoothAdapter.STATE_OFF) return
            pool.execute {
                bluetooth.stopScan()
                bluetooth.stopVisible()
                emit(mapOf("e" to "bluetooth", "on" to (state == BluetoothAdapter.STATE_ON)))
            }
        }
    }

    init {
        context.registerReceiver(wifiSwitch, IntentFilter(WifiManager.WIFI_STATE_CHANGED_ACTION))
        context.registerReceiver(bluetoothSwitch, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED))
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

    fun emit(event: Map<String, Any?>) {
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
                    "permitted" to Permissions.requiredMissing(context).isEmpty(),
                    "bluetooth" to bluetooth.isOn,
                    "wifi" to wifi.isOn,
                    "ghz5" to wifi.supports5GHz,
                    "location" to Permissions.locationReady(context),
                    "model" to Build.MODEL,
                ),
            )
            "openWifiSettings" -> {
                openScreen(result, Intent(android.provider.Settings.Panel.ACTION_WIFI))
            }
            "openLocationSettings" -> {
                openScreen(result, Intent(android.provider.Settings.ACTION_LOCATION_SOURCE_SETTINGS))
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
                TransferService.set(context, call.argument<String>("text"))
                result.success(null)
            }
            "batteryFree" -> result.success(
                context.getSystemService(PowerManager::class.java)
                    .isIgnoringBatteryOptimizations(context.packageName),
            )
            "openBatterySettings" ->
                openScreen(result, Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            "openAppSettings" -> openScreen(
                result,
                Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.fromParts("package", context.packageName, null)),
            )
            "notifyMessage" -> {
                Notifier.message(context, str("peer"), str("name"), str("id"), str("text"))
                result.success(null)
            }
            "notifySent" -> {
                Notifier.sent(context, str("peer"), str("name"), str("text"))
                result.success(null)
            }
            "removeNotification" -> {
                Notifier.remove(context, str("peer"), str("id"))
                result.success(null)
            }
            "clearNotifications" -> {
                Notifier.clear(context, str("peer"))
                result.success(null)
            }
            "inbox" -> background(result) { files.inbox().path }
            "freeSpace" -> background(result) { files.freeSpace() }
            "publish" -> background(result) { files.publish(str("path")) }
            "openFile" -> {
                val screen = activity ?: return noScreen(result)
                background(result) { files.open(screen, str("source")) }
            }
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
            "voiceStart" -> {
                val screen = activity ?: return noScreen(result)
                background(result) { voice.start(screen) }
            }
            "voiceStop" -> background(result) { voice.stop(call.argument<Boolean>("keep") == true) }
            "voicePlay" -> background(result) { voice.play(str("path")) }
            "voiceStopPlaying" -> background(result) { voice.stopPlaying() }
            else -> result.notImplemented()
        }
    }

    private fun noScreen(result: MethodChannel.Result) =
        result.error("no_screen", "Open the app first", null)

    private fun openScreen(result: MethodChannel.Result, intent: Intent) {
        val screen = activity ?: return noScreen(result)
        runCatching { screen.startActivity(intent) }
            .onSuccess { result.success(null) }
            .onFailure { result.error("failed", "This phone has no such settings page", null) }
    }

    /** Nobody is left to answer them. */
    private fun forgetQuestions() {
        permissionResult?.success(false)
        permissionResult = null
        enableResult?.success(false)
        enableResult = null
        pickResult?.success(emptyList<Any>())
        pickResult = null
    }

    private fun requestPermissions(result: MethodChannel.Result) {
        val missing = Permissions.missing(context)
        if (missing.isEmpty()) return result.success(true)
        val screen = activity ?: return result.success(Permissions.requiredMissing(context).isEmpty())
        permissionResult?.success(false)
        permissionResult = result
        screen.requestPermissions(missing.toTypedArray(), PERMISSIONS)
    }

    fun onPermissionsResult(code: Int) {
        if (code != PERMISSIONS) return
        permissionResult?.success(Permissions.requiredMissing(context).isEmpty())
        permissionResult = null
    }

    private fun enableBluetooth(result: MethodChannel.Result) {
        if (bluetooth.isOn) return result.success(true)
        val screen = activity ?: return result.success(false)
        enableResult?.success(false)
        enableResult = result
        @Suppress("DEPRECATION")
        screen.startActivityForResult(
            Intent(android.bluetooth.BluetoothAdapter.ACTION_REQUEST_ENABLE), ENABLE,
        )
    }

    private fun pick(result: MethodChannel.Result, images: Boolean) {
        val screen = activity ?: return noScreen(result)
        pickResult?.success(emptyList<Any>())
        pickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        if (images) intent.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
        @Suppress("DEPRECATION")
        screen.startActivityForResult(intent, PICK)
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
                            context.contentResolver.takePersistableUriPermission(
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
        intent?.getStringExtra(Notifier.PEER)?.let {
            intent.removeExtra(Notifier.PEER)
            if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
                emit(mapOf("e" to "openChat", "peer" to it))
            }
            return
        }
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
        runCatching { context.unregisterReceiver(wifiSwitch) }
        runCatching { context.unregisterReceiver(bluetoothSwitch) }
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        TransferService.set(context, null)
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
