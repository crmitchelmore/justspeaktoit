#if IOS_KEYBOARD_WEB_CAPTURE && canImport(UIKit) && canImport(WebKit)
@preconcurrency import AVFoundation
import Foundation
import UIKit
import WebKit

/// One local capture page per keyboard controller. Only a mic gesture starts
/// capture. Never navigate, persist web data or pass document text to the page.
@MainActor
final class KeyboardWebAudioCapture: NSObject {
    var onStarted: ((Double) -> Void)?
    var onPCM: (([Int16], Double) -> Void)?
    var onStopped: (() -> Void)?
    var onError: (() -> Void)?

    private static let origin = "keyboard.justspeaktoit.local"
    private static let baseURL = URL(string: "https://keyboard.justspeaktoit.local/")
    private static let handlerName = "jsti"
    private weak var host: UIView?
    private var canCapture: () -> Bool = { false }
    private var page: WKWebView?
    private var loaded = false
    private var run: UUID?
    private var voiceIsolation = false
    private var rate: Double?
    private var stopping = false
    private var watchdog: Timer?

    func attach(to view: UIView, allowed: @escaping () -> Bool) {
        host = view
        canCapture = allowed
    }

    func start(id: UUID, voiceIsolation: Bool) {
        guard run == nil, let host, host.window != nil, canCapture() else {
            onError?()
            return
        }
        run = id
        self.voiceIsolation = voiceIsolation
        stopping = false
        rate = nil
        armTimeout(10, id: id)
        if let page, loaded {
            openMicrophone(in: page, id: id)
            return
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(KeyboardAudioMessageTarget(self), name: Self.handlerName)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        view.alpha = 0.02
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.uiDelegate = self
        view.navigationDelegate = self
        page = view
        host.addSubview(view)
        view.loadHTMLString(Self.captureHTML, baseURL: Self.baseURL)
    }

    private func openMicrophone(in view: WKWebView, id: UUID) {
        guard run == id, !stopping, canCapture() else { fail(); return }
        let isolation = voiceIsolation ? "true" : "false"
        evaluate("void jstiStart('\(id.uuidString)', \(isolation))", in: view, for: id)
    }

    func stop() {
        guard let id = run, let page, loaded, rate != nil, !stopping else { fail(); return }
        stopping = true
        armTimeout(2, id: id)
        evaluate("void jstiStop('\(id.uuidString)')", in: page, for: id)
    }

    /// Destroy the context on cancellation, dismissal or memory pressure.
    /// A pending permission response must not outlive the originating take.
    func cancel() {
        reset()
        guard let page else { return }
        self.page = nil
        loaded = false
        page.setMicrophoneCaptureState(.none, completionHandler: nil)
        page.stopLoading()
        page.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        page.removeFromSuperview()
    }

    private func reset() {
        watchdog?.invalidate()
        watchdog = nil
        run = nil
        rate = nil
        stopping = false
    }

    private func fail() {
        let active = run != nil
        cancel()
        if active { onError?() }
    }

    private func armTimeout(_ seconds: TimeInterval, id: UUID) {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard self?.run == id else { return }
                self?.fail()
            }
        }
    }

    private func evaluate(_ script: String, in view: WKWebView, for id: UUID) {
        view.evaluateJavaScript(script) { [weak self] _, error in
            guard error != nil, self?.run == id else { return }
            self?.fail()
        }
    }

    private func trusted(_ origin: WKSecurityOrigin) -> Bool {
        origin.protocol == "https" && origin.host == Self.origin && [0, 443].contains(origin.port)
    }
}

extension KeyboardWebAudioCapture: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let initial = webView === page && !loaded && action.navigationType == .other
            && action.targetFrame?.isMainFrame == true
            && (action.request.url == Self.baseURL || action.request.url?.absoluteString == "about:blank")
        decisionHandler(initial ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === page, let id = run, !loaded else { return }
        loaded = true
        openMicrophone(in: webView, id: id)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === page { fail() }
    }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let authorized = type == .microphone && run != nil && !stopping && webView === page
            && webView.window != nil && frame.isMainFrame && trusted(origin)
            && trusted(frame.securityOrigin) && canCapture()
        decisionHandler(authorized ? .grant : .deny)
    }
}

extension KeyboardWebAudioCapture: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let id = run, message.webView === page, message.frameInfo.isMainFrame,
              trusted(message.frameInfo.securityOrigin), message.name == Self.handlerName,
              let body = message.body as? [String: Any], body["id"] as? String == id.uuidString,
              let type = body["type"] as? String else { return }
        guard canCapture(), page?.window != nil else { fail(); return }
        switch type {
        case "started":
            guard rate == nil, !stopping, let value = body["rate"] as? Double,
                  (8_000...96_000).contains(value) else { fail(); return }
            rate = value
            armTimeout(4, id: id)
            onStarted?(value)
        case "pcm":
            guard let rate, let encoded = body["data"] as? String, encoded.utf8.count <= 24_576,
                  let data = Data(base64Encoded: encoded), !data.isEmpty, data.count.isMultiple(of: 2)
            else { fail(); return }
            if !stopping { watchdog?.fireDate = Date().addingTimeInterval(4) }
            var pcm = [Int16](repeating: 0, count: data.count / 2)
            _ = pcm.withUnsafeMutableBytes { data.copyBytes(to: $0) }
            onPCM?(pcm, rate)
        case "stopped" where stopping:
            reset()
            onStopped?()
        default: fail()
        }
    }
}

