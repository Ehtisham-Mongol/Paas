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

    @Synchronized
    fun host(ghz5: Boolean): Map<String, String> {
        leave()
        if (!isOn) throw IOException("Wi-Fi is off")
        val manager = p2p ?: throw IOException("Wi-Fi Direct is not available")
        val ch = manager.initialize(app, Looper.getMainLooper(), null)
            ?: throw IOException("Could not start Wi-Fi Direct")
        channel = ch
        val random = SecureRandom()
        fun letters(n: Int) = String(CharArray(n) { LETTERS[random.nextInt(LETTERS.length)] })
        val ssid = "DIRECT-${letters(2)}-Share${letters(4)}"
        val password = letters(16)

        fun create(band: Int): Boolean {
            val config = WifiP2pConfig.Builder()
                .setNetworkName(ssid)
                .setPassphrase(password)
                .setGroupOperatingBand(band)
                .build()
            val started = CompletableFuture<Boolean>()
            manager.createGroup(ch, config, object : WifiP2pManager.ActionListener {
                override fun onSuccess() { started.complete(true) }
                override fun onFailure(reason: Int) { started.complete(false) }
            })
            return runCatching { started.get(8, TimeUnit.SECONDS) }.getOrDefault(false) && awaitGroup(manager, ch, ssid)
        }

        val fast = ghz5 && supports5GHz && create(WifiP2pConfig.GROUP_OWNER_BAND_5GHZ)
        if (!fast) {
            removeGroup(manager, ch)
            if (!create(WifiP2pConfig.GROUP_OWNER_BAND_AUTO)) {
                leave()
                throw IOException("Could not create a direct Wi-Fi link")
            }
        }
        val address = CompletableFuture<String?>()
        manager.requestConnectionInfo(ch) { address.complete(it?.groupOwnerAddress?.hostAddress) }
        val host = runCatching { address.get(3, TimeUnit.SECONDS) }.getOrNull() ?: "192.168.49.1"
        return mapOf("ssid" to ssid, "password" to password, "host" to host)
    }

    private fun awaitGroup(manager: WifiP2pManager, ch: WifiP2pManager.Channel, ssid: String): Boolean {
        repeat(20) {
            val group = CompletableFuture<WifiP2pGroup?>()
            manager.requestGroupInfo(ch) { group.complete(it) }
            val g = runCatching { group.get(2, TimeUnit.SECONDS) }.getOrNull()
            if (g != null && g.isGroupOwner && g.networkName == ssid) return true
            Thread.sleep(300)
        }
        return false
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
    fun join(ssid: String, password: String) {
        leave()
        if (!isOn) throw IOException("Wi-Fi is off")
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

    private companion object {
        const val LETTERS = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        const val JOIN_MS = 50_000
    }
}
