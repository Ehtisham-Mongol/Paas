package com.offlineshare.app

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.ParcelUuid
import java.io.IOException
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/**
 * Finds nearby phones over Bluetooth LE and opens byte pipes (L2CAP channels)
 * to them. Encryption happens above this, in Dart.
 */
@SuppressLint("MissingPermission")
class BluetoothLink(context: Context, private val emit: (Map<String, Any?>) -> Unit) {
    private val adapter = context.getSystemService(BluetoothManager::class.java)?.adapter
    private val pipes = ConcurrentHashMap<Int, BluetoothSocket>()
    private val nextPipe = AtomicInteger(1)
    private val found = ConcurrentHashMap<String, Pair<BluetoothDevice, Int>>()
    private var server: BluetoothServerSocket? = null
    private var advertising: AdvertiseCallback? = null
    private var scanning: ScanCallback? = null

    val isOn get() = adapter?.isEnabled == true

    @Synchronized
    fun startVisible(id: String, name: String) {
        stopVisible()
        val bt = adapter?.takeIf { it.isEnabled } ?: throw IOException("Bluetooth is off")
        val advertiser = bt.bluetoothLeAdvertiser
            ?: throw IOException("This phone cannot be found over Bluetooth")
        val listening = bt.listenUsingInsecureL2capChannel()
        server = listening
        thread(isDaemon = true) {
            while (true) {
                val socket = try {
                    listening.accept()
                } catch (e: IOException) {
                    break
                }
                register(socket, incoming = true)
            }
        }
        val callback = object : AdvertiseCallback() {
            override fun onStartFailure(errorCode: Int) {
                emit(mapOf("e" to "visibleFailed", "code" to errorCode))
            }
        }
        advertising = callback
        advertiser.startAdvertising(
            AdvertiseSettings.Builder()
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
                .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
                .setConnectable(true)
                .build(),
            AdvertiseData.Builder().addServiceUuid(ParcelUuid(SERVICE)).build(),
            // The scan response has room for channel, short id and name only.
            AdvertiseData.Builder()
                .addManufacturerData(MAKER, describe(listening.psm, id, name))
                .build(),
            callback,
        )
    }

    private fun describe(psm: Int, id: String, name: String): ByteArray {
        val short = ByteArray(4) { id.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        var label = name
        while (label.toByteArray().size > 20) label = label.substring(0, label.offsetByCodePoints(label.length, -1))
        return ByteBuffer.allocate(6 + label.toByteArray().size)
            .putShort(psm.toShort()).put(short).put(label.toByteArray()).array()
    }

    @Synchronized
    fun stopVisible() {
        advertising?.let { cb -> runCatching { adapter?.bluetoothLeAdvertiser?.stopAdvertising(cb) } }
        advertising = null
        runCatching { server?.close() }
        server = null
    }

    @Synchronized
    fun startScan() {
        if (scanning != null) return
        val scanner = adapter?.takeIf { it.isEnabled }?.bluetoothLeScanner
            ?: throw IOException("Bluetooth is off")
        val callback = object : ScanCallback() {
            override fun onScanResult(type: Int, r: ScanResult) {
                val data = r.scanRecord?.getManufacturerSpecificData(MAKER) ?: return
                if (data.size < 6) return
                val psm = ByteBuffer.wrap(data).short.toInt() and 0xffff
                found[r.device.address] = r.device to psm
                emit(
                    mapOf(
                        "e" to "peer",
                        "address" to r.device.address,
                        "short" to data.copyOfRange(2, 6).joinToString("") { "%02x".format(it) },
                        "name" to String(data, 6, data.size - 6),
                        "rssi" to r.rssi,
                    ),
                )
            }

            override fun onScanFailed(errorCode: Int) {
                scanning = null
                emit(mapOf("e" to "scanFailed", "code" to errorCode))
            }
        }
        scanning = callback
        scanner.startScan(
            listOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build()),
            ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(),
            callback,
        )
    }

    @Synchronized
    fun stopScan() {
        scanning?.let { cb -> runCatching { adapter?.bluetoothLeScanner?.stopScan(cb) } }
        scanning = null
    }

    fun connect(address: String): Int {
        val (device, psm) = found[address] ?: throw IOException("That phone is no longer nearby")
        val socket = device.createInsecureL2capChannel(psm)
        try {
            socket.connect()
        } catch (e: IOException) {
            runCatching { socket.close() }
            throw IOException("Could not connect over Bluetooth")
        }
        return register(socket, incoming = false)
    }

    private fun register(socket: BluetoothSocket, incoming: Boolean): Int {
        val pipe = nextPipe.getAndIncrement()
        pipes[pipe] = socket
        // Announced before reading starts, so Dart never misses the first bytes.
        if (incoming) emit(mapOf("e" to "incoming", "pipe" to pipe))
        thread(isDaemon = true) {
            val buffer = ByteArray(16 * 1024)
            try {
                while (true) {
                    val n = socket.inputStream.read(buffer)
                    if (n < 0) break
                    if (n > 0) emit(mapOf("e" to "data", "pipe" to pipe, "bytes" to buffer.copyOf(n)))
                }
            } catch (e: IOException) {
                // Closed by either side.
            }
            close(pipe)
            emit(mapOf("e" to "closed", "pipe" to pipe))
        }
        return pipe
    }

    fun write(pipe: Int, bytes: ByteArray) {
        val out = pipes[pipe]?.outputStream ?: throw IOException("Connection closed")
        out.write(bytes)
        out.flush()
    }

    fun close(pipe: Int) {
        pipes.remove(pipe)?.let { runCatching { it.close() } }
    }

    fun dispose() {
        stopScan()
        stopVisible()
        pipes.keys.toList().forEach(::close)
    }

    private companion object {
        val SERVICE: UUID = UUID.fromString("6b1f0c52-3d0e-4f0b-9a53-0f5a7e2c91d4")

        /** 0xFFFF is the Bluetooth id reserved for apps without a company id. */
        const val MAKER = 0xFFFF
    }
}
