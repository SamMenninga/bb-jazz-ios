import AVFoundation
import Network
import SwiftUI
import WebKit

// B♭ for iPhone: a YouTube Music jazz player, and the YouTube Music source for the B♭ board.
// The player is Web/index.html, shown full screen in a web view; songs play through YouTube's
// own embedded player (audio tracks only: the album cover shows, never a video).
// The app adds what a web page can't do by itself:
//   - "net": fetches YouTube Music search / up-next results for its own page
//   - a small server on port 8080: the board's website (on the Chromebook, PC...) reaches this
//     phone through the hotspot and asks it for the same search / up-next results
//   - keeps the screen awake while the app is open, so the board keeps its connection to it

/// Fetches one YouTube Music endpoint ("search" or "next") with the page's JSON request body.
enum YouTubeMusic {
    static func fetch(endpoint: String, body: Data, done: @escaping @Sendable (Data?, String?) -> Void) {
        guard ["search", "next"].contains(endpoint),
              let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            done(nil, "bad request")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                done(nil, error.localizedDescription)
            } else if status == 200, let data {
                done(data, nil)
            } else {
                done(nil, "HTTP \(status)")
            }
        }.resume()
    }
}

/// The server the board's website talks to: POST /ytm/search, POST /ytm/next, GET /ping.
final class PhoneServer {
    static let shared = PhoneServer()
    var onRequest: (() -> Void)?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "bflat.server")

    func start() {
        stop()
        guard let listener = try? NWListener(using: .tcp, on: 8080) else { return }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.queue.asyncAfter(deadline: .now() + 2) { DispatchQueue.main.async { self?.start() } }
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, finished, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Request(buffer) {
                self.handle(request, connection)
            } else if finished || error != nil || buffer.count > 256 * 1024 {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func handle(_ request: Request, _ connection: NWConnection) {
        if request.method == "OPTIONS" {
            send(connection, status: "204 No Content", body: Data())
            return
        }
        if request.method == "GET", request.path == "/ping" {
            send(connection, status: "200 OK", body: Data("{\"ok\":true}".utf8))
            return
        }
        guard request.method == "POST", request.path.hasPrefix("/ytm/") else {
            send(connection, status: "404 Not Found", body: Data("{\"error\":\"NOT_FOUND\"}".utf8))
            return
        }
        DispatchQueue.main.async { self.onRequest?() }
        let endpoint = String(request.path.dropFirst("/ytm/".count))
        YouTubeMusic.fetch(endpoint: endpoint, body: request.body) { [weak self] data, error in
            guard let self else { return }
            if let data {
                self.send(connection, status: "200 OK", body: data)
            } else {
                let text = (error ?? "failed").replacingOccurrences(of: "\"", with: "'")
                self.send(connection, status: "502 Bad Gateway", body: Data("{\"error\":\"\(text)\"}".utf8))
            }
        }
    }

    private func send(_ connection: NWConnection, status: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\n" +
            "Content-Type: application/json\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Access-Control-Allow-Origin: *\r\n" +
            "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n" +
            "Access-Control-Allow-Headers: *\r\n" +
            "Access-Control-Allow-Private-Network: true\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// A complete HTTP request (headers plus Content-Length bytes of body), or nil if more is needed.
    struct Request {
        let method: String
        let path: String
        let body: Data

        init?(_ data: Data) {
            guard let end = data.range(of: Data("\r\n\r\n".utf8)),
                  let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
            let lines = head.components(separatedBy: "\r\n")
            let parts = lines.first?.split(separator: " ") ?? []
            guard parts.count >= 2 else { return nil }
            var length = 0
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1)
                if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                    length = Int(pair[1].trimmingCharacters(in: .whitespaces)) ?? 0
                }
            }
            let bodyStart = end.upperBound
            guard data.count - bodyStart >= length else { return nil }
            method = String(parts[0])
            path = String(parts[1].split(separator: "?").first ?? "")
            body = data.subdata(in: bodyStart..<(bodyStart + length))
        }
    }
}

@main
struct BbJazzApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    var body: some Scene {
        WindowGroup {
            PlayerView()
                .ignoresSafeArea()
                .background(Color.black)
                .preferredColorScheme(.dark)
        }
        .onChange(of: phase) { now in
            if now == .active {
                // The board needs this phone reachable: keep the app awake and the server up.
                UIApplication.shared.isIdleTimerDisabled = true
                PhoneServer.shared.start()
            }
        }
    }
}

struct PlayerView: UIViewRepresentable {
    func makeCoordinator() -> Bridge { Bridge() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // Lets the next song in the queue start on its own. Nothing plays until a song is tapped:
        // the page never starts playback by itself.
        config.mediaTypesRequiringUserActionForPlayback = []
        let content = config.userContentController
        content.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "net")
        content.add(context.coordinator, name: "state")

        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator

        if let file = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web")
            ?? Bundle.main.url(forResource: "index", withExtension: "html"),
           let html = try? String(contentsOf: file, encoding: .utf8) {
            // A real https origin: YouTube's embedded player refuses to play without one.
            web.loadHTMLString(html, baseURL: URL(string: "https://bbjazz.app/"))
        }
        PhoneServer.shared.onRequest = { [weak web] in
            web?.evaluateJavaScript("window.bbBoard && window.bbBoard()", completionHandler: nil)
        }
        UIApplication.shared.isIdleTimerDisabled = true
        PhoneServer.shared.start()
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKScriptMessageHandler, WKNavigationDelegate {
    // "net": POST the page's request to YouTube Music and hand back the response text.
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let info = message.body as? [String: Any],
              let address = info["url"] as? String,
              let url = URL(string: address),
              url.scheme == "https", url.host == "music.youtube.com",
              let body = info["body"] as? String else {
            replyHandler(nil, "bad request")
            return
        }
        let endpoint = url.lastPathComponent
        YouTubeMusic.fetch(endpoint: endpoint, body: Data(body.utf8)) { @Sendable data, error in
            let text = data.flatMap { String(data: $0, encoding: .utf8) }
            DispatchQueue.main.async {
                if let text {
                    replyHandler(text, nil)
                } else {
                    replyHandler(nil, error ?? "failed")
                }
            }
        }
    }

    // "state": make sure audio is active once something plays.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "state", let info = message.body as? [String: Any] else { return }
        if (info["playing"] as? Bool) == true { try? AVAudioSession.sharedInstance().setActive(true) }
    }

    // Links the user taps (e.g. "Watch on YouTube") open outside the app.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated,
           navigationAction.targetFrame?.isMainFrame != false,
           let url = navigationAction.request.url, url.host != "bbjazz.app" {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}
