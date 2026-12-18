import Network
import SwiftUI
import WebKit

// Bump this with every code change so the phone's own screen proves a reload actually took.
let appBuildVersion = "6"

// B♭ for iPhone: the YouTube Music source for the B♭ board.
// The board's website asks this phone (over the hotspot) for YouTube Music search and up-next
// results on port 8080; the app fetches them and sends them back. The screen (Web/index.html)
// only shows whether the server is up and how much data it has moved.
// The screen stays awake while the app is open, because iOS pauses apps in the background.

/// Fetches one YouTube Music endpoint ("search" or "next") with the board's JSON request body.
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

    /// Player-API client variants to try, in order. Mobile clients are tried first because they
    /// are far less likely to return signature-ciphered (undecryptable without a JS engine) URLs
    /// than the WEB client.
    private static let clients: [(name: String, version: String, userAgent: String)] = [
        ("IOS", "19.45.4", "com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X;)"),
        ("ANDROID", "19.44.38", "com.google.android.youtube/19.44.38 (Linux; U; Android 14) gzip"),
        ("WEB", "2.20240000.00.00", "Mozilla/5.0"),
    ]

    /// Fetches the audio stream for a video ID and streams it, trying each client in turn
    /// until one yields a directly-fetchable (non-ciphered) audio-only format.
    static func streamAudio(videoId: String, sendChunk: @escaping @Sendable (Data) -> Void, done: @escaping @Sendable (String?) -> Void) {
        tryClient(0, videoId: videoId, sendChunk: sendChunk, done: done)
    }

    /// Fetches audio from the PC's yt-dlp relay (tunneled with ngrok) and streams it back.
    /// This is the real path now: YouTube no longer exposes a plain audio URL to any
    /// client (see streamAudio above), so the PC runs yt-dlp itself.
    static func relayFromBackend(_ backend: String, videoId: String, sendChunk: @escaping @Sendable (Data) -> Void, done: @escaping @Sendable (String?) -> Void) {
        guard let url = URL(string: "\(backend)/stream?id=\(videoId)") else {
            done("bad backend url"); return
        }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("true", forHTTPHeaderField: "ngrok-skip-browser-warning")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                done(error.localizedDescription)
            } else if status == 200, let data {
                sendChunk(data)
                done(nil)
            } else {
                done("backend HTTP \(status)")
            }
        }.resume()
    }

    private static func tryClient(_ index: Int, videoId: String, sendChunk: @escaping @Sendable (Data) -> Void, done: @escaping @Sendable (String?) -> Void) {
        guard index < clients.count else {
            done("no playable audio format found (tried \(clients.count) clients)")
            return
        }
        let client = clients[index]
        let next = { tryClient(index + 1, videoId: videoId, sendChunk: sendChunk, done: done) }

        let body = try! JSONSerialization.data(withJSONObject: [
            "context": ["client": ["clientName": client.name, "clientVersion": client.version]],
            "videoId": videoId,
        ])
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            next(); return
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard error == nil, status == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                next(); return
            }
            let playability = (json["playabilityStatus"] as? [String: Any])?["status"] as? String
            guard playability == nil || playability == "OK" else { next(); return }
            guard let streamingData = json["streamingData"] as? [String: Any] else { next(); return }

            // Audio-only streams live in adaptiveFormats; "formats" (muxed) rarely has them.
            // Only keep entries with a plain url: a signatureCipher-only entry can't be used
            // without a JS player engine to decrypt it.
            let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
            let muxed = streamingData["formats"] as? [[String: Any]] ?? []
            let best = (adaptive + muxed)
                .filter { ($0["mimeType"] as? String)?.contains("audio") ?? false }
                .filter { $0["url"] is String }
                .max { ((($0["bitrate"] as? Int) ?? 0)) < (($1["bitrate"] as? Int) ?? 0) }

            guard let best, let urlStr = best["url"] as? String, let streamUrl = URL(string: urlStr) else {
                next(); return
            }

            var streamRequest = URLRequest(url: streamUrl, timeoutInterval: 300)
            streamRequest.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
            URLSession(configuration: .default).dataTask(with: streamRequest) { data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if let error {
                    done(error.localizedDescription)
                } else if status == 200, let data {
                    sendChunk(data)
                    done(nil)
                } else {
                    next()
                }
            }.resume()
        }.resume()
    }
}

