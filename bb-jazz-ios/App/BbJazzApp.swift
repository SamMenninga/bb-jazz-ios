import AVFoundation
import SwiftUI
import WebKit

// Bb Jazz for iPhone: a YouTube Music jazz player.
// The whole player is Web/index.html, shown full screen in a web view. Songs play through
// YouTube's own embedded player. The app only adds two things the page can't do by itself:
//   - "net": fetches YouTube Music search / up-next results (a web page isn't allowed to)
//   - "state": keeps the screen awake while music is playing

@main
struct BbJazzApp: App {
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
        web.scrollView.backgroundColor = web.backgroundColor
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator

        if let file = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web")
            ?? Bundle.main.url(forResource: "index", withExtension: "html"),
           let html = try? String(contentsOf: file, encoding: .utf8) {
            // A real https origin: YouTube's embedded player refuses to play without one.
            web.loadHTMLString(html, baseURL: URL(string: "https://bbjazz.app/"))
        }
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
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = data.flatMap { String(data: $0, encoding: .utf8) }
            DispatchQueue.main.async {
                if let error {
                    replyHandler(nil, error.localizedDescription)
                } else if status == 200, let text {
                    replyHandler(text, nil)
                } else {
                    replyHandler(nil, "HTTP \(status)")
                }
            }
        }.resume()
    }

    // "state": keep the screen on while playing, let it sleep when paused.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "state", let info = message.body as? [String: Any] else { return }
        let playing = (info["playing"] as? Bool) ?? false
        UIApplication.shared.isIdleTimerDisabled = playing
        if playing { try? AVAudioSession.sharedInstance().setActive(true) }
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
