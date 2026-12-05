import SwiftUI
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

/// Colours taken from the app logo: black, white/lavender and a violet gradient.
enum Theme {
    static let background = Color.black
    static let card = Color(red: 0.08, green: 0.07, blue: 0.10)
    static let text = Color(red: 0.95, green: 0.93, blue: 0.98)        // #F2EEFB
    static let secondary = Color(red: 0.70, green: 0.65, blue: 0.80)
    static let violet = Color(red: 0.56, green: 0.39, blue: 0.95)      // #8E63F2
    static let violetDeep = Color(red: 0.36, green: 0.24, blue: 0.80)  // #5D3ECD
    static let violetLight = Color(red: 0.78, green: 0.49, blue: 0.98) // #C77DFA
    static let muted = Color(red: 0.86, green: 0.26, blue: 0.38)
    static let gradient = LinearGradient(colors: [violetDeep, violet, violetLight],
                                         startPoint: .leading, endPoint: .trailing)
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var showSongs = false
    @State private var editingProfile = false
    @State private var confirmStop = false

    var body: some View {
        @Bindable var model = model
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 16) {
                header
                nowPlaying
                    .disabled(!model.active).opacity(model.active ? 1 : 0.45)
                Spacer(minLength: 0)
                volumes
                    .disabled(!model.active).opacity(model.active ? 1 : 0.45)
                if model.active { muteButton } else { startButton }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .foregroundStyle(Theme.text)
        .tint(Theme.violet)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSongs) { SongsSheet().environment(model) }
        .sheet(isPresented: $editingProfile) { ProfileSheet().environment(model) }
        .onAppear { model.start() }
        .confirmationDialog("Stop Helmetalk?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { model.stopRide() }
        } message: {
            Text("Voice, music and the connection to your rider will end.")
        }
        .onChange(of: phase) { _, p in if p == .active { model.becameActive() } }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 10) {
            Image("Logo").resizable().scaledToFit().frame(width: 40, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                if model.active && model.online {
                    // Connected: "you 🔁 your rider"
                    HStack(spacing: 6) {
                        Text(model.riderEmoji).font(.title2)
                        Text("🔁").font(.subheadline)
                        Text(model.peerEmoji ?? "🙂").font(.title2)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Connected with \(model.peerName ?? "rider")")
                    Text(model.peerName ?? "Rider").font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        Circle().fill(Color.gray.opacity(0.5)).frame(width: 9, height: 9)
                        Text(statusText).font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                }
                if model.micDenied {
                    Text("Microphone is off. Allow it in Settings.")
                        .font(.caption).foregroundStyle(Theme.violetLight)
                }
            }
            Spacer()
            if model.active {
                Button { confirmStop = true } label: {
                    Label("Stop", systemImage: "power")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Theme.muted.opacity(0.25), in: Capsule())
                        .foregroundStyle(Theme.muted)
                }
                .accessibilityLabel("Stop Helmetalk")
            }
            Button { editingProfile = true } label: {
                Text(model.riderEmoji).font(.title2)
                    .frame(width: 40, height: 40)
                    .background(Theme.violet.opacity(0.2), in: Circle())
            }
            .accessibilityLabel("Your profile: \(model.riderName)")
        }
    }

    private var statusText: String {
        if !model.active { return "Stopped" }
        if model.connected { return "Connecting…" }
        return "Searching…"
    }

    private var nowPlaying: some View {
        VStack(spacing: 12) {
            if model.isYouTube {
                // Kept small: YouTube only plays while its player is on screen.
                YouTubeView(player: model.youtube)
                    .frame(width: 128, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                Image("Logo").resizable().scaledToFit().frame(maxHeight: 110)
                    .accessibilityHidden(true)
            }

            Text(model.title ?? (model.songs.isEmpty ? "Tap Search & queue to find a song" : "Nothing playing"))
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if model.duration > 0 {
                VStack(spacing: 4) {
                    ProgressBar(value: model.position / model.duration) { f in
                        model.seek(to: f * model.duration)
                    }
                    HStack {
                        Text(time(model.position))
                        Spacer()
                        Text(time(model.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.secondary)
                }
            }

            if let notice = model.notice {
                Text(notice).font(.footnote).foregroundStyle(Theme.violetLight).multilineTextAlignment(.center)
            }

            HStack(spacing: 26) {
                Button(action: model.previous) { Image(systemName: "backward.fill") }
                    .accessibilityLabel("Previous")
                Button { model.skip(by: -10) } label: { Image(systemName: "gobackward.10") }
                    .accessibilityLabel("Back 10 seconds")
                Button(action: model.togglePlay) {
                    Image(systemName: model.state.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(Theme.gradient)
                }
                .accessibilityLabel(model.state.playing ? "Pause" : "Play")
                Button { model.skip(by: 10) } label: { Image(systemName: "goforward.10") }
                    .accessibilityLabel("Forward 10 seconds")
                Button(action: model.next) { Image(systemName: "forward.fill") }
                    .accessibilityLabel("Next")
            }
            .font(.system(size: 28))
            .foregroundStyle(Theme.text)
            .disabled(model.songs.isEmpty && model.state.track == nil)

            if let next = model.queue.first {
                Text("Up next: \(next.title)")
                    .font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
            }

            Button { showSongs = true } label: {
                Label("Search & queue", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Theme.violet.opacity(0.18), in: Capsule())
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private var volumes: some View {
        @Bindable var model = model
        return VStack(spacing: 14) {
            slider("Rider volume", icon: "person.wave.2.fill", value: $model.voiceVolume)
            if model.isYouTube {
                // iOS doesn't let apps set YouTube's own volume, so this is the phone's media volume.
                VStack(alignment: .leading, spacing: 4) {
                    Label("Music volume", systemImage: "music.note").font(.subheadline).foregroundStyle(Theme.secondary)
                    SystemVolumeSlider().frame(height: 34)
                }
            } else {
                slider("Music volume", icon: "music.note", value: $model.musicVolume)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private func slider(_ title: String, icon: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.subheadline).foregroundStyle(Theme.secondary)
            Slider(value: value, in: 0...1)
        }
    }

    private var startButton: some View {
        Button { model.startRide() } label: {
            HStack(spacing: 14) {
                Image(systemName: "power").font(.system(size: 30, weight: .bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start").font(.title3.bold())
                    Text("Turns on voice, connection and music").font(.footnote).opacity(0.85)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: 80)
            .foregroundStyle(.white)
            .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start Helmetalk")
    }

    private var muteButton: some View {
        Button { model.muted.toggle() } label: {
            HStack(spacing: 14) {
                Image(systemName: model.muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 30, weight: .bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.muted ? "Unmute mic" : "Mute mic").font(.title3.bold())
                    Text(model.muted ? "Your rider can't hear you" : "Your rider can hear you")
                        .font(.footnote).opacity(0.85)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: 80)
            .foregroundStyle(.white)
            .background {
                RoundedRectangle(cornerRadius: 22)
                    .fill(model.muted ? AnyShapeStyle(Theme.muted) : AnyShapeStyle(Theme.gradient))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.muted ? "Microphone muted. Tap to unmute." : "Microphone on. Tap to mute.")
    }

    private func time(_ s: Double) -> String {
        let t = Int(max(0, s))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Search YouTube, play now / play next / add to queue, edit the shared queue.
private struct SongsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searching = false
    @State private var searchError: String?
    @State private var toast: String?
    @State private var importing = false

    private var showingResults: Bool { !query.isEmpty && (searching || searchError != nil || !results.isEmpty) }

    var body: some View {
        NavigationStack {
            List {
                if showingResults { resultsSection } else { queueSection; songsSection; localSection; offlineSection }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Music")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search songs, artists")
            .onSubmit(of: .search) { Task { await runSearch() } }
            .onChange(of: query) { _, q in if q.isEmpty { results = []; searchError = nil } }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { if !showingResults && !model.queue.isEmpty { EditButton() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast).font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.violet, in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.importFiles(urls) }
            }
        }
        .tint(Theme.violet)
        .preferredColorScheme(.dark)
    }

    // MARK: Sections

    private var resultsSection: some View {
        Section {
            if searching {
                HStack { ProgressView(); Text("Searching…").foregroundStyle(Theme.secondary) }
            } else if let searchError {
                Text(searchError).foregroundStyle(Theme.violetLight)
            }
            ForEach(results) { r in
                SongRow(title: r.title, subtitle: r.channel, thumbnail: r.thumbnail,
                        playing: model.state.track == r.song.id) {
                    model.playNow(r.song); dismiss()
                } actions: { songMenu(r.song) }
            }
        } header: { Text("Results") }
    }

    private var queueSection: some View {
        Section {
            if let title = model.title {
                SongRow(title: title, subtitle: "Now playing", thumbnail: nil, playing: true) {} actions: { EmptyView() }
            }
            ForEach(model.queue) { song in
                SongRow(title: song.title, subtitle: song.artist, thumbnail: nil, playing: false) {
                    model.playNow(song); dismiss()
                } actions: { EmptyView() }
            }
            .onDelete(perform: model.removeFromQueue)
            .onMove(perform: model.moveInQueue)
        } header: {
            Text("Up next")
        } footer: {
            if model.queue.isEmpty { Text("Search above, then tap ⋯ › Add to queue. Both riders share this queue.") }
        }
    }

    private var songsSection: some View {
        Section {
            ForEach(model.state.recent) { song in
                SongRow(title: song.title, subtitle: song.artist,
                        thumbnail: nil, playing: model.state.track == song.id) {
                    model.playNow(song); dismiss()
                } actions: { songMenu(song) }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { model.remove(song) } label: { Label("Remove", systemImage: "trash") }
                }
            }
        } header: {
            Text("Recently played")
        } footer: {
            Text(model.state.recent.isEmpty ? "Songs you play or queue appear here."
                 : "Shared with your rider. Swipe left to remove a song for both of you.")
        }
    }

    private var localSongs: [Song] { model.songs.filter { $0.videoID == nil } }

    @ViewBuilder private var localSection: some View {
        if !localSongs.isEmpty {
            Section {
                ForEach(localSongs) { song in
                    SongRow(title: song.title, subtitle: "On this iPhone", thumbnail: nil,
                            playing: model.state.track == song.id) {
                        model.playNow(song); dismiss()
                    } actions: { songMenu(song) }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { model.remove(song) } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            } header: { Text("Audio files") }
        }
    }

    private var offlineSection: some View {
        Section {
            Button { importing = true } label: {
                Label("Add audio files from this iPhone", systemImage: "folder")
            }
        } footer: {
            Text("Audio files keep playing when Helmetalk is in the background, for example while you navigate. YouTube songs only play while Helmetalk is on screen.")
        }
    }

    @ViewBuilder private func songMenu(_ song: Song) -> some View {
        Menu {
            Button { model.playNow(song); dismiss() } label: { Label("Play now", systemImage: "play.fill") }
            Button { model.playNext(song); show("Playing next") } label: { Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { model.addToQueue(song); show("Added to queue") } label: { Label("Add to queue", systemImage: "text.badge.plus") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Theme.violet)
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.borderless)
    }

    // MARK: Actions

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searching = true; searchError = nil; results = []
        defer { searching = false }
        // A pasted link still works.
        if q.contains("/"), let id = YouTubeLink.videoID(from: q) {
            let title = await YouTubeLink.title(for: id) ?? "YouTube song"
            results = [SearchResult(id: id, title: title, channel: "", thumbnail: nil)]
            return
        }
        do {
            results = try await YouTubeSearch.search(q)
            if results.isEmpty { searchError = "No songs found." }
        } catch {
            searchError = error.localizedDescription
        }
    }

    private func show(_ text: String) {
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { toast = nil } }
    }
}

private struct SongRow<Actions: View>: View {
    let title: String
    let subtitle: String?
    let thumbnail: URL?
    let playing: Bool
    let onTap: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    AsyncImage(url: thumbnail) { $0.resizable().scaledToFill() } placeholder: { Theme.card }
                } else {
                    Image(systemName: playing ? "speaker.wave.2.fill" : "music.note")
                        .foregroundStyle(Theme.violet)
                }
            }
            .frame(width: thumbnail == nil ? 28 : 64, height: thumbnail == nil ? 28 : 36)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2).foregroundStyle(playing ? Theme.violetLight : Theme.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            actions()
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

/// The system volume slider (the only supported way to change media volume from an app).
private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.tintColor = UIColor(Theme.violet)
        return view
    }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

/// Drag or tap to jump; the jump is sent once, when the finger lifts.
private struct ProgressBar: View {
    let value: Double
    var onSeek: (Double) -> Void = { _ in }
    @State private var dragging: Double?

    var body: some View {
        GeometryReader { geo in
            let shown = dragging ?? min(max(value.isFinite ? value : 0, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 6)
                Capsule().fill(Theme.gradient).frame(width: geo.size.width * shown, height: 6)
                Circle().fill(Theme.text).frame(width: 14, height: 14)
                    .offset(x: geo.size.width * shown - 7)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in dragging = min(max(g.location.x / max(geo.size.width, 1), 0), 1) }
                .onEnded { _ in
                    if let f = dragging { onSeek(f) }
                    dragging = nil
                })
        }
        .frame(height: 24)
        .accessibilityLabel("Song position")
    }
}

/// Name and emoji picture. The emoji shows on the other rider's phone too.
private struct ProfileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var custom = ""

    private static let emojis = ["🏍️", "🛵", "🏁", "🔥", "⚡️", "🚀", "😎", "🤠", "🥷", "🦁", "🐯", "🐺",
                                 "🦅", "🐉", "🦊", "🐼", "👑", "💜", "🌙", "⭐️", "🎧", "🎸", "🤘", "👻",
                                 "😀", "😇", "🥳", "🤖", "👽", "💀", "🌈", "🍕"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        Text(model.riderEmoji).font(.system(size: 64))
                        Spacer()
                    }
                }
                Section("Name") {
                    TextField("Rider name", text: $name)
                        .onSubmit { model.rename(name) }
                }
                Section("Picture") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 10) {
                        ForEach(Self.emojis, id: \.self) { e in
                            Button { model.setEmoji(e) } label: {
                                Text(e).font(.title2)
                                    .frame(width: 36, height: 36)
                                    .background(model.riderEmoji == e ? Theme.violet.opacity(0.35) : .clear,
                                                in: Circle())
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    TextField("Or type any emoji", text: $custom)
                        .onChange(of: custom) { _, v in
                            if let c = v.last, c.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x238C }) {
                                model.setEmoji(String(c))
                            }
                            if !v.isEmpty { custom = "" }
                        }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.rename(name); dismiss() }
                }
            }
            .onAppear { name = model.riderName }
        }
        .tint(Theme.violet)
        .preferredColorScheme(.dark)
    }
}
