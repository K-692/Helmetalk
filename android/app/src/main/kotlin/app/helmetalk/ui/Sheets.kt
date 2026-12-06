package app.helmetalk.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AddCircle
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.helmetalk.Ride
import app.helmetalk.core.Song
import kotlinx.coroutines.delay

/** Full-screen sheet with a title bar (leading action, title, Done). */
@Composable
private fun Sheet(title: String, onClose: () -> Unit, leading: @Composable () -> Unit = {}, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false)) {
        HelmetalkTheme {
            Column(Modifier.fillMaxSize().background(Theme.background).padding(16.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.width(110.dp)) { leading() }
                    Text(title, color = Theme.text, fontWeight = FontWeight.SemiBold, fontSize = 18.sp,
                        modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    Box(Modifier.width(110.dp), contentAlignment = Alignment.CenterEnd) {
                        TextButton(onClose) { Text("Done", color = Theme.violet, fontWeight = FontWeight.SemiBold) }
                    }
                }
                Spacer(Modifier.height(8.dp))
                content()
            }
        }
    }
}

@Composable
private fun SectionHeader(text: String) =
    Text(text, color = Theme.secondary, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, modifier = Modifier.padding(top = 12.dp, bottom = 6.dp))

@Composable
private fun Footer(text: String) = Text(text, color = Theme.secondary, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))

// MARK: Lobby

@Composable
fun LobbySheet(ride: Ride, onClose: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val v = ride.version.intValue
    val s = ride.session
    var picked by remember { mutableStateOf(setOf<String>()) }
    val available = s.nearby.filter { it.id !in s.connectedIDs }.map { it.id }.toSet()
    val selected = picked.intersect(available)

    Sheet("Lobby", onClose, leading = {
        val all = available.isNotEmpty() && selected == available
        TextButton({ picked = if (all) emptySet() else available }, enabled = available.isNotEmpty()) {
            Text(if (all) "Clear" else "Select all", color = if (available.isEmpty()) Theme.secondary else Theme.violet)
        }
    }) {
        Column(Modifier.weight(1f)) {
            SectionHeader("Nearby riders")
            LazyColumn(Modifier.weight(1f, fill = false)) {
                if (s.nearby.isEmpty()) item {
                    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Theme.card).padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(Modifier.size(20.dp), color = Theme.violet, strokeWidth = 2.dp)
                        Spacer(Modifier.width(10.dp))
                        Text("Searching for riders…", color = Theme.secondary)
                    }
                }
                items(s.nearby, key = { it.id }) { n ->
                    val connected = n.id in s.connectedIDs
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 3.dp).clip(RoundedCornerShape(14.dp)).background(Theme.card)
                            .clickable(enabled = !connected) { picked = if (n.id in selected) selected - n.id else selected + n.id }
                            .padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(Modifier.size(44.dp).clip(CircleShape).background(Theme.background), contentAlignment = Alignment.Center) {
                            Text(n.emoji, fontSize = 24.sp)
                        }
                        Spacer(Modifier.width(12.dp))
                        Text(n.name, color = Theme.text, modifier = Modifier.weight(1f))
                        if (connected) Text("✓ Connected", color = Color(0xFF34C759), fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                        else Icon(if (n.id in selected) Icons.Filled.CheckCircle else Icons.Filled.RadioButtonUnchecked, null, tint = Theme.violet)
                    }
                }
            }
            Footer("Everyone near you who pressed Start shows up here. Riders you connect stay in your group: if someone drops out of range, they rejoin by themselves when they're close again.\n\nRiding with iPhones and Android phones together? Turn on one rider's phone hotspot and have everyone join it (no internet is used).")
        }
        val n = selected.size
        Box(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp))
                .background(if (n == 0) androidx.compose.ui.graphics.SolidColor(Color.Gray.copy(alpha = 0.3f)) else Theme.gradient)
                .clickable(enabled = n > 0) { s.connect(selected.toList()); onClose() }.padding(vertical = 14.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(if (n == 0) "Select riders to connect" else "Connect $n rider${if (n == 1) "" else "s"}",
                color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
        }
    }
}