/// The server the board's website talks to: POST /ytm/search, POST /ytm/next, GET /ping.
final class PhoneServer {
    static let shared = PhoneServer()
    static let port: UInt16 = 8080

    struct Stats {
        var up = false
        var requests = 0
        var sent = 0
        var received = 0
        var last = ""
    }

    private var listener: NWListener?
    private var stats = Stats()
    private let queue = DispatchQueue(label: "bflat.server")

    /// A copy of the counters, safe to read from any thread.
    func snapshot() -> Stats { queue.sync { stats } }

    func start() {
        queue.sync {
            listener?.cancel()
            listener = nil
            stats.up = false
        }
        guard let port = NWEndpoint.Port(rawValue: Self.port),
              let listener = try? NWListener(using: .tcp, on: port) else { return }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            // Ignore late events from a listener that was replaced.
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .ready:
                self.stats.up = true
            case .failed, .cancelled:
                self.stats.up = false
                if case .failed = state {
                    self.queue.asyncAfter(deadline: .now() + 2) { DispatchQueue.main.async { self.start() } }
                }
            default:
                break
            }
        }
        queue.sync { self.listener = listener }
        listener.start(queue: queue)
    }

    private func note(_ what: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        stats.last = "\(time)  \(what)"
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, finished, error in
            guard let self else { return }
            var buffer = buffer
            if let data {
                buffer.append(data)
                self.stats.received += data.count
            }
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
        if request.method == "GET", request.path.hasPrefix("/api/ytm/stream") {
            stats.requests += 1
            let items = URLComponents(string: "/?\(request.query)")?.queryItems ?? []
            let videoId = items.first(where: { $0.name == "id" })?.value ?? ""
            let backend = items.first(where: { $0.name == "backend" })?.value ?? ""
            guard !videoId.isEmpty else {
                send(connection, status: "400 Bad Request", body: Data("{\"error\":\"missing id\"}".utf8))
                return
            }
            self.note(backend.isEmpty ? "streaming: \(videoId)" : "relaying via PC: \(videoId)")
            streamAudio(connection: connection, videoId: videoId, backend: backend)
            return
        }
        guard request.method == "POST", request.path.hasPrefix("/ytm/") else {
            send(connection, status: "404 Not Found", body: Data("{\"error\":\"NOT_FOUND\"}".utf8))
            return
        }
        stats.requests += 1
        let endpoint = String(request.path.dropFirst("/ytm/".count))
        YouTubeMusic.fetch(endpoint: endpoint, body: request.body) { [weak self] data, error in
            guard let self else { return }
            self.queue.async {
                if let data {
                    self.note(endpoint == "next" ? "up next" : endpoint)
                    self.send(connection, status: "200 OK", body: data)
                } else {
                    self.note("error: \(error ?? "failed")")
                    let text = (error ?? "failed").replacingOccurrences(of: "\"", with: "'")
                    self.send(connection, status: "502 Bad Gateway", body: Data("{\"error\":\"\(text)\"}".utf8))
                }
            }
        }
    }

    private func streamAudio(connection: NWConnection, videoId: String, backend: String) {
        var sent = false
        var pendingSends = 0
        var finished = false
        var finishError: String?
        let contentType = backend.isEmpty ? "audio/mpeg" : "audio/mp4"

        // Only closes the connection once every chunk's send has actually finished flushing
        // AND no more data is coming — cancelling any earlier can truncate a large file that's
        // still being written out, which is what produced the "could not be decoded" errors.
        func maybeFinish() {
            guard finished, pendingSends == 0 else { return }
            if !sent {
                let head = "HTTP/1.1 503 Service Unavailable\r\n" +
                    "Content-Type: application/json\r\n" +
                    "Content-Length: 32\r\n" +
                    "Connection: close\r\n\r\n"
                let body = Data("{\"error\":\"audio not available\"}".utf8)
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            } else {
                connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
            if let finishError { self.note("stream error: \(finishError)") }
        }

        let onChunk: @Sendable (Data) -> Void = { [weak self] chunk in
            guard let self else { return }
            self.queue.async {
                if !sent {
                    sent = true
                    let head = "HTTP/1.1 200 OK\r\n" +
                        "Content-Type: \(contentType)\r\n" +
                        "Cache-Control: no-store\r\n" +
                        "Connection: close\r\n\r\n"
                    self.stats.sent += head.utf8.count
                    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                }
                self.stats.sent += chunk.count
                pendingSends += 1
                connection.send(content: chunk, completion: .contentProcessed { [weak self] _ in
                    guard let self else { return }
                    self.queue.async {
                        pendingSends -= 1
                        maybeFinish()
                    }
                })
            }
        }
        let onDone: @Sendable (String?) -> Void = { [weak self] error in
            guard let self else { return }
            self.queue.async {
                finished = true
                finishError = error
                maybeFinish()
            }
        }
        if backend.isEmpty {
            YouTubeMusic.streamAudio(videoId: videoId, sendChunk: onChunk, done: onDone)
        } else {
            YouTubeMusic.relayFromBackend(backend, videoId: videoId, sendChunk: onChunk, done: onDone)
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
        let out = Data(head.utf8) + body
        stats.sent += out.count
        connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// A complete HTTP request (headers plus Content-Length bytes of body), or nil if more is needed.
    struct Request {
        let method: String
        let path: String
        let query: String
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
            let pathStr = String(parts[1])
            let pathParts = pathStr.split(separator: "?", maxSplits: 1)
            path = String(pathParts[0])
            query = pathParts.count > 1 ? String(pathParts[1]) : ""
            body = data.subdata(in: bodyStart..<(bodyStart + length))
        }
    }
}

/// This phone's IPv4 address on the hotspot (the "bridge" interface), else on Wi-Fi.
func phoneAddress() -> String? {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return nil }
    defer { freeifaddrs(list) }
    var found: [String: String] = [:]
    for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let entry = pointer.pointee
        guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            found[String(cString: entry.ifa_name)] = String(cString: host)
        }
    }
    if let bridge = found.first(where: { $0.key.hasPrefix("bridge") })?.value { return bridge }
    return found["en0"]
}

