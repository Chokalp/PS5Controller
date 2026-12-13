package com.ps5controller.android

import android.Manifest
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.ps5controller.protocol.DetectedDevice
import com.ps5controller.protocol.LinkState
import com.ps5controller.protocol.checkLoader
import com.ps5controller.protocol.ping as protocolPing
import com.ps5controller.protocol.scan as protocolScan
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import java.net.Inet4Address

/** Shared link state (ConsoleLink.swift, minus the 8471 listener which comes in step 3). */
class Link(
    private val scope: CoroutineScope,
    private val wifiIP: () -> String?,
    private val ensureLocalNetwork: suspend () -> Boolean,
) {
    var consoleIP by mutableStateOf("")          // not remembered after the app quits
        private set
    var state by mutableStateOf<LinkState>(LinkState.Idle)
        private set
    var scanProgress by mutableStateOf<Int?>(null)
        private set
    var foundDevices by mutableStateOf<List<DetectedDevice>>(emptyList())
        private set
    var hasScanned by mutableStateOf(false)
        private set
    var scanError by mutableStateOf<String?>(null)
        private set

    fun select(address: String) {
        val ip = address.trim()
        if (ip.isEmpty()) return
        if (ip != consoleIP) {
            consoleIP = ip
            state = LinkState.Connecting
        }
        scope.launch {
            val result = checkLoader(ip)
            if (ip == consoleIP && state != LinkState.Connected) state = result
        }
    }

    fun scan() {
        if (scanProgress != null) return
        scanError = null
        foundDevices = emptyList()
        val myIP = wifiIP()
        if (myIP == null) { scanError = "Not on Wi-Fi"; return }
        scanProgress = 0
        scope.launch {
            try {
                if (ensureLocalNetwork()) {
                    foundDevices = protocolScan(myIP, emptySet()) { scanProgress = it }
                }
            } finally {
                scanProgress = null
                hasScanned = true
            }
        }
    }

    suspend fun ping(ip: String): DetectedDevice =
        if (ensureLocalNetwork()) protocolPing(ip) else DetectedDevice(ip)
}

/** The phone's Wi-Fi IPv4 address, or null when not on Wi-Fi. */
fun wifiIPv4(context: Context): String? {
    val cm = context.getSystemService(ConnectivityManager::class.java)
    val net = cm.activeNetwork ?: return null
    if (cm.getNetworkCapabilities(net)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) != true) return null
    return cm.getLinkProperties(net)?.linkAddresses?.map { it.address }?.filterIsInstance<Inet4Address>()
        ?.firstOrNull()?.hostAddress
}

const val LOCAL_NETWORK_PERMISSION = Manifest.permission.ACCESS_LOCAL_NETWORK
