package com.offlineshare.app

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pGroup
import android.net.wifi.p2p.WifiP2pManager
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import java.io.IOException
import java.security.SecureRandom
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/**
 * Direct Wi-Fi between two phones. The host opens a Wi-Fi Direct group, which
 * other phones, iPhones included, can join like a normal network.
 */
@SuppressLint("MissingPermission")
class WifiDirectLink(context: Context) {
    private val app = context.applicationContext
    private val wifi = app.getSystemService(WifiManager::class.java)
    private val connectivity = app.getSystemService(ConnectivityManager::class.java)
    private val p2p: WifiP2pManager? = app.getSystemService(WifiP2pManager::class.java)
    private var channel: WifiP2pManager.Channel? = null
    private var joined: ConnectivityManager.NetworkCallback? = null

    val isOn get() = wifi.isWifiEnabled
    val supports5GHz get() = wifi.is5GHzBandSupported

    private fun open(manager: WifiP2pManager): WifiP2pManager.Channel {
        val ch = manager.initialize(app, Looper.getMainLooper(), null)
            ?: throw IOException("Could not start Wi-Fi Direct")
        channel = ch
        // A group left over from before makes every new request fail as busy.
        removeGroup(manager, ch)
        return ch
    }

    /** Runs a request, trying again for a moment while Wi-Fi Direct is busy. */
    private fun request(until: Long, start: (WifiP2pManager.ActionListener) -> Unit): Boolean {
        var refused = 0
        while (true) {
            val started = CompletableFuture<Boolean>()
            start(object : WifiP2pManager.ActionListener {
                override fun onSuccess() { started.complete(true) }
                override fun onFailure(reason: Int) {
                    Log.w(TAG, "Wi-Fi Direct request failed, reason $reason")
                    // Anything but busy is likely to stay, such as no 5 GHz here.
                    if (reason != WifiP2pManager.BUSY) refused++
                    started.complete(false)
                }
            })
            if (runCatching { started.get(5, TimeUnit.SECONDS) }.getOrDefault(false)) return true
            if (refused > 1 || now() + 1000 > until) return false
            Thread.sleep(1000)
        }
    }

    private fun config(ssid: String, password: String) =
        WifiP2pConfig.Builder().setNetworkName(ssid).setPassphrase(password)

    @Synchronized
    fun host(ghz5: Boolean): Map<String, Any> {
        leave()
        if (!isOn) throw IOException("Wi-Fi is off")
        val manager = p2p ?: throw IOException("Wi-Fi Direct is not available")
        val ch = open(manager)
        val random = SecureRandom()
        fun letters(n: Int) = String(CharArray(n) { LETTERS[random.nextInt(LETTERS.length)] })
        val ssid = "DIRECT-${letters(2)}-Share${letters(4)}"
        val password = letters(16)

        fun create(band: Int): WifiP2pGroup? {
            val until = now() + 12_000
            val config = config(ssid, password).setGroupOperatingBand(band).build()
            if (!request(until) { manager.createGroup(ch, config, it) }) return null
            return awaitGroup(manager, ch, ssid, owner = true, until)
        }

        // 5 GHz is several times faster, so 2.4 GHz is only the last resort.
        var group = if (ghz5 && supports5GHz) create(WifiP2pConfig.GROUP_OWNER_BAND_5GHZ) else null
        if (group == null) {
            removeGroup(manager, ch)
            group = create(WifiP2pConfig.GROUP_OWNER_BAND_AUTO)
        }
        if (group == null) {
            leave()
            throw IOException("Could not create a direct Wi-Fi link")
        }
        Log.i(TAG, "Hosting on ${group.frequency} MHz")
        val address = CompletableFuture<String?>()
        manager.requestConnectionInfo(ch) { address.complete(it?.groupOwnerAddress?.hostAddress) }
        val host = runCatching { address.get(3, TimeUnit.SECONDS) }.getOrNull() ?: "192.168.49.1"
        return mapOf("ssid" to ssid, "password" to password, "host" to host, "frequency" to group.frequency)
    }

