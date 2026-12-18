#if os(iOS)
import SwiftUI
import UIKit

/// UIKit takes its snapshot after backgrounding. Cover the scene's window,
/// including presented sheets, without replacing the recorder or navigation stack.
struct AppPreviewShield: UIViewRepresentable {
    static let preferenceKey = "hideAppPreviews"

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {}

    final class Anchor: UIView {
        private let cover = UIView()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            cover.removeFromSuperview()
            guard let scene = window?.windowScene else { return }
            center.addObserver(self, selector: #selector(hidePreview), name: UIScene.didEnterBackgroundNotification,
                               object: scene)
            center.addObserver(self, selector: #selector(restore), name: UIScene.willEnterForegroundNotification,
                               object: scene)
            if scene.activationState == .background { hidePreview() }
        }

        @objc private func hidePreview() {
            guard let window, UserDefaults.standard.bool(forKey: AppPreviewShield.preferenceKey) else { return }
            cover.backgroundColor = .systemBackground
            cover.isUserInteractionEnabled = false
            cover.accessibilityElementsHidden = true
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.frame = window.bounds
            window.addSubview(cover)
        }

        @objc private func restore() {
            cover.removeFromSuperview()
        }
    }
}
#endif
