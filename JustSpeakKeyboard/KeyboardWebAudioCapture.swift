import Foundation
#if canImport(UIKit) && canImport(WebKit)
import UIKit
import WebKit

/// Captures microphone PCM audio inside the keyboard extension using a hidden
/// `WKWebView` + `navigator.mediaDevices.getUserMedia`.
///
/// iOS rejects native `AVAudioEngine` microphone activation inside keyboard
/// extensions (error `561145187`), whereas WebKit's media capture runs under
/// the extension's Full Access + microphone permission without launching the
/// containing app. The view is preloaded with the mic closed (so no orange
/// indicator appears until dictation starts), flushes a 250 ms tail on stop so
/// trailing words are never clipped, and runs a 250 ms `heal()` loop to recover
/// from audio interruptions.
@MainActor
final class KeyboardWebAudioCapture: NSObject {
    static let shared = KeyboardWebAudioCapture()

    var onStarted: ((Double) -> Void)?
    var onPCM: (([Int16], Double, Float) -> Void)?
    var onStopped: (() -> Void)?
    var onError: ((String) -> Void)?

    private var webView: WKWebView?
    private var isPageLoaded = false
    private var pendingStart: (voiceIsolation: Bool, generation: UInt64)?
    private var sampleRate: Double = 16_000
    private var generation: UInt64 = 0

    private static let handlerName = "jsti"
    private static let baseURL = URL(string: "https://keyboard.justspeaktoit.local/")

    /// Attaches and warms the hidden `2x2` `WKWebView` inside `hostView`
    /// without opening the microphone.
    func preload(in hostView: UIView) {
        let view = ensureWebView()
        if view.superview !== hostView {
            view.removeFromSuperview()
            view.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
            hostView.addSubview(view)
        }
    }

    func start(voiceIsolation: Bool) {
        generation &+= 1
        let currentGeneration = generation
        let view = ensureWebView()
        guard isPageLoaded else {
            pendingStart = (voiceIsolation, currentGeneration)
            return
        }
        pendingStart = nil
        let flag = voiceIsolation ? "true" : "false"
        view.evaluateJavaScript("jstiStart(\(flag))", completionHandler: nil)
    }

    func stop(discardBuffer: Bool = false) {
        generation &+= 1
        pendingStart = nil
        guard isPageLoaded, let webView else {
            onStopped?()
            return
        }
        let flag = discardBuffer ? "true" : "false"
        webView.evaluateJavaScript("jstiStop(\(flag))", completionHandler: nil)
    }

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let controller = WKUserContentController()
        controller.add(WeakScriptHandler(self), name: Self.handlerName)
        config.userContentController = controller

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        view.alpha = 0.02
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        view.uiDelegate = self
        view.navigationDelegate = self
        view.loadHTMLString(Self.captureHTML, baseURL: Self.baseURL)
        self.webView = view
        return view
    }
}

extension KeyboardWebAudioCapture: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isPageLoaded = true
        if let pending = pendingStart, pending.generation == generation {
            pendingStart = nil
            let flag = pending.voiceIsolation ? "true" : "false"
            webView.evaluateJavaScript("jstiStart(\(flag))", completionHandler: nil)
        }
    }
}

extension KeyboardWebAudioCapture: WKUIDelegate {
    @available(iOS 15.0, *)
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }
}

extension KeyboardWebAudioCapture: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }
        switch type {
        case "started":
            let rate = (body["rate"] as? Double) ?? 16_000
            sampleRate = rate
            onStarted?(rate)
        case "pcm":
            guard let base64 = body["data"] as? String,
                  let data = Data(base64Encoded: base64),
                  data.count >= 2 else {
                return
            }
            let sampleCount = data.count / 2
            var samples = [Int16](repeating: 0, count: sampleCount)
            _ = samples.withUnsafeMutableBytes { destination in
                data.copyBytes(to: destination, count: sampleCount * 2)
            }
            let peak = Float((body["peak"] as? Double) ?? 0)
            onPCM?(samples, sampleRate, peak)
        case "stopped":
            onStopped?()
        case "error":
            let errorMessage = (body["message"] as? String) ?? "WebKit microphone capture failed"
            onError?(errorMessage)
        default:
            break
        }
    }
}

