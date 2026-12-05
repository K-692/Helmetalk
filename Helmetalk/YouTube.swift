import SwiftUI
import WebKit

/// A song in the playlist. YouTube songs have ids like "yt:dQw4w9WgXcQ";
/// songs on the phone use their file name.
struct Song: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artist: String?

    var videoID: String? { Song.videoID(id) }
    static func videoID(_ id: String) -> String? { id.hasPrefix("yt:") ? String(id.dropFirst(3)) : nil }
}

enum YouTubeLink {
    /// Accepts youtube.com, music.youtube.com, youtu.be, shorts/embed links, or a bare video id.
    static func videoID(from text: String) -> String? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isID(s) { return s }
        guard let url = URLComponents(string: s.contains("://") ? s : "https://" + s),
              let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            return parts.first.flatMap { isID($0) ? $0 : nil }
        }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") || host.hasSuffix("youtube-nocookie.com") else { return nil }
        if let v = url.queryItems?.first(where: { $0.name == "v" })?.value, isID(v) { return v }
        if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]), isID(parts[1]) { return parts[1] }
        return nil
    }

    static func isID(_ s: String) -> Bool {
        s.count == 11 && s.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }

    /// Title through YouTube's public oEmbed endpoint (no API key needed).
    static func title(for id: String) async -> String? {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [.init(name: "format", value: "json"),
                        .init(name: "url", value: "https://www.youtube.com/watch?v=\(id)")]
        guard let url = c.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return info["title"] as? String
    }
}

struct SearchResult: Identifiable, Hashable {
    let id: String          // video id
    let title: String
    let channel: String
    let thumbnail: URL?
    var song: Song { Song(id: "yt:" + id, title: title, artist: channel) }
}

/// Song search through the official YouTube Data API v3 (needs an API key, set at build time).
enum YouTubeSearch {
    enum Failure: LocalizedError {
        case noKey, quota, network, api(String)
        var errorDescription: String? {
            switch self {
            case .noKey: return "Search needs a YouTube API key. Run the installer with --youtube-key."
            case .quota: return "Today's YouTube search limit is used up. It resets at midnight Pacific time."
            case .network: return "No internet connection."
            case .api(let m): return m
            }
        }
    }

    static var apiKey: String? {
        guard let k = Bundle.main.object(forInfoDictionaryKey: "YouTubeAPIKey") as? String,
              !k.isEmpty, !k.hasPrefix("$(") else { return nil }
        return k
    }