    private fun awaitGroup(
        manager: WifiP2pManager, ch: WifiP2pManager.Channel, ssid: String, owner: Boolean, until: Long,
    ): WifiP2pGroup? {
        val start = now()
        while (now() < until) {
            val info = CompletableFuture<Boolean>()
            // Formed means that this phone also has its address.
            manager.requestConnectionInfo(ch) { info.complete(it?.groupFormed == true) }
            val group = CompletableFuture<WifiP2pGroup?>()
            manager.requestGroupInfo(ch) { group.complete(it) }
            val formed = runCatching { info.get(2, TimeUnit.SECONDS) }.getOrDefault(false)
            val g = runCatching { group.get(2, TimeUnit.SECONDS) }.getOrNull()
            if (formed && g != null && g.isGroupOwner == owner && g.networkName == ssid) return g
            // A search that found nothing ends by itself; no use in waiting on.
            if (!owner && g == null && now() - start > 1500 && !connecting(manager, ch)) return null
            Thread.sleep(250)
        }
        return null
    }

    private fun connecting(manager: WifiP2pManager, ch: WifiP2pManager.Channel): Boolean {
        val state = CompletableFuture<Boolean>()
        @Suppress("DEPRECATION")
        manager.requestNetworkInfo(ch) { state.complete(it.isConnectedOrConnecting) }
        return runCatching { state.get(2, TimeUnit.SECONDS) }.getOrDefault(true)
    }

    private fun removeGroup(manager: WifiP2pManager, ch: WifiP2pManager.Channel) {
        val removed = CompletableFuture<Unit>()
        manager.removeGroup(ch, object : WifiP2pManager.ActionListener {
            override fun onSuccess() { removed.complete(Unit) }
            override fun onFailure(reason: Int) { removed.complete(Unit) }
        })
        runCatching { removed.get(3, TimeUnit.SECONDS) }
    }

    @Synchronized
    fun join(ssid: String, password: String, frequency: Int) {
        leave()
        if (!isOn) throw IOException("Wi-Fi is off")
        if (p2p != null && joinDirect(p2p, ssid, password, frequency)) return
        leave()
        joinAsNetwork(ssid, password)
    }

    /** Joins as a Wi-Fi Direct client. Android asks nothing, and other Wi-Fi stays connected. */
    private fun joinDirect(manager: WifiP2pManager, ssid: String, password: String, frequency: Int): Boolean {
        val ch = open(manager)
        // One search can miss the host, so keep asking. The known channel is
        // quickest; every third try searches all of them.
        val until = now() + 25_000
        var tries = 0
        while (now() < until) {
            val mhz = if (++tries % 3 == 0) 0 else frequency
            val config = config(ssid, password).apply { if (mhz > 0) setGroupOperatingFrequency(mhz) }.build()
            if (!request(until) { manager.connect(ch, config, it) }) break
            if (awaitGroup(manager, ch, ssid, owner = false, until) != null) {
                Log.i(TAG, "Joined over Wi-Fi Direct, try $tries")
                return true
            }
        }
        manager.cancelConnect(ch, null)
        Log.w(TAG, "Joining over Wi-Fi Direct failed")
        return false
    }

    /** Joins like an ordinary network, for which Android asks the person first. */
    private fun joinAsNetwork(ssid: String, password: String) {
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(
                WifiNetworkSpecifier.Builder().setSsid(ssid).setWpa2Passphrase(password).build(),
            )
            .build()
        val ready = CompletableFuture<Unit>()
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                // Without this, sockets would use the mobile network instead.
                connectivity.bindProcessToNetwork(network)
                ready.complete(Unit)
            }

            override fun onLost(network: Network) {
                connectivity.bindProcessToNetwork(null)
            }

            override fun onUnavailable() {
                ready.completeExceptionally(IOException("Could not join the Wi-Fi link"))
            }
        }
        joined = callback
        connectivity.requestNetwork(request, callback, JOIN_MS)
        try {
            ready.get(JOIN_MS + 2000L, TimeUnit.MILLISECONDS)
        } catch (e: ExecutionException) {
            leave()
            throw e.cause ?: e
        } catch (e: TimeoutException) {
            leave()
            throw IOException("Could not join the Wi-Fi link")
        }
    }

    @Synchronized
    fun leave() {
        joined?.let {
            runCatching { connectivity.unregisterNetworkCallback(it) }
            connectivity.bindProcessToNetwork(null)
        }
        joined = null
        channel?.let { ch ->
            p2p?.let { removeGroup(it, ch) }
            runCatching { ch.close() }
        }
        channel = null
    }

    private fun now() = SystemClock.elapsedRealtime()

    private companion object {
        const val TAG = "OfflineShareWifi"
        const val LETTERS = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        const val JOIN_MS = 30_000
    }
}