private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private extension KeyboardWebAudioCapture {
    // swiftlint:disable line_length
    static let captureHTML = """
    <!doctype html><meta charset="utf-8"><script>
    let ctx, stream, source, node, running = false, generation = 0, revive = null;
    let flushed = null, stopping = null;
    let constraints = null, mutedAt = 0, reopening = false, nextReopen = 0, backoff = 1000;
    const post = (m) => webkit.messageHandlers.jsti.postMessage(m);
    const release = (s, c) => {
      if (s) s.getTracks().forEach((t) => t.stop());
      if (c) c.close().catch(() => {});
    };
    const baseAudio = { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false };
    const isolatedAudio = { channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: false };
    const activeTrack = () => stream && stream.getAudioTracks()[0];
    function attachTrackListeners(t) {
      if (!t) return;
      t.onmute = () => { if (t === activeTrack()) mutedAt = Date.now(); };
    }
    function heal() {
      if (!running || !ctx) return;
      if (ctx.state !== "running") {
        if (ctx.state !== "closed") ctx.resume().catch(() => {});
        return;
      }
      const t = activeTrack();
      const ended = !t || t.readyState === "ended";
      if (!ended && !(t.muted && Date.now() - mutedAt >= 3000)) return;
      if (reopening || Date.now() < nextReopen) return;
      reopen();
    }
    async function reopen() {
      reopening = true;
      const startGen = generation;
      try {
        const s = await navigator.mediaDevices.getUserMedia(constraints);
        if (startGen !== generation || !running) return release(s);
        const old = stream;
        try { source.disconnect(); } catch (e) {}
        stream = s;
        source = ctx.createMediaStreamSource(s);
        source.connect(node);
        attachTrackListeners(activeTrack());
        mutedAt = Date.now();
        if (activeTrack() && !activeTrack().muted) backoff = 1000;
        release(old);
      } catch (e) {
      } finally {
        reopening = false;
        nextReopen = Date.now() + backoff;
        backoff = Math.min(8000, backoff * 2);
      }
    }
    async function jstiStart(voiceIsolation) {
      while (stopping) await stopping;
      if (running) return;
      running = true;
      const startGen = ++generation;
      const stale = () => startGen !== generation;
      const audio = voiceIsolation ? isolatedAudio : baseAudio;
      let s = null, c = null;
      try {
        s = await navigator.mediaDevices.getUserMedia({ audio });
        if (stale()) return release(s);
        try { c = new AudioContext({ sampleRate: 16000 }); } catch (e) { c = new AudioContext(); }
        await c.resume();
        if (stale()) return release(s, c);
        stream = s;
        ctx = c;
        constraints = { audio };
        mutedAt = Date.now();
        attachTrackListeners(activeTrack());
        source = ctx.createMediaStreamSource(stream);
        const bufferFrames = ctx.sampleRate <= 24000 ? 1024 : 4096;
        node = ctx.createScriptProcessor(bufferFrames, 1, 1);
        node.onaudioprocess = (event) => {
          if (!running && !flushed) return;
          const input = event.inputBuffer.getChannelData(0);
          const pcm = new Int16Array(input.length);
          let peak = 0;
          for (let i = 0; i < input.length; i++) {
            const v = Math.max(-1, Math.min(1, input[i]));
            peak = Math.max(peak, Math.abs(v));
            pcm[i] = v < 0 ? v * 0x8000 : v * 0x7fff;
          }
          const bytes = new Uint8Array(pcm.buffer);
          let binary = "";
          for (let i = 0; i < bytes.length; i += 0x8000) {
            binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
          }
          post({ type: "pcm", data: btoa(binary), peak });
          if (flushed) flushed();
        };
        source.connect(node);
        node.connect(ctx.destination);
        revive = setInterval(heal, 250);
        post({ type: "started", rate: ctx.sampleRate });
      } catch (error) {
        if (stale()) return release(s, c);
        running = false;
        if (s !== stream) release(s, c);
        post({ type: "error", message: (error && (error.name + ": " + error.message)) || String(error) });
      }
    }
    async function jstiStop(discardBuffer) {
      generation++;
      const wasRunning = running;
      running = false;
      if (revive) { clearInterval(revive); revive = null; }
      if (flushed) flushed();
      let done = () => {};
      if (wasRunning) stopping = new Promise((resolve) => (done = resolve));
      if (!discardBuffer && wasRunning && node && ctx && ctx.state === "running") {
        await new Promise((resolve) => {
          const timer = setTimeout(() => flushed && flushed(), 250);
          flushed = () => { clearTimeout(timer); flushed = null; resolve(); };
        });
      }
      try { node && node.disconnect(); source && source.disconnect(); } catch (e) {}
      if (stream) stream.getTracks().forEach((t) => t.stop());
      if (ctx) { try { await ctx.close(); } catch (e) {} }
      ctx = stream = source = node = constraints = null;
      reopening = false;
      nextReopen = 0;
      backoff = 1000;
      post({ type: "stopped" });
      if (wasRunning) stopping = null;
      done();
    }
    </script>
    """
    // swiftlint:enable line_length
}
#endif
