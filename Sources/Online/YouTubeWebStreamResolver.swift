// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
//
// Authenticated hidden-WKWebView fallback for age-restricted YouTube tracks.
// Loads m.youtube.com with the user's saved `.youtube.com` cookies and disables
// MSE/ManagedMediaSource so YouTube's own web player deciphers signatureCipher,
// n-parameter, PO token, and age-gate checks into a direct AVPlayer-compatible
// googlevideo.com HLS or progressive MP4 URL.

import Foundation
import UIKit
import WebKit

/// Result posted from the injected script inside `YouTubeWebStreamResolver`.
public enum YouTubeWebStreamSignal: Equatable, Sendable {
    case stream(url: URL, isHLS: Bool, mimeType: String, durationSeconds: Double?)
    case failed(reason: String)
}

/// Pure helpers and JS hook for `YouTubeWebStreamResolver` (unit tested).
public enum YouTubeWebStreamSupport {
    public static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    public static let origin = "https://m.youtube.com"
    public static let referer = "https://m.youtube.com/"

    public static var mediaHeaders: [String: String] {
        [
            "User-Agent": mobileSafariUserAgent,
            "Origin": origin,
            "Referer": referer,
        ]
    }

    /// Validates `videoId` and builds the mobile watch URL.
    public static func watchURL(videoId: String) -> URL? {
        let trimmed = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return URL(string: "https://m.youtube.com/watch?v=\(trimmed)")
    }

