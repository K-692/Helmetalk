package app.helmetalk.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.FastForward
import androidx.compose.material.icons.filled.FastRewind
import androidx.compose.material.icons.filled.Forward10
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MicOff
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material.icons.filled.RecordVoiceOver
import androidx.compose.material.icons.filled.Replay10
import androidx.compose.material.icons.filled.Air
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.helmetalk.R
import app.helmetalk.Ride
import app.helmetalk.core.Signal

@Composable
fun HelmetalkScreen(ride: Ride, onStart: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val v = ride.version.intValue   // redraw on every change
    val s = ride.session
    var showSongs by remember { mutableStateOf(false) }
    var showProfile by remember { mutableStateOf(false) }
    var confirmStop by remember { mutableStateOf(false) }

    HelmetalkTheme {
        Column(
            Modifier.fillMaxSize().background(Theme.background).safeDrawingPadding().padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Header(ride, onStop = { confirmStop = true }, onProfile = { showProfile = true })
            // Scrolls on small screens; the Start / Mute button always stays at the bottom.
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Box(Modifier.dimmed(s.active)) { NowPlaying(ride, onSongs = { showSongs = true }) }
                if (s.active) RidersRow(ride)
                Box(Modifier.dimmed(s.active)) { Volumes(ride) }
            }
            if (s.active) MuteButton(ride) else StartButton(onStart)
        }

        if (confirmStop) AlertDialog(
            onDismissRequest = { confirmStop = false },
            title = { Text("Stop Helmetalk?") },
            text = { Text("Voice, music and the connection to your riders will end.") },
            confirmButton = { TextButton({ confirmStop = false; ride.stop() }) { Text("Stop", color = Theme.muted) } },
            dismissButton = { TextButton({ confirmStop = false }) { Text("Cancel") } },
            containerColor = Theme.card,
        )
        if (s.showLobby && s.active) LobbySheet(ride) { s.showLobby = false; ride.version.intValue++ }
        if (showSongs) SongsSheet(ride) { showSongs = false }
        if (showProfile) ProfileSheet(ride) { showProfile = false }
    }
}

private fun Modifier.dimmed(active: Boolean) = this.alpha(if (active) 1f else 0.45f)

@Composable
private fun Header(ride: Ride, onStop: () -> Unit, onProfile: () -> Unit) {
    ride.version.intValue   // redraw on every change (these fields aren't Compose state)
    val s = ride.session
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Image(painterResource(R.drawable.logo), null, Modifier.size(width = 40.dp, height = 32.dp))
        Column(Modifier.weight(1f)) {
            Text("Helmetalk", color = Theme.text, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
            when {
                ride.micDenied -> Text("Microphone is off. Allow it in Settings.", color = Theme.violetLight, fontSize = 12.sp)
                !s.active -> Text("Stopped", color = Theme.secondary, fontSize = 12.sp)
            }
        }
        if (s.active) {
            Row(
                Modifier.clip(CircleShape).background(Theme.muted.copy(alpha = 0.25f)).clickable(onClick = onStop)
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Filled.PowerSettingsNew, null, tint = Theme.muted, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp))
                Text("Stop", color = Theme.muted, fontWeight = FontWeight.SemiBold)
            }
        }
        Box(
            Modifier.size(40.dp).clip(CircleShape).background(Theme.violet.copy(alpha = 0.2f)).clickable(onClick = onProfile),
            contentAlignment = Alignment.Center,
        ) { Text(s.riderEmoji, fontSize = 22.sp) }
    }
}

