import SwiftUI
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
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        @Bindable var model = model
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 16) {
                header
                nowPlaying
                Spacer(minLength: 0)
                volumes
                muteButton
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .foregroundStyle(Theme.text)
        .tint(Theme.violet)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSongs) { SongsSheet().environment(model) }
        .alert("Your rider name", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { model.rename(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear {
            model.start()
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
        }
        .onChange(of: phase) { _, p in if p == .active { model.becameActive() } }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 10) {
            Image("Logo").resizable().scaledToFit().frame(width: 40, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.online ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Color.gray.opacity(0.5)))
                        .frame(width: 9, height: 9)
                    Text(statusText).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                if model.micDenied {
                    Text("Microphone is off. Allow it in Settings.")
                        .font(.caption).foregroundStyle(Theme.violetLight)
                }
            }
            Spacer()
            Button {
                newName = model.riderName
                renaming = true
            } label: {
                Image(systemName: "person.crop.circle").font(.title2)
            }
            .accessibilityLabel("Your rider name: \(model.riderName)")
        }
    }

    private var statusText: String {
        if model.online { return "Riding with \(model.peerName ?? "rider") · Online" }
        if model.connected { return "Connecting…" }
        return "Looking for a rider…"
    }

    private var nowPlaying: some View {
        VStack(spacing: 12) {
            if model.isYouTube {
                // The YouTube player has to stay visible while it plays.
                YouTubeView(player: model.youtube)
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .allowsHitTesting(false)
            } else {
                Image("Logo").resizable().scaledToFit().frame(maxHeight: 150)
                    .accessibilityHidden(true)
            }

            Text(model.title ?? (model.songs.isEmpty ? "Add a YouTube song to start" : "Nothing playing"))
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if model.duration > 0 {
                VStack(spacing: 4) {
                    ProgressBar(value: model.position / model.duration)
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

            HStack(spacing: 44) {
                Button(action: model.previous) { Image(systemName: "backward.fill") }
                    .accessibilityLabel("Previous")
                Button(action: model.togglePlay) {
                    Image(systemName: model.state.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(Theme.gradient)
                }
                .accessibilityLabel(model.state.playing ? "Pause" : "Play")
                Button(action: model.next) { Image(systemName: "forward.fill") }
                    .accessibilityLabel("Next")
            }
            .font(.system(size: 28))
            .foregroundStyle(Theme.text)
            .disabled(model.songs.isEmpty && model.state.track == nil)

            Button { showSongs = true } label: {
                Label("Songs", systemImage: "music.note.list")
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
                Label("YouTube volume: use the phone's volume buttons", systemImage: "speaker.wave.2")
                    .font(.footnote).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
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

/// Add YouTube / YouTube Music links or audio files, pick a song, swipe to remove.
private struct SongsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var adding = false
    @State private var importing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Paste a YouTube Music link", text: $link)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(add)
                        PasteButton(payloadType: String.self) { items in
                            Task { @MainActor in link = items.first ?? ""; add() }
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.capsule)
                    }
                    Button(adding ? "Adding…" : "Add song", action: add)
                        .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || adding)
                } header: {
                    Text("Add from YouTube Music")
                } footer: {
                    Text("In YouTube Music, tap Share › Copy link, then paste it here. Songs stream over the internet on both phones.")
                }

                Section {
                    ForEach(model.songs) { song in
                        Button {
                            model.play(song.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: song.videoID != nil ? "play.rectangle.fill" : "music.note")
                                    .foregroundStyle(Theme.violet)
                                Text(song.title).lineLimit(2).foregroundStyle(Theme.text)
                                Spacer()
                                if model.state.track == song.id {
                                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(Theme.violetLight)
                                }
                            }
                        }
                    }
                    .onDelete { offsets in offsets.map { model.songs[$0] }.forEach(model.remove) }
                } header: {
                    Text("Songs")
                } footer: {
                    if model.songs.isEmpty { Text("No songs yet.") }
                }

                Section {
                    Button { importing = true } label: {
                        Label("Add audio files from this iPhone (offline)", systemImage: "folder")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.importFiles(urls) }
            }
        }
        .tint(Theme.violet)
        .preferredColorScheme(.dark)
    }

    private func add() {
        let text = link
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, !adding else { return }
        adding = true
        Task {
            if await model.addYouTube(text) { link = "" }
            adding = false
        }
    }
}

private struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Theme.gradient)
                    .frame(width: geo.size.width * min(max(value.isFinite ? value : 0, 0), 1))
            }
        }
        .frame(height: 6)
    }
}
