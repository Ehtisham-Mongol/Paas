package com.offlineshare.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build

object Permissions {
    private fun required(): List<String> = buildList {
        if (Build.VERSION.SDK_INT >= 31) {
            add(Manifest.permission.BLUETOOTH_SCAN)
            add(Manifest.permission.BLUETOOTH_CONNECT)
            add(Manifest.permission.BLUETOOTH_ADVERTISE)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            add(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else {
            // Android 12 and older only allow Wi-Fi Direct with location.
            add(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        if (Build.VERSION.SDK_INT <= 29) add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
    }

    private fun Context.lacks(p: String) = checkSelfPermission(p) != PackageManager.PERMISSION_GRANTED

    fun requiredMissing(c: Context) = required().filter { c.lacks(it) }

    fun missing(c: Context): List<String> {
        val need = requiredMissing(c).toMutableList()
        if (Build.VERSION.SDK_INT >= 33 && c.lacks(Manifest.permission.POST_NOTIFICATIONS)) {
            need.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        // Android 12 ignores a precise-location request without the coarse one.
        if (Manifest.permission.ACCESS_FINE_LOCATION in need) {
            need.add(Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        return need
    }

    /** Older Android versions also need the location switch turned on. */
    fun locationReady(c: Context) = Build.VERSION.SDK_INT >= 33 ||
        c.getSystemService(LocationManager::class.java).isLocationEnabled
}
