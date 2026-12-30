import AppKit
import SwiftUI

/// 2026-10-18: 활성 안내창에서만 좌우 이동. 입력칸의 문자 편집은 NSTextView가 처리한다.
struct OnboardingPageNavigation: NSViewRepresentable {
    /// 2026-12-30 (#286, 리뷰 32): 안내 창이 키 창이 될 때마다 부른다. 설정은 같은 앱의 창이라 다녀와도 `didBecomeActive`가 오지 않는다.
    var windowBecameKey: () -> Void = {}
    var move: (Int) -> Void

    func makeNSView(context: Context) -> NavigationView {
        let view = NavigationView()
        view.windowBecameKey = windowBecameKey
        view.move = move
        return view
    }

    func updateNSView(_ view: NavigationView, context: Context) {
        view.windowBecameKey = windowBecameKey
        view.move = move
    }

    static func dismantleNSView(_ view: NavigationView, coordinator: Void) { view.stop() }

    final class NavigationView: NSView {
        var move: (Int) -> Void = { _ in }
        var windowBecameKey: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            // 자기 창의 알림만 받는다 — 설정 창이나 다른 창이 키 창이 될 때는 부르지 않는다.
            NotificationCenter.default.addObserver(self, selector: #selector(noteWindowBecameKey),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event, applicationIsActive: NSApp.isActive, keyWindow: NSApp.keyWindow)
            }
        }

        @objc private func noteWindowBecameKey() { windowBecameKey() }

        func handle(_ event: NSEvent, applicationIsActive: Bool, keyWindow: NSWindow?) -> NSEvent? {
            guard let window, applicationIsActive, keyWindow === window, event.window === window,
                  event.type == .keyDown,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  event.keyCode == 123 || event.keyCode == 124 else { return event }
            // 2026-10-20: read-only selectable text must not block page navigation.
            // AppKit releases hidden/removed editors in the offscreen regression;
            // do not assume that a stale editor caused the reported missed keys.
            if let text = window.firstResponder as? NSText, text.isEditable,
               text.window === window, !text.isHiddenOrHasHiddenAncestor { return event }
            if !event.isARepeat { move(event.keyCode == 123 ? -1 : 1) }
            return nil
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
