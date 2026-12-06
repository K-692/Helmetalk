package app.helmetalk

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.util.Log
import app.helmetalk.core.Discovery
import java.net.Inet4Address
import java.util.ArrayDeque

/**
 * DNS-SD (NSD) for the Wi-Fi/hotspot link: registers `_htlink._tcp` with TXT id/n/e/v and finds
 * the other phones, the same records the iPhone app publishes with Bonjour.
 */
class NsdDiscovery(private val context: Context) : Discovery {
    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private var reg: NsdManager.RegistrationListener? = null
    private var browse: NsdManager.DiscoveryListener? = null
    private var found: ((String, String, Int) -> Unit)? = null
    private var myID = ""
    private var port = 0
    private val pending = ArrayDeque<NsdServiceInfo>()
    private var resolving = false

    override fun start(id: String, name: String, emoji: String, tcpPort: Int, found: (String, String, Int) -> Unit) {
        this.found = found; myID = id; port = tcpPort
        register(name, emoji)
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(t: String) {}
            override fun onDiscoveryStopped(t: String) {}
            override fun onStartDiscoveryFailed(t: String, e: Int) { Log.w("HT", "nsd discovery failed $e") }
            override fun onStopDiscoveryFailed(t: String, e: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) { synchronized(pending) { pending.add(info) }; resolveNext() }
            override fun onServiceLost(info: NsdServiceInfo) {}
        }
        browse = l
        runCatching { nsd.discoverServices("_htlink._tcp", NsdManager.PROTOCOL_DNS_SD, l) }
    }

    override fun update(name: String, emoji: String) {
        reg?.let { runCatching { nsd.unregisterService(it) } }
        reg = null
        register(name, emoji)
    }

    override fun stop() {
        reg?.let { runCatching { nsd.unregisterService(it) } }; reg = null
        browse?.let { runCatching { nsd.stopServiceDiscovery(it) } }; browse = null
        synchronized(pending) { pending.clear() }
        found = null
    }

    private fun register(name: String, emoji: String) {
        if (port <= 0) return
        val info = NsdServiceInfo().apply {
            serviceName = myID.take(20)
            serviceType = "_htlink._tcp"
            setPort(port)
            setAttribute("id", myID); setAttribute("n", name.take(40)); setAttribute("e", emoji); setAttribute("v", "1")
        }
        val l = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(i: NsdServiceInfo) {}
            override fun onRegistrationFailed(i: NsdServiceInfo, e: Int) { Log.w("HT", "nsd register failed $e") }
            override fun onServiceUnregistered(i: NsdServiceInfo) {}
            override fun onUnregistrationFailed(i: NsdServiceInfo, e: Int) {}
        }
        reg = l
        runCatching { nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, l) }
    }

    /** NSD resolves one service at a time on older Android versions. */
    @Suppress("DEPRECATION")
    private fun resolveNext() {
        val next = synchronized(pending) {
            if (resolving) return
            pending.poll()?.also { resolving = true }
        } ?: return
        if (next.serviceName == myID.take(20)) { synchronized(pending) { resolving = false }; resolveNext(); return }
        nsd.resolveService(next, object : NsdManager.ResolveListener {
            override fun onResolveFailed(i: NsdServiceInfo, e: Int) { done() }
            override fun onServiceResolved(i: NsdServiceInfo) {
                val id = i.attributes["id"]?.let { String(it) }
                val host = i.host?.hostAddress
                if (id != null && id != myID && host != null) found?.invoke(id, host, i.port)
                done()
            }
            fun done() { synchronized(pending) { resolving = false }; resolveNext() }
        })
    }

    companion object {
        /** The hotspot host: this phone's Wi-Fi gateway(s). */
        fun gateways(context: Context): List<String> {
            val out = LinkedHashSet<String>()
            runCatching {
                val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                for (n in cm.allNetworks) {
                    val caps = cm.getNetworkCapabilities(n) ?: continue
                    if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue
                    cm.getLinkProperties(n)?.routes?.forEach { r ->
                        val g = r.gateway
                        if (r.isDefaultRoute && g is Inet4Address && !g.isAnyLocalAddress) g.hostAddress?.let(out::add)
                    }
                }
            }
            runCatching {
                @Suppress("DEPRECATION")
                val g = (context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager).dhcpInfo.gateway
                if (g != 0) out.add("${g and 0xFF}.${g shr 8 and 0xFF}.${g shr 16 and 0xFF}.${g shr 24 and 0xFF}")
            }
            return out.toList()
        }
    }
}
