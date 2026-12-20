import UIKit
import TelegramShell

/// The demo, played without touching the screen when launched with `-autoplay` (or, for a recording that should not
/// depend on how long launch takes, with `-autoplay-on-signal`, when the Darwin notification `Self.signal` is posted:
/// `xcrun simctl spawn booted notifyutil -p concept.what-changed.play`): hold Max's edited message, tap "edited", watch
/// it rewind to what he really sent, then drag the tape through his five edits and tap outside. Demo only: the
/// scenario drives the chat through the same calls a touch would make, and draws its fingers itself.
@MainActor
final class DemoScenario: ChatFeature {
    private let feature: WhatChangedFeature
    private var fingers: ScenarioFingers?

    init(feature: WhatChangedFeature) {
        self.feature = feature
    }

    func chatDidLoad(_ chat: ChatViewController) {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-autoplay-on-signal") {
            Self.onSignal = { [weak self, weak chat] in
                guard let self, let chat else { return }
                self.play(chat, after: 0.6)
            }
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { DemoScenario.onSignal?() } }
            }, Self.signal as CFString, nil, .deliverImmediately)
        } else if arguments.contains("-autoplay") {
            play(chat, after: 1.5)
        }
    }

    static let signal = "concept.what-changed.play"
    private static var onSignal: (() -> Void)?

    private func sleep(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func play(_ chat: ChatViewController, after delay: TimeInterval) {
        Task { @MainActor in
            await sleep(delay)
            guard let window = chat.view.window, let message = chat.messageView(for: DemoCrit.edited.id) else { return }
            let fingers = ScenarioFingers(window: window)
            self.fingers = fingers

            // Hold the message.
            let bubble = message.bubbleView
            let hold = bubble.convert(CGPoint(x: bubble.bounds.width * 0.45, y: bubble.bounds.height * 0.55), to: nil)
            fingers.down(at: hold)
            await sleep(0.45)
            chat.presentContextMenu(for: message)
            await sleep(0.25)
            fingers.up()
            guard let menu = chat.contextMenu, let row = menu.menuPanel.infoRow else { return }
            await sleep(1.1)

            // "edited today at 14:07".
            fingers.attach(to: menu.window)
            await fingers.tap(at: row.convert(CGPoint(x: row.bounds.width * 0.4, y: row.bounds.midY), to: nil))
            menu.menuPanel.performInfoAction()
            guard let session = feature.session else { return }
            // It rewinds to the original by itself.
            await sleep(2.0)

            // Then forward through the edits, dragging the tape one version at a time.
            let tape = session.tape
            let start = tape.convert(CGPoint(x: tape.bounds.width * 0.66, y: tape.bounds.height * 0.62), to: nil)
            for target in 1 ..< DemoCrit.versions.count {
                let from = session.position
                let x0 = start.x
                fingers.down(at: CGPoint(x: x0, y: start.y))
                session.onRender = { [weak session] in
                    guard let session else { return }
                    fingers.move(to: CGPoint(x: x0 - (session.position - from) * VersionTapeView.spacing, y: start.y))
                }
                await sleep(0.12)
                await session.play(to: target, duration: session.timing.step)
                session.onRender = nil
                fingers.up()
                await sleep(target == DemoCrit.versions.count - 1 ? 1.2 : 0.7)
            }

            // Two edits back in one tap on their tick: one morph straight from the current text to Edit 3.
            let edit3 = tape.convert(CGPoint(x: tape.bounds.midX - 2 * VersionTapeView.spacing, y: tape.bounds.height * 0.62), to: nil)
            await fingers.tap(at: edit3)
            session.jump(to: DemoCrit.versions.count - 3, duration: 0.25 + session.timing.step)
            await sleep(2.0)

            // Tap outside: the message plays forward to its current text and the menu closes.
            let outside = CGPoint(x: window.bounds.midX, y: window.bounds.height * 0.18)
            await fingers.tap(at: outside)
            session.close()
        }
    }
}
