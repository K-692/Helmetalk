package app.helmetalk

import android.content.Context
import app.helmetalk.core.Json
import app.helmetalk.core.Rider
import java.util.UUID

/** Settings kept on this phone. */
class Prefs(context: Context) {
    private val p = context.getSharedPreferences("helmetalk", Context.MODE_PRIVATE)

    val riderID: String = p.getString("riderID", null) ?: UUID.randomUUID().toString().uppercase().also {
        p.edit().putString("riderID", it).apply()
    }
    var riderName: String
        get() = p.getString("riderName", null) ?: android.os.Build.MODEL ?: "Rider"
        set(v) = p.edit().putString("riderName", v).apply()
    var riderEmoji: String
        get() = p.getString("riderEmoji", null) ?: "🏍️"
        set(v) = p.edit().putString("riderEmoji", v).apply()
    var voiceVolume: Float
        get() = p.getFloat("voiceVolume", 0.8f)
        set(v) = p.edit().putFloat("voiceVolume", v).apply()
    var musicVolume: Float
        get() = p.getFloat("musicVolume", 0.6f)
        set(v) = p.edit().putFloat("musicVolume", v).apply()
    var noiseReduction: Boolean
        get() = p.getBoolean("noiseReduction", true)
        set(v) = p.edit().putBoolean("noiseReduction", v).apply()
    var rideActive: Boolean
        get() = p.getBoolean("rideActive", false)
        set(v) = p.edit().putBoolean("rideActive", v).apply()

    var crew: List<Rider>
        get() = runCatching {
            (Json.parse(p.getString("crew", "[]") ?: "[]") as List<*>).mapNotNull { e ->
                val m = e as? Map<*, *> ?: return@mapNotNull null
                Rider(m["id"] as? String ?: return@mapNotNull null, m["name"] as? String ?: "Rider", m["emoji"] as? String ?: "🙂")
            }
        }.getOrDefault(emptyList())
        set(v) = p.edit().putString("crew", Json.write(v.map { mapOf("id" to it.id, "name" to it.name, "emoji" to it.emoji) })).apply()
}