    static func search(_ query: String) async throws -> [SearchResult] {
        guard let key = apiKey else { throw Failure.noKey }
        var c = URLComponents(string: "https://www.googleapis.com/youtube/v3/search")!
        c.queryItems = [
            .init(name: "part", value: "snippet"),
            .init(name: "type", value: "video"),
            .init(name: "videoEmbeddable", value: "true"),   // only songs that can play in the app
            .init(name: "videoCategoryId", value: "10"),     // Music
            .init(name: "maxResults", value: "25"),
            .init(name: "q", value: query),
            .init(name: "key", value: key),
        ]
        var request = URLRequest(url: c.url!)
        request.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { throw Failure.network }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let err = json["error"] as? [String: Any]
            let reasons = (err?["errors"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
            if reasons.contains(where: { $0.contains("quota") || $0.contains("RateLimit") }) { throw Failure.quota }
            throw Failure.api("YouTube search failed: \(err?["message"] as? String ?? "HTTP \(status)")")
        }
        let items = json["items"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard let id = (item["id"] as? [String: Any])?["videoId"] as? String, YouTubeLink.isID(id),
                  let snippet = item["snippet"] as? [String: Any] else { return nil }
            let thumbs = snippet["thumbnails"] as? [String: Any]
            let thumb = ((thumbs?["medium"] ?? thumbs?["default"]) as? [String: Any])?["url"] as? String
            return SearchResult(id: id,
                                title: unescape(snippet["title"] as? String ?? "Untitled"),
                                channel: unescape(snippet["channelTitle"] as? String ?? ""),
                                thumbnail: thumb.flatMap(URL.init(string:)))
        }
    }

    /// The API returns HTML-escaped titles.
    private static func unescape(_ s: String) -> String {
        [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&lt;", "<"), ("&gt;", ">")]
            .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}

/// The official YouTube IFrame player in a WKWebView, driven from Swift.
/// The player stays visible while it plays, as YouTube's terms require.
@MainActor
final class YouTubePlayer: NSObject, WKScriptMessageHandler {
    enum Event {
        case playing(duration: Double)
        case buffering
        case paused
        case ended
        case error(Int)
    }

    let webView: WKWebView
    var onEvent: ((Event) -> Void)?
    private(set) var videoID: String?
    private var ready = false
    private var pending: [String] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        super.init()
        config.userContentController.add(WeakHandler(self), name: "yt")
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        // All control goes through the app's buttons so both phones hear about it.
        webView.isUserInteractionEnabled = false
        // YouTube asks embedded players in apps to identify the app through the page origin.
        let origin = "https://" + (Bundle.main.bundleIdentifier ?? "helmetalk").lowercased()
        webView.loadHTMLString(Self.page(origin: origin), baseURL: URL(string: origin))
    }

    func load(_ id: String, at seconds: Double, play: Bool) {
        guard YouTubeLink.isID(id) else { return }
        videoID = id
        run("ht_load('\(id)', \(num(seconds)), \(play))")
    }
    func play() { run("ht_play()") }
    func pause() { run("ht_pause()") }
    func seek(_ seconds: Double) { run("ht_seek(\(num(seconds)))") }

    /// Current playback position, and the local clock time it was read at.
    func currentTime(_ done: @escaping (Double, Double) -> Void) {
        guard ready else { return }
        let t0 = Clock.now()
        webView.evaluateJavaScript("ht_time()") { result, _ in
            let t1 = Clock.now()
            if let t = result as? Double, t >= 0 { done(t, (t0 + t1) / 2) }
        }
    }

    private func num(_ x: Double) -> String { String(format: "%.3f", x.isFinite ? max(0, x) : 0) }

    private func run(_ js: String) {
        if ready { webView.evaluateJavaScript(js) } else { pending.append(js) }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let e = body["e"] as? String else { return }
        switch e {
        case "ready":
            ready = true
            pending.forEach { webView.evaluateJavaScript($0) }
            pending.removeAll()
        case "state":
            switch body["s"] as? Int {
            case 1: onEvent?(.playing(duration: body["d"] as? Double ?? 0))
            case 2: onEvent?(.paused)
            case 3: onEvent?(.buffering)
            case 0: onEvent?(.ended)
            default: break
            }
        case "error":
            onEvent?(.error(body["c"] as? Int ?? 0))
        default:
            break
        }
    }

    private static func page(origin: String) -> String {
        """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#p{width:100%;height:100%}</style>
        </head><body><div id="p"></div>
        <script>
        var player, ready = false;
        function send(m){ window.webkit.messageHandlers.yt.postMessage(m); }
        function onYouTubeIframeAPIReady(){
          player = new YT.Player('p', { width:'100%', height:'100%',
            playerVars:{ playsinline:1, controls:0, disablekb:1, fs:0, rel:0, iv_load_policy:3, origin:'\(origin)' },
            events:{
              onReady:function(){ ready = true; send({e:'ready'}); },
              onStateChange:function(ev){ send({e:'state', s:ev.data, d:player.getDuration()}); },
              onError:function(ev){ send({e:'error', c:ev.data}); }
            }});
        }
        function ht_load(id, t, play){ if (play) player.loadVideoById({videoId:id, startSeconds:t}); else player.cueVideoById({videoId:id, startSeconds:t}); }
        function ht_play(){ player.playVideo(); }
        function ht_pause(){ player.pauseVideo(); }
        function ht_seek(t){ player.seekTo(t, true); }
        function ht_time(){ return (player && player.getCurrentTime) ? player.getCurrentTime() : -1; }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
        </body></html>
        """
    }
}

/// Avoids the retain cycle between WKUserContentController and its handler.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

struct YouTubeView: UIViewRepresentable {
    let player: YouTubePlayer
    func makeUIView(context: Context) -> WKWebView { player.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