// MARK: Songs & queue

@Composable
fun SongsSheet(ride: Ride, onClose: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val v = ride.version.intValue
    val s = ride.session
    var query by remember { mutableStateOf("") }
    var toast by remember { mutableStateOf<String?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) { val n = ride.importSongs(uris); toast = "Added $n song${if (n == 1) "" else "s"}" }
    }
    LaunchedEffect(toast) { if (toast != null) { delay(1500); toast = null } }
    val filtered = if (query.isBlank()) s.songs else s.songs.filter { it.title.contains(query.trim(), ignoreCase = true) }

    Sheet("Songs", onClose) {
        OutlinedTextField(query, { query = it }, placeholder = { Text("Find a song") }, singleLine = true,
            modifier = Modifier.fillMaxWidth(),
            colors = OutlinedTextFieldDefaults.colors(focusedBorderColor = Theme.violet, unfocusedBorderColor = Theme.card,
                focusedContainerColor = Theme.card, unfocusedContainerColor = Theme.card))
        LazyColumn(Modifier.weight(1f)) {
            if (query.isBlank()) {
                item { SectionHeader("Up next") }
                s.title?.let { t -> item { SongRow(t, "Now playing", playing = true, onTap = {}) } }
                itemsIndexed(s.queue, key = { i, song -> "q$i-${song.id}" }) { i, song ->
                    SongRow(song.title, null, playing = false, onTap = { s.playNow(song); onClose() }) {
                        IconButton({ s.moveInQueue(i, i - 1) }, enabled = i > 0) { Icon(Icons.Filled.ArrowUpward, "Move up", tint = Theme.secondary) }
                        IconButton({ s.moveInQueue(i, i + 1) }, enabled = i < s.queue.size - 1) { Icon(Icons.Filled.ArrowDownward, "Move down", tint = Theme.secondary) }
                        IconButton({ s.removeFromQueue(i) }) { Icon(Icons.Filled.Close, "Remove from queue", tint = Theme.secondary) }
                    }
                }
                if (s.queue.isEmpty()) item { Footer("Tap ⋮ on a song › Add to queue. Everyone in the group shares this queue.") }
            }
            item { SectionHeader("On this phone") }
            items(filtered, key = { "s-" + it.id }) { song ->
                var menu by remember { mutableStateOf(false) }
                SongRow(song.title, null, playing = s.state.track == song.id, onTap = { s.playNow(song); onClose() }) {
                    Box {
                        IconButton({ menu = true }) { Icon(Icons.Filled.MoreVert, "More", tint = Theme.violet) }
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem({ Text("Play now") }, { menu = false; s.playNow(song); onClose() })
                            DropdownMenuItem({ Text("Play next") }, { menu = false; s.playNext(song); toast = "Playing next" })
                            DropdownMenuItem({ Text("Add to queue") }, { menu = false; s.addToQueue(song); toast = "Added to queue" })
                            DropdownMenuItem({ Text("Delete from this phone", color = Theme.muted) }, { menu = false; s.remove(song) })
                        }
                    }
                }
            }
            item {
                if (s.songs.isEmpty()) Footer("No songs yet. Add audio files below, or copy them into Android/data/app.helmetalk/files/Music from a computer.")
                else if (filtered.isEmpty()) Footer("No song matches “$query”.")
            }
            item {
                Row(Modifier.fillMaxWidth().padding(top = 16.dp).clip(RoundedCornerShape(14.dp)).background(Theme.card)
                    .clickable { picker.launch(arrayOf("audio/*")) }.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.AddCircle, null, tint = Theme.violet)
                    Spacer(Modifier.width(10.dp))
                    Text("Add songs from Files", color = Theme.violet)
                }
                Footer("Songs play with the screen off and in the background, for example while you navigate. When you play a song, riders who don't have it receive it automatically.")
            }
        }
        toast?.let {
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                Text(it, color = Color.White, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clip(CircleShape).background(Theme.violet).padding(horizontal = 16.dp, vertical = 10.dp))
            }
        }
    }
}