@main
struct BbJazzApp: App {
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            StatusView()
                .ignoresSafeArea()
                .background(Color.black)
                .preferredColorScheme(.dark)
        }
        .onChange(of: phase) { now in
            if now == .active {
                // iOS pauses the server in the background: restart it on return, keep the screen on.
                UIApplication.shared.isIdleTimerDisabled = true
                PhoneServer.shared.start()
            }
        }
    }
}

struct StatusView: UIViewRepresentable {
    final class Coordinator {
        var timer: Timer?
        deinit { timer?.invalidate() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        if let file = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web")
            ?? Bundle.main.url(forResource: "index", withExtension: "html") {
            web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        }
        UIApplication.shared.isIdleTimerDisabled = true
        PhoneServer.shared.start()

        context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak web] _ in
            let s = PhoneServer.shared.snapshot()
            let info: [String: Any] = [
                "up": s.up,
                "version": appBuildVersion,
                "address": phoneAddress().map { "\($0):\(PhoneServer.port)" } ?? "",
                "requests": s.requests,
                "sent": s.sent,
                "received": s.received,
                "last": s.last,
            ]
            guard let json = try? JSONSerialization.data(withJSONObject: info),
                  let text = String(data: json, encoding: .utf8) else { return }
            Task { @MainActor in
                web?.evaluateJavaScript("window.bbStats && window.bbStats(\(text))", completionHandler: nil)
            }
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