private final class KeyboardAudioMessageTarget: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

private extension KeyboardWebAudioCapture {
    static let captureHTML = """
    <!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy"
          content="default-src 'none'; script-src 'unsafe-inline'; connect-src 'none'">
    <script>
    let current;
    const send = (id, type, extra) => webkit.messageHandlers.jsti.postMessage({id, type, ...extra});
    const close = (r) => {
      if (r === current) current = null;
      clearTimeout(r.muteTimer);
      if (r.tail) r.tail();
      if (r.node) { r.node.onaudioprocess = null; r.node.disconnect(); }
      if (r.source) r.source.disconnect();
      if (r.stream) r.stream.getTracks().forEach(t => t.stop());
      if (r.ctx) r.ctx.close().catch(() => {});
    };
    const fail = (r) => {
      if (r !== current) return;
      close(r);
      send(r.id, 'error');
    };
    window.addEventListener('pagehide', () => { if (current) fail(current); });
    async function jstiStart(id, isolate) {
      if (current) return;
      const r = current = {id};
      try {
        const audio = {channelCount: 1, echoCancellation: isolate, noiseSuppression: isolate, autoGainControl: false};
        r.stream = await navigator.mediaDevices.getUserMedia({audio});
        if (r !== current) return close(r);
        const track = r.stream.getAudioTracks()[0];
        track.onended = () => fail(r);
        track.onmute = () => {
          if (current !== r || r.muteTimer) return;
          r.muteTimer = setTimeout(() => fail(r), 3000);
        };
        track.onunmute = () => { clearTimeout(r.muteTimer); r.muteTimer = null; };
        try { r.ctx = new AudioContext({sampleRate:16000}); } catch { r.ctx = new AudioContext(); }
        await r.ctx.resume();
        if (r !== current) return close(r);
        r.source = r.ctx.createMediaStreamSource(r.stream);
        r.node = r.ctx.createScriptProcessor(r.ctx.sampleRate <= 24000 ? 1024 : 4096, 1, 1);
        r.node.onaudioprocess = event => {
          if (r !== current || r.muteTimer) return;
          const input = event.inputBuffer.getChannelData(0);
          const pcm = new Int16Array(input.length);
          for (let i = 0; i < input.length; i++) {
            const v = Math.max(-1, Math.min(1, input[i]));
            pcm[i] = v < 0 ? v * 32768 : v * 32767;
          }
          send(id, 'pcm', {data:btoa(String.fromCharCode(...new Uint8Array(pcm.buffer)))});
          if (r.tail) r.tail();
        };
        r.source.connect(r.node);
        r.node.connect(r.ctx.destination);
        send(id, 'started', {rate:r.ctx.sampleRate});
      } catch { fail(r); }
    }
    async function jstiStop(id) {
      const r = current;
      if (!r || r.id !== id) return;
      await new Promise(resolve => {
        const timeout = setTimeout(resolve, 250);
        r.tail = () => { clearTimeout(timeout); r.tail = null; resolve(); };
      });
      if (r !== current) return;
      close(r);
      send(id, 'stopped');
    }
    </script>
    """
}
@available(iOS 26, *)
@MainActor
final class KeyboardSpeechConverter {
    private var converter: AVAudioConverter?
    private var converterInputRate: Double = 0

    func makeAnalyzerBuffer(
        samples: [Int16],
        sampleRate: Double,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let inputFormat = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: sampleRate,
                  channels: 1,
                  interleaved: true
              ),
              let inputBuffer = AVAudioPCMBuffer(
                  pcmFormat: inputFormat,
                  frameCapacity: AVAudioFrameCount(samples.count)
              ) else {
            return nil
        }
        inputBuffer.frameLength = AVAudioFrameCount(samples.count)
        if let channelData = inputBuffer.int16ChannelData {
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                channelData[0].update(from: base, count: samples.count)
            }
        }
        if inputFormat == targetFormat {
            return inputBuffer
        }
        if converter == nil || converterInputRate != sampleRate {
            converter = AVAudioConverter(from: inputFormat, to: targetFormat)
            converterInputRate = sampleRate
        }
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / sampleRate
        let outCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(samples.count) * ratio)) + 16))
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outCapacity
        ) else {
            return nil
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        guard error == nil, outputBuffer.frameLength > 0 else { return nil }
        return outputBuffer
    }
}
#endif
