package app.helmetalk

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.OpenableColumns
import app.helmetalk.core.SongStore
import java.io.File

/**
 * Songs are audio files in Helmetalk's music folder: Android/data/app.helmetalk/files/Music
 * (reachable from a computer over USB). The file name is the song id, as on the iPhone.
 */
class SongDir(private val context: Context) : SongStore {
    private val exts = setOf("mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "aif", "aiff", "caf", "3gp", "mp4")

    val folder: File get() = (context.getExternalFilesDir(Environment.DIRECTORY_MUSIC) ?: File(context.filesDir, "Music")).apply { mkdirs() }

    override fun list(): List<String> =
        folder.listFiles()?.filter { it.isFile && it.extension.lowercase() in exts }?.map { it.name }
            ?.sortedBy { it.lowercase() } ?: emptyList()

    override fun file(name: String): File? = File(folder, safe(name)).takeIf { it.isFile && it.length() > 0 }

    override fun add(src: File, name: String): Boolean = runCatching {
        val tmp = File(folder, ".incoming-" + safe(name))
        src.copyTo(tmp, overwrite = true)
        val dest = File(folder, safe(name))
        if (!tmp.renameTo(dest)) { tmp.copyTo(dest, overwrite = true); tmp.delete() }
        true
    }.getOrDefault(false)

    override fun remove(name: String) { File(folder, safe(name)).delete() }

    /** Copies picked files (Files app / storage) into the music folder. */
    fun import(uris: List<Uri>): Int {
        var n = 0
        for (u in uris) runCatching {
            val display = context.contentResolver.query(u, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            } ?: "Song-${System.currentTimeMillis()}.mp3"
            context.contentResolver.openInputStream(u)?.use { input ->
                File(folder, safe(display)).outputStream().use { input.copyTo(it) }
                n++
            }
        }
        return n
    }

    private fun safe(name: String) = name.replace('/', '_').replace('\\', '_').trimStart('.').ifEmpty { "song" }
}