@Composable
private fun NowPlaying(ride: Ride, onSongs: () -> Unit) {
    ride.version.intValue   // redraw on every change (these fields aren't Compose state)
    val s = ride.session
    val enabled = s.active
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(Theme.card).padding(16.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Image(painterResource(R.drawable.logo), null, Modifier.heightIn(max = 90.dp))
        Text(s.title ?: if (s.songs.isEmpty()) "Tap Songs & queue to add your music" else "Nothing playing",
            color = Theme.text, fontSize = 20.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center,
            maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (s.duration > 0) {
            var dragging by remember { mutableStateOf<Float?>(null) }
            val frac = (s.position / s.duration).toFloat().coerceIn(0f, 1f)
            Slider(
                value = dragging ?: frac,
                onValueChange = { dragging = it },
                onValueChangeFinished = { dragging?.let { s.seek(it * s.duration) }; dragging = null },
                enabled = enabled && !s.state.preparing,
                colors = SliderDefaults.colors(thumbColor = Theme.text, activeTrackColor = Theme.violet),
            )
            Row(Modifier.fillMaxWidth()) {
                Text(time(s.position), color = Theme.secondary, fontSize = 12.sp)
                Spacer(Modifier.weight(1f))
                Text(time(s.duration), color = Theme.secondary, fontSize = 12.sp)
            }
        }
        s.notice?.let { Text(it, color = Theme.violetLight, fontSize = 13.sp, textAlign = TextAlign.Center) }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            val canPlay = enabled && (s.songs.isNotEmpty() || s.state.track != null)
            IconButton({ s.previous() }, enabled = canPlay) { Icon(Icons.Filled.FastRewind, "Previous", tint = Theme.text, modifier = Modifier.size(32.dp)) }
            IconButton({ s.skip(-10.0) }, enabled = canPlay && !s.state.preparing) { Icon(Icons.Filled.Replay10, "Back 10 seconds", tint = Theme.text, modifier = Modifier.size(30.dp)) }
            if (s.state.preparing) {
                Box(Modifier.size(64.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = Theme.violet) }
            } else {
                Box(
                    Modifier.size(64.dp).clip(CircleShape).background(Theme.gradient).clickable(enabled = canPlay) { s.togglePlay() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(if (s.state.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                        if (s.state.playing) "Pause" else "Play", tint = Color.White, modifier = Modifier.size(36.dp))
                }
            }
            IconButton({ s.skip(10.0) }, enabled = canPlay && !s.state.preparing) { Icon(Icons.Filled.Forward10, "Forward 10 seconds", tint = Theme.text, modifier = Modifier.size(30.dp)) }
            IconButton({ s.next() }, enabled = canPlay) { Icon(Icons.Filled.FastForward, "Next", tint = Theme.text, modifier = Modifier.size(32.dp)) }
        }
        s.queue.firstOrNull()?.let { Text("Up next: ${it.title}", color = Theme.secondary, fontSize = 12.sp, maxLines = 1) }
        Row(
            Modifier.clip(CircleShape).background(Theme.violet.copy(alpha = 0.18f)).clickable(enabled = enabled, onClick = onSongs)
                .padding(horizontal = 18.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Filled.LibraryMusic, null, tint = Theme.violet, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text("Songs & queue", color = Theme.text, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun RidersRow(ride: Ride) {
    ride.version.intValue   // redraw on every change (these fields aren't Compose state)
    val s = ride.session
    LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        item { RiderBubble(s.riderEmoji, "You", null) }
        items(s.crew, key = { it.id }) { r ->
            var menu by remember { mutableStateOf(false) }
            Box {
                RiderBubble(r.emoji, r.name, if (r.id in s.connectedIDs) s.signals[r.id] ?: Signal.FAIR else Signal.POOR,
                    Modifier.combinedClickable(onClick = {}, onLongClick = { menu = true }))
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("Remove from group") }, onClick = { menu = false; s.forget(r.id) })
                }
            }
        }
        item {
            Column(horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier.clickable { s.showLobby = true; ride.version.intValue++ }) {
                Box(
                    Modifier.size(56.dp).clip(CircleShape).background(Theme.violet.copy(alpha = 0.2f))
                        .border(1.5.dp, Theme.violet.copy(alpha = 0.6f), CircleShape),
                    contentAlignment = Alignment.Center,
                ) { Icon(Icons.Filled.Add, "Open lobby", tint = Theme.text) }
                Spacer(Modifier.height(4.dp))
                Text(if (s.crew.isEmpty()) "Find riders" else "Lobby", color = Theme.secondary, fontSize = 11.sp)
            }
        }
    }
}

@Composable
fun RiderBubble(emoji: String, name: String, signal: Signal?, modifier: Modifier = Modifier) {
    Column(modifier.width(64.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(contentAlignment = Alignment.BottomEnd) {
            Box(
                Modifier.size(56.dp).clip(CircleShape).background(Theme.card)
                    .border(1.5.dp, if (signal == null) Theme.violet else Color.White.copy(alpha = 0.15f), CircleShape),
                contentAlignment = Alignment.Center,
            ) { Text(emoji, fontSize = 28.sp) }
            if (signal != null) {
                Box(
                    Modifier.offset(x = 2.dp, y = 2.dp).size(14.dp).clip(CircleShape).background(Color.Black).padding(2.dp)
                        .clip(CircleShape).background(when (signal) { Signal.GOOD -> Color(0xFF34C759); Signal.FAIR -> Color(0xFFFFCC00); Signal.POOR -> Color(0xFFFF3B30) })
                )
            }
        }
        Spacer(Modifier.height(4.dp))
        Text(name, color = Theme.text, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun Volumes(ride: Ride) {
    ride.version.intValue   // redraw on every change (these fields aren't Compose state)
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(Theme.card).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Label(Icons.Filled.RecordVoiceOver, "Rider volume")
        Slider(ride.voiceVolume, { ride.voiceVolume = it }, enabled = ride.session.active,
            colors = SliderDefaults.colors(thumbColor = Theme.text, activeTrackColor = Theme.violet))
        Label(Icons.Filled.MusicNote, "Music volume")
        Slider(ride.musicVolume, { ride.musicVolume = it }, enabled = ride.session.active,
            colors = SliderDefaults.colors(thumbColor = Theme.text, activeTrackColor = Theme.violet))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Label(Icons.Filled.Air, "Noise reduction")
                Text("Removes wind and road noise from your mic", color = Theme.secondary.copy(alpha = 0.8f), fontSize = 11.sp)
            }
            Switch(ride.noiseReduction, { ride.noiseReduction = it }, enabled = ride.session.active,
                colors = SwitchDefaults.colors(checkedTrackColor = Theme.violet))
        }
    }
}

@Composable
private fun Label(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = Theme.secondary, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(6.dp))
        Text(text, color = Theme.secondary, fontSize = 15.sp)
    }
}

@Composable
private fun StartButton(onStart: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(Theme.gradient).clickable(onClick = onStart)
            .padding(horizontal = 24.dp, vertical = 18.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Filled.PowerSettingsNew, null, tint = Color.White, modifier = Modifier.size(32.dp))
        Spacer(Modifier.width(14.dp))
        Column {
            Text("Start", color = Color.White, fontSize = 22.sp, fontWeight = FontWeight.Bold)
            Text("Mic, voice, connection and music", color = Color.White.copy(alpha = 0.85f), fontSize = 13.sp)
        }
    }
}

@Composable
private fun MuteButton(ride: Ride) {
    ride.version.intValue   // redraw on every change (these fields aren't Compose state)
    val muted = ride.muted
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp))
            .background(if (muted) androidx.compose.ui.graphics.SolidColor(Theme.muted) else Theme.gradient)
            .clickable { ride.muted = !muted }.padding(horizontal = 24.dp, vertical = 18.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(if (muted) Icons.Filled.MicOff else Icons.Filled.Mic, null, tint = Color.White, modifier = Modifier.size(32.dp))
        Spacer(Modifier.width(14.dp))
        Column {
            Text(if (muted) "Unmute mic" else "Mute mic", color = Color.White, fontSize = 22.sp, fontWeight = FontWeight.Bold)
            Text(if (muted) "Your riders can't hear you" else "Your riders can hear you",
                color = Color.White.copy(alpha = 0.85f), fontSize = 13.sp)
        }
    }
}

fun time(t: Double): String {
    val s = maxOf(0, t.toInt())
    return "%d:%02d".format(s / 60, s % 60)
}
