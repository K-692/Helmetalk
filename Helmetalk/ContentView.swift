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
    static let gradient = LinearGradient(colors: [violetDeep, violet, violetLight],
                                         startPoint: .leading, endPoint: .trailing)
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var importing = false
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        @Bindable var model = model
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 20) {
                header
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 130)
                    .accessibilityHidden(true)
                nowPlaying
                Spacer(minLength: 0)
                VStack(spacing: 18) {
                    slider("Rider volume", icon: "person.wave.2.fill", value: $model.voiceVolume)
                    slider("Music volume", icon: "music.note", value: $model.musicVolume)
                }
                .padding()
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
                muteButton
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .foregroundStyle(Theme.text)
        .tint(Theme.violet)
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importFiles(urls) }
        }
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
            Circle()
                .fill(model.online ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Color.gray.opacity(0.5)))
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusText).font(.headline).lineLimit(1)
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
                Label(model.riderName, systemImage: "person.crop.circle")
                    .font(.subheadline)
                    .lineLimit(1)
            }
        }
    }

    private var statusText: String {
        if model.online { return "Riding with \(model.peerName ?? "rider") · Online" }
        if model.connected { return "Connecting…" }
        return "Looking for a rider…"
    }

    private var nowPlaying: some View {
        VStack(spacing: 14) {
            Text(model.title ?? (model.tracks.isEmpty ? "No songs yet" : "Nothing playing"))
                .font(.title2.bold())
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
                Text(notice).font(.footnote).foregroundStyle(Theme.violetLight)
            }

            HStack(spacing: 44) {
                Button(action: model.previous) { Image(systemName: "backward.fill") }
                Button(action: model.togglePlay) {
                    Image(systemName: model.state.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(Theme.gradient)
                }
                Button(action: model.next) { Image(systemName: "forward.fill") }
            }
            .font(.system(size: 30))
            .foregroundStyle(Theme.text)
            .disabled(model.tracks.isEmpty && model.state.track == nil)

            HStack(spacing: 24) {
                Menu {
                    ForEach(model.tracks, id: \.self) { t in
                        Button((t as NSString).deletingPathExtension) { model.play(t) }
                    }
                } label: {
                    Label("Songs", systemImage: "music.note.list")
                }
                .disabled(model.tracks.isEmpty)
                Button { importing = true } label: { Label("Add songs", systemImage: "plus") }
            }
            .font(.subheadline)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private func slider(_ title: String, icon: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.subheadline).foregroundStyle(Theme.secondary)
            Slider(value: value, in: 0...1)
        }
    }

    private var muteButton: some View {
        Button { model.muted.toggle() } label: {
            Label(model.muted ? "Mic muted" : "Mic live",
                  systemImage: model.muted ? "mic.slash.fill" : "mic.fill")
                .font(.title2.bold())
                .frame(maxWidth: .infinity, minHeight: 84)
                .foregroundStyle(model.muted ? Theme.text : .white)
                .background {
                    RoundedRectangle(cornerRadius: 24)
                        .fill(model.muted ? AnyShapeStyle(Theme.card) : AnyShapeStyle(Theme.gradient))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 24).stroke(Theme.violet, lineWidth: model.muted ? 2 : 0)
                }
        }
        .buttonStyle(.plain)
    }

    private func time(_ s: Double) -> String {
        let t = Int(max(0, s))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

private struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Theme.gradient)
                    .frame(width: geo.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 6)
    }
}