@Composable
private fun SongRow(title: String, subtitle: String?, playing: Boolean, onTap: () -> Unit, actions: @Composable () -> Unit = {}) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onTap).padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(if (playing) Icons.Filled.VolumeUp else Icons.Filled.MusicNote, null, tint = Theme.violet, modifier = Modifier.size(24.dp))
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(title, color = if (playing) Theme.violetLight else Theme.text, maxLines = 2, overflow = TextOverflow.Ellipsis)
            subtitle?.let { Text(it, color = Theme.secondary, fontSize = 12.sp) }
        }
        actions()
    }
}

// MARK: Profile

private val emojis = listOf("🏍️", "🛵", "🏁", "🔥", "⚡️", "🚀", "😎", "🤠", "🥷", "🦁", "🐯", "🐺",
    "🦅", "🐉", "🦊", "🐼", "👑", "💜", "🌙", "⭐️", "🎧", "🎸", "🤘", "👻",
    "😀", "😇", "🥳", "🤖", "👽", "💀", "🌈", "🍕")

@Composable
fun ProfileSheet(ride: Ride, onClose: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val v = ride.version.intValue
    var name by remember { mutableStateOf(ride.session.riderName) }
    var custom by remember { mutableStateOf("") }
    val close = { ride.rename(name); onClose() }
    Sheet("Profile", close) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            Box(Modifier.size(110.dp).clip(CircleShape).background(Theme.card).border(2.dp, Theme.violet, CircleShape),
                contentAlignment = Alignment.Center) { Text(ride.session.riderEmoji, fontSize = 64.sp) }
        }
        SectionHeader("Name")
        OutlinedTextField(name, { name = it.take(40) }, singleLine = true, modifier = Modifier.fillMaxWidth(),
            colors = OutlinedTextFieldDefaults.colors(focusedBorderColor = Theme.violet, unfocusedBorderColor = Theme.card,
                focusedContainerColor = Theme.card, unfocusedContainerColor = Theme.card))
        SectionHeader("Picture")
        LazyVerticalGrid(GridCells.Fixed(6), Modifier.weight(1f, fill = false), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(emojis) { e ->
                Box(Modifier.size(48.dp).clip(CircleShape)
                    .background(if (ride.session.riderEmoji == e) Theme.violet.copy(alpha = 0.35f) else Theme.card)
                    .clickable { ride.setEmoji(e) }, contentAlignment = Alignment.Center) { Text(e, fontSize = 28.sp) }
            }
        }
        SectionHeader("Any other emoji")
        OutlinedTextField(custom, { text ->
            val first = firstEmoji(text)
            if (first != null) { ride.setEmoji(first); custom = "" } else custom = text.takeLast(2)
        }, singleLine = true, placeholder = { Text("Type or paste any emoji") }, modifier = Modifier.fillMaxWidth(),
            colors = OutlinedTextFieldDefaults.colors(focusedBorderColor = Theme.violet, unfocusedBorderColor = Theme.card,
                focusedContainerColor = Theme.card, unfocusedContainerColor = Theme.card))
    }
}

/** The first emoji (a whole grapheme, e.g. 👍🏽 or 🏍️) in the text, if any. */
private fun firstEmoji(text: String): String? {
    val it = java.text.BreakIterator.getCharacterInstance()
    it.setText(text)
    var start = it.first()
    var end = it.next()
    while (end != java.text.BreakIterator.DONE) {
        val g = text.substring(start, end)
        val cp = g.codePointAt(0)
        val isEmoji = cp >= 0x1F000 || cp in 0x2600..0x27BF || cp in 0x2300..0x23FF || cp in 0x2B00..0x2BFF ||
            g.contains('️') || cp == 0x00A9 || cp == 0x00AE
        if (isEmoji) return g
        start = end
        end = it.next()
    }
    return null
}