    /// Returns true when `urlString` is a direct `https://...googlevideo.com/...` media URL
    /// that iOS `AVPlayer` can play natively (rejects `blob:` and SABR/UMP endpoints).
    public static func isPlayableMediaURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
        else {
            return false
        }
        let lowerPath = url.path.lowercased()
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let hasSABR = items.contains { item in
            let name = item.name.lowercased()
            return (name == "sabr" || name == "ump") && item.value == "1"
        }
        if hasSABR {
            return false
        }
        let isHLS = lowerPath.contains(".m3u8") || lowerPath.contains("/hls_")
        let isDirectPlayback = lowerPath.contains("/videoplayback")
        return isHLS || isDirectPlayback
    }

    /// Parses a JSON payload sent by `hookScript` via `webkit.messageHandlers.ytStream`.
    public static func parseSignal(from jsonString: String) -> YouTubeWebStreamSignal? {
        guard let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        if let rawError = dict["error"] as? String {
            let trimmed = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return .failed(reason: trimmed)
            }
        }
        guard let urlString = dict["url"] as? String,
              isPlayableMediaURL(urlString),
              let url = URL(string: urlString)
        else {
            return nil
        }
        let lowerURL = urlString.lowercased()
        let isHLS = (dict["isHLS"] as? Bool) ?? (lowerURL.contains(".m3u8") || lowerURL.contains("/hls_"))
        let defaultMime = isHLS ? "application/vnd.apple.mpegurl" : "video/mp4"
        let mimeType = (dict["mimeType"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultMime
        let duration: Double? = {
            if let num = dict["duration"] as? Double, num.isFinite, num > 0 { return num }
            if let num = dict["duration"] as? Int, num > 0 { return Double(num) }
            return nil
        }()
        return .stream(url: url, isHLS: isHLS, mimeType: mimeType, durationSeconds: duration)
    }

    /// Injected at document start into the hidden `m.youtube.com` WebView.
    /// Disables MSE/ManagedMediaSource so YouTube's player produces a native `<video src>` or HLS URL,
    /// silences playback, auto-confirms age-gate prompts if shown, and reports the first playable URL.
    public static let hookScript: String = #"""
    (function() {
      if (window.__rechordYTInstalled) { return; }
      window.__rechordYTInstalled = true;
      var sent = false;
      var clickedConfirm = false;
      var clickedPlay = false;
      var startedAt = Date.now();
      var lastPlayabilityError = null;
      var knownDuration = null;

      try {
        Object.defineProperty(window, 'MediaSource', { get: function() { return undefined; }, configurable: true });
        Object.defineProperty(window, 'ManagedMediaSource', { get: function() { return undefined; }, configurable: true });
        Object.defineProperty(window, 'WebKitMediaSource', { get: function() { return undefined; }, configurable: true });
      } catch (e) {}

      function post(payload) {
        if (sent) { return; }
        sent = true;
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ytStream) {
            window.webkit.messageHandlers.ytStream.postMessage(JSON.stringify(payload));
          }
        } catch (e) {}
      }

      function isPlayableURL(url) {
        if (typeof url !== 'string') { return false; }
        if (url.indexOf('https://') !== 0) { return false; }
        if (url.indexOf('googlevideo.com') === -1) { return false; }
        if (url.indexOf('sabr=1') !== -1 || url.indexOf('ump=1') !== -1) { return false; }
        return url.indexOf('/videoplayback') !== -1 || url.indexOf('.m3u8') !== -1 || url.indexOf('/hls_') !== -1;
      }

      function reportURL(url, isHLS, mimeType, duration) {
        if (!isPlayableURL(url)) { return false; }
        var lower = url.toLowerCase();
        var hls = typeof isHLS === 'boolean' ? isHLS : (lower.indexOf('.m3u8') !== -1 || lower.indexOf('/hls_') !== -1);
        var finalDur = (typeof duration === 'number' && isFinite(duration) && duration > 0) ? duration : knownDuration;
        post({
          url: url,
          isHLS: hls,
          mimeType: mimeType || (hls ? 'application/vnd.apple.mpegurl' : 'video/mp4'),
          duration: finalDur
        });
        return true;
      }

      // Only inspect player JSON for metadata (duration + playability errors).
      // Do NOT emit raw `hlsManifestUrl` or `formats` directly from player JSON, because
      // YouTube's `base.js` must first solve the `/n/` challenge and `signatureCipher`
      // before assigning the playable URL to `<video>.src` or requesting the manifest.
      function inspectPlayerResponse(obj) {
        if (!obj || typeof obj !== 'object') { return; }
        if (obj.videoDetails && obj.videoDetails.lengthSeconds) {
          var parsed = parseFloat(obj.videoDetails.lengthSeconds);
          if (isFinite(parsed) && parsed > 0) { knownDuration = parsed; }
        }
        var ps = obj.playabilityStatus;
        if (ps && typeof ps === 'object' && ps.status && ps.status !== 'OK') {
          lastPlayabilityError = ps.status + (ps.reason ? (': ' + ps.reason) : '');
        }
      }

      function silenceMedia(el) {
        try {
          el.muted = true;
          el.volume = 0;
        } catch (e) {}
      }

      function stopMedia(el) {
        try {
          el.muted = true;
          el.volume = 0;
          el.pause();
          el.removeAttribute('src');
        } catch (e) {}
      }

      try {
        var origPlay = HTMLMediaElement.prototype.play;
        HTMLMediaElement.prototype.play = function() {
          silenceMedia(this);
          var src = this.currentSrc || this.src;
          if (src && reportURL(src, undefined, undefined, this.duration)) {
            stopMedia(this);
            return Promise.resolve();
          }
          return origPlay.apply(this, arguments);
        };
      } catch (e) {}

      try {
        var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
        if (desc && desc.set) {
          Object.defineProperty(HTMLMediaElement.prototype, 'src', {
            get: desc.get,
            set: function(val) {
              silenceMedia(this);
              if (typeof val === 'string' && reportURL(val, undefined, undefined, this.duration)) {
                stopMedia(this);
                return;
              }
              return desc.set.call(this, val);
            },
            configurable: true
          });
        }
      } catch (e) {}

      try {
        var origSetAttr = Element.prototype.setAttribute;
        Element.prototype.setAttribute = function(name, value) {
          if (typeof name === 'string' && name.toLowerCase() === 'src' && typeof value === 'string') {
            if (reportURL(value, undefined, undefined, this.duration)) {
              if (this.pause) { stopMedia(this); }
              return;
            }
          }
          return origSetAttr.apply(this, arguments);
        };
      } catch (e) {}

      try {
        var origFetch = window.fetch;
        if (origFetch) {
          window.fetch = function(input, init) {
            var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
            if (reqUrl && isPlayableURL(reqUrl)) {
              var lower = reqUrl.toLowerCase();
              if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('/hls_') !== -1) {
                reportURL(reqUrl, true, 'application/vnd.apple.mpegurl', null);
              }
            }
            var promise = origFetch.apply(this, arguments);
            if (reqUrl && reqUrl.indexOf('/youtubei/v1/player') !== -1) {
              promise.then(function(resp) {
                try {
                  resp.clone().json().then(inspectPlayerResponse).catch(function() {});
                } catch (e) {}
              }).catch(function() {});
            }
            return promise;
          };
        }
      } catch (e) {}

      try {
        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
          this.__rechordURL = typeof url === 'string' ? url : '';
          if (this.__rechordURL && isPlayableURL(this.__rechordURL)) {
            var lower = this.__rechordURL.toLowerCase();
            if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('/hls_') !== -1) {
              reportURL(this.__rechordURL, true, 'application/vnd.apple.mpegurl', null);
            }
          }
          return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function() {
          if (this.__rechordURL && this.__rechordURL.indexOf('/youtubei/v1/player') !== -1) {
            this.addEventListener('load', function() {
              try {
                inspectPlayerResponse(JSON.parse(this.responseText));
              } catch (e) {}
            });
          }
          return origSend.apply(this, arguments);
        };
      } catch (e) {}

      var timer = setInterval(function() {
        if (sent) {
          clearInterval(timer);
          return;
        }
        try {
          if (window.ytInitialPlayerResponse) {
            inspectPlayerResponse(window.ytInitialPlayerResponse);
            if (sent) { clearInterval(timer); return; }
          }
        } catch (e) {}

        var media = document.querySelectorAll('video, audio');
        for (var i = 0; i < media.length; i++) {
          var el = media[i];
          silenceMedia(el);
          var candidate = el.currentSrc || el.src;
          if (candidate && reportURL(candidate, undefined, undefined, el.duration)) {
            stopMedia(el);
            clearInterval(timer);
            return;
          }
          var sources = el.querySelectorAll('source');
          for (var j = 0; j < sources.length; j++) {
            if (sources[j].src && reportURL(sources[j].src, undefined, undefined, el.duration)) {
              stopMedia(el);
              clearInterval(timer);
              return;
            }
          }
        }

        if (!clickedConfirm) {
          var buttons = document.querySelectorAll('button, [role="button"]');
          for (var b = 0; b < buttons.length; b++) {
            var text = (buttons[b].innerText || buttons[b].textContent || '').trim().toLowerCase();
            if (text.indexOf('understand and wish to proceed') !== -1 || text === 'confirm' || text === 'i understand and wish to proceed') {
              clickedConfirm = true;
              try { buttons[b].click(); } catch (e) {}
              break;
            }
          }
        }

        if (!clickedPlay && document.readyState === 'complete') {
          var playBtn = document.querySelector('.ytp-large-play-button, button[aria-label="Play"], button[aria-label="Play video"], .player-controls-middle button');
          if (playBtn) {
            clickedPlay = true;
            try { playBtn.click(); } catch (e) {}
          } else if (media.length > 0) {
            clickedPlay = true;
            try { media[0].play().catch(function() {}); } catch (e) {}
          }
        }

        if (lastPlayabilityError && (Date.now() - startedAt) > 6500) {
          clearInterval(timer);
          post({ error: lastPlayabilityError });
        }
      }, 300);
    })();
    """#

    private static let allowedWebViewDomains: [String] = [
        "youtube.com",
        "googlevideo.com",
        "google.com",
        "gstatic.com",
        "googleusercontent.com",
        "ggpht.com",
        "ytimg.com",
    ]

    /// Allowlists YouTube/Google origins inside the hidden stream resolver WebView (`NEW-01`).
    public static func isAllowedWebViewURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            return true
        }
        guard scheme == "https",
              let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return false
        }
        return allowedWebViewDomains.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    /// Only accept `ytStream` script messages originating from YouTube pages (`NEW-01`).
    public static func isTrustedMessageOrigin(host: String?) -> Bool {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return false
        }
        return host == "youtube.com" || host.hasSuffix(".youtube.com")
    }
}

@MainActor
private final class YouTubeWebStreamHandler: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private var continuation: CheckedContinuation<ResolvedAudioStream, Error>?
    var onFinish: (() -> Void)?

    func start(_ continuation: CheckedContinuation<ResolvedAudioStream, Error>) {
        self.continuation = continuation
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url,
              YouTubeWebStreamSupport.isAllowedWebViewURL(url)
        else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              YouTubeWebStreamSupport.isTrustedMessageOrigin(host: message.frameInfo.securityOrigin.host)
        else {
            return
        }
        guard let body = message.body as? String,
              let signal = YouTubeWebStreamSupport.parseSignal(from: body)
        else {
            return
        }
        switch signal {
        case .stream(let url, let isHLS, let mimeType, let durationSeconds):
            let stream = ResolvedAudioStream(
                url: url,
                headers: YouTubeWebStreamSupport.mediaHeaders,
                mimeType: mimeType,
                bitrateKbps: nil,
                sampleRateHz: nil,
                clientName: "MWEB_WEBVIEW",
                isHLS: isHLS,
                durationSeconds: durationSeconds
            )
            finish(.success(stream))
        case .failed(let reason):
            finish(.failure(YouTubeMusicError.noPlayableStream("MWEB_WEBVIEW: \(reason)")))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        finish(.failure(YouTubeMusicError.noPlayableStream("MWEB_WEBVIEW: navigation failed [\(ns.domain) \(ns.code)]")))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        finish(.failure(YouTubeMusicError.noPlayableStream("MWEB_WEBVIEW: load failed [\(ns.domain) \(ns.code)]")))
    }

    func fail(_ error: Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<ResolvedAudioStream, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        onFinish?()
        switch result {
        case .success(let stream):
            continuation.resume(returning: stream)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

/// Resolves an authenticated YouTube audio stream via a hidden, muted `WKWebView`
/// when fast InnerTube HTTP clients cannot bypass age verification or signature ciphers.
@MainActor
final class YouTubeWebStreamResolver {
    static func resolve(videoId: String, credentials: YouTubeAuthCredentials) async throws -> ResolvedAudioStream {
        try await YouTubeWebStreamResolver().resolveStream(videoId: videoId, credentials: credentials)
    }

    private func resolveStream(videoId: String, credentials: YouTubeAuthCredentials) async throws -> ResolvedAudioStream {
        guard let watchURL = YouTubeWebStreamSupport.watchURL(videoId: videoId) else {
            throw YouTubeMusicError.invalidResponse
        }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else {
            throw YouTubeMusicError.noPlayableStream("MWEB_WEBVIEW: no active window")
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .mobile

        let controller = WKUserContentController()
        let handler = YouTubeWebStreamHandler()
        controller.add(handler, name: "ytStream")
        controller.addUserScript(
            WKUserScript(
                source: YouTubeWebStreamSupport.hookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        config.userContentController = controller

        let cookies = credentials.makeWebViewCookies(host: "m.youtube.com")
        for cookie in cookies {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                config.websiteDataStore.httpCookieStore.setCookie(cookie) {
                    continuation.resume()
                }
            }
        }

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.customUserAgent = YouTubeWebStreamSupport.mobileSafariUserAgent
        webView.isUserInteractionEnabled = false
        webView.alpha = 0.01
        webView.navigationDelegate = handler
        window.addSubview(webView)

        defer {
            handler.onFinish = nil
            controller.removeScriptMessageHandler(forName: "ytStream")
            controller.removeAllUserScripts()
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(function(e){try{e.pause();e.src='';}catch(_){}});", completionHandler: nil)
            webView.removeFromSuperview()
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ResolvedAudioStream, Error>) in
                handler.start(continuation)
                let timeout = Task { @MainActor [weak handler] in
                    try? await Task.sleep(nanoseconds: 18_000_000_000)
                    guard !Task.isCancelled else { return }
                    AppLog.log("YT-Stream", "MWEB_WEBVIEW timed out after 18s for videoId=\(videoId)")
                    handler?.fail(YouTubeMusicError.noPlayableStream("MWEB_WEBVIEW: timed out waiting for player stream"))
                }
                handler.onFinish = { timeout.cancel() }
                AppLog.log("YT-Stream", "Starting authenticated MWEB_WEBVIEW resolve for videoId=\(videoId) (\(cookies.count) cookies)")
                webView.load(URLRequest(url: watchURL))
            }
        } onCancel: {
            Task { @MainActor [weak handler] in
                handler?.fail(CancellationError())
            }
        }
    }
}
