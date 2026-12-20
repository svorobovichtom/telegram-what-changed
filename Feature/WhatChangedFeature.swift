import UIKit
import TelegramShell

/// What Changed
///
/// Hold an edited message: its menu starts, as it does today, with "edited today at 14:05", a row that does nothing.
/// Here it gets a chevron and opens the message's versions. The menu steps away, a tape of versions runs across the
/// screen under the message, and the message rewinds to what was really sent. Dragging the tape plays the edits in the
/// bubble itself: removed words are struck through in red and crumble, kept words slide over, new ones grow in.
/// A tap outside plays the message forward to its current text and closes the menu.
///
/// What it builds on (Telegram-iOS):
/// - the menu's "edited" row: `ChatReadReportContextItem` with `info: .edited` and `action: nil`
///   (ChatInterfaceStateContextMenus.swift:2353-2358). The port gives it an action.
/// - the menu itself, which already lifts the message out of the chat over a blur (ContextController); the bubble is
///   changed in place there, and goes back into the chat as it always does.
/// - Telegram keeps no history of edits: an edit replaces the text, and old versions survive only in a channel's admin
///   log ("Original message"). The app would keep the text it had when an edit arrives; a message edited before the
///   phone got it has no versions, and its row stays as it is.
///
/// Everything specific to this concept lives in Feature/. The shell parts it touches are the ones a port would have:
/// the menu's "edited" row (`MessageMenuPanel.setInfoAction`), the lifted bubble, and the chat's own text layout.
@MainActor
final class WhatChangedFeature: ChatFeature {
    struct Version {
        let text: String
        let date: Date
    }

    /// Known versions by message, oldest first; the last is the current text.
    private let history: [UUID: [Version]]
    private weak var chat: ChatViewController?
    private(set) var session: VersionHistorySession?
    /// Demo only: told when the versions open.
    var onSessionOpened: ((VersionHistorySession) -> Void)?

    init(history: [UUID: [Version]]) {
        self.history = history
    }

    func chatDidLoad(_ chat: ChatViewController) {
        self.chat = chat
        chat.messageContextMenuEnabled = true
        WordBlur.warmUp()
        let previous = chat.configureContextMenu
        chat.configureContextMenu = { [weak self] menu in
            previous?(menu)
            self?.configure(menu)
        }
    }

    private func configure(_ menu: MessageContextMenuView) {
        guard let versions = history[menu.messageView.message.id], versions.count > 1 else { return }
        menu.menuPanel.setInfoAction { [weak self, weak menu] in
            guard let self, let menu else { return }
            self.openHistory(in: menu)
        }
    }

    func openHistory(in menu: MessageContextMenuView) {
        guard session == nil, let chat, let versions = history[menu.messageView.message.id], versions.count > 1 else { return }
        let session = VersionHistorySession(chat: chat, menu: menu, versions: versions)
        self.session = session
        session.onClosed = { [weak self] in self?.session = nil }
        session.open()
        onSessionOpened?(session)
    }
}

/// One look at a message's versions, from the tap on "edited" to the menu closing.
@MainActor
final class VersionHistorySession {
    struct Timing {
        /// One edit, played at its own pace.
        var step: Double = 1.1
        /// The rewind to the original when the versions open.
        var rewind: Double = 0.8
    }

    let menu: MessageContextMenuView
    let tape: VersionTapeView
    var timing = Timing()
    var onClosed: (() -> Void)?
    /// Demo only: called after every frame drawn.
    var onRender: (() -> Void)?

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    private let messageView: MessageView
    private let layouts: [VersionLayout]
    private let morph: TextMorphView
    private var count: Int { layouts.count }

    /// Where the message is between versions (0 the original, count − 1 the current text).
    private(set) var position: CGFloat
    /// A jump across several versions plays as one morph, straight from one text to the other.
    private var jump: (a: Int, b: Int, p: CGFloat)?
    /// The last move ended on a version going forward: show it as the end of the edit that made it, so its new words
    /// can stay lit.
    private var arrivedForward = false
    private var bubbleOrigin: CGPoint
    private var closing = false
    private let savedDate: (frame: CGRect, text: String?, alignment: NSTextAlignment)

    init(chat: ChatViewController, menu: MessageContextMenuView, versions: [WhatChangedFeature.Version]) {
        self.menu = menu
        messageView = menu.messageView
        // Each version laid out by the chat as it would lay out that text in this bubble.
        layouts = versions.enumerated().map { index, version in
            var message = menu.messageView.message
            message.text = version.text
            message.editDate = index == 0 ? nil : version.date
            return VersionLayout(chat.detachedMessageView(for: message))
        }
        let theme = chat.theme
        let colors = menu.messageView.message.isOutgoing ? theme.outgoing : theme.incoming
        // contextMenu.destructiveColor: FF3B30 by day, EB5545 at night.
        let red = theme.isDark ? UIColor(red: 0xeb / 255, green: 0x55 / 255, blue: 0x45 / 255, alpha: 1) : UIColor(red: 1, green: 0x3b / 255, blue: 0x30 / 255, alpha: 1)
        morph = TextMorphView(font: Metrics.messageFont, textColor: colors.text, removedColor: red,
                              freshColor: theme.accent.withAlphaComponent(0.24))
        tape = VersionTapeView(theme: theme)
        position = CGFloat(versions.count - 1)
        bubbleOrigin = menu.bubbleFrame.origin
        savedDate = (menu.messageView.dateLabel.frame, menu.messageView.dateLabel.text, menu.messageView.dateLabel.textAlignment)
        tape.versions = versions.enumerated().map { index, version in
            VersionTapeView.Version(name: index == 0 ? "Original" : index == versions.count - 1 ? "Current" : "Edit \(index)",
                                    time: MessageView.dateText(for: DemoMessage(text: "", isOutgoing: false, date: version.date)))
        }
    }

    // MARK: Open and close

    func open() {
        // The tapped row flies down to the pill that answers it (taken before the menu starts shrinking).
        var flyer: UIView?
        if let row = menu.menuPanel.infoRow, let snapshot = row.snapshotView(afterScreenUpdates: false) {
            snapshot.frame = row.convert(row.bounds, to: menu.featureContainer)
            menu.featureContainer.addSubview(snapshot)
            row.alpha = 0
            flyer = snapshot
        }
        menu.setOptionsHidden(true, animated: true)
        menu.onBackgroundTap = { [weak self] in self?.close() }

        // The words take over from the text view for as long as the versions are open.
        let bubble = messageView.bubbleView
        morph.frame = CGRect(origin: layouts[count - 1].textOrigin, size: .zero)
        bubble.addSubview(morph)
        messageView.textView.isHidden = true
        messageView.dateLabel.textAlignment = .right

        // The tape goes under the tallest version; if it would run off the screen, the message moves up.
        let tallest = layouts.map(\.bubbleSize.height).max() ?? 0
        let top = menu.bubbleFrame.minY
        let limit = menu.bounds.height - menu.safeInsets.bottom - 8
        let lift = max(0, top + tallest + 14 + VersionTapeView.height - limit)
        tape.frame = CGRect(x: 0, y: top + tallest + 14 - lift, width: menu.bounds.width, height: VersionTapeView.height)
        tape.unfold = 0
        tape.position = position
        menu.featureContainer.addSubview(tape)
        hookTape()
        if let flyer, reduceMotion {
            // Reduce Motion: no flight, the row fades where it was.
            UIView.animate(withDuration: 0.2) { flyer.alpha = 0 } completion: { _ in flyer.removeFromSuperview() }
        } else if let flyer {
            tape.layoutIfNeeded()
            let target = tape.convert(tape.pillRestFrame, to: menu.featureContainer)
            let scale = min(1, max(0.6, target.height / max(1, flyer.bounds.height)))
            UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: []) {
                flyer.center = CGPoint(x: target.midX, y: target.midY)
                flyer.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
            // Gone by the time the pill fades in (≈0.25 s) and rolls to "Original", so the two never double up.
            UIView.animate(withDuration: 0.15, delay: 0.1, options: [.curveEaseOut]) {
                flyer.alpha = 0
            } completion: { _ in
                flyer.removeFromSuperview()
            }
        }

        startLink()
        animate(from: bubbleOrigin.y, to: top - lift, duration: 0.4, ease: easeOut) { [weak self] y in self?.bubbleOrigin.y = y }
        if reduceMotion {
            // Reduce Motion: the tape is simply there, fading in, instead of unfurling.
            tape.unfold = 1
            tape.alpha = 0
            animate(from: 0, to: 1, duration: 0.2, ease: easeOut) { [weak self] v in self?.tape.alpha = v }
        } else {
            animate(from: 0, to: 1, duration: 0.6, delay: 0.1, ease: { $0 }) { [weak self] v in self?.tape.unfold = v }
        }
        // Then the message rewinds to what was really sent.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            guard let self, !self.closing else { return }
            self.jump(to: 0, duration: self.timing.rewind)
        }
    }

    /// Plays the message forward to its current text, folds the tape and closes the menu. The menu starts leaving in
    /// the last 40% of the morph (the bubble heads home, the blur lifts), so the text settles first and the chat is back
    /// right after.
    func close() {
        guard !closing else { return }
        closing = true
        menu.onBackgroundTap = nil
        tape.isUserInteractionEnabled = false
        settle { [weak self] in
            guard let self else { return }
            let back = 0.35 + min(1, abs(CGFloat(self.count - 1) - self.position)) * self.timing.step * 0.4
            self.animate(from: self.bubbleOrigin.y, to: self.menu.sourceBubbleFrame.minY, duration: max(0.14, back * 0.4),
                         delay: back * 0.6, ease: easeInOut) { [weak self] y in self?.bubbleOrigin.y = y }
            DispatchQueue.main.asyncAfter(deadline: .now() + back * 0.6) { [weak self] in
                self?.menu.fadeOutBackground(duration: back * 0.4 + 0.15)
            }
            if self.reduceMotion {
                UIView.animate(withDuration: 0.2) { self.tape.alpha = 0 }
            } else {
                // The tape folds back into the needle, the way it came out.
                self.animate(from: self.tape.unfold, to: 0, duration: 0.32, ease: { $0 }) { [weak self] v in self?.tape.unfold = v }
                UIView.animate(withDuration: 0.12, delay: 0.2, options: [.curveEaseOut]) { self.tape.alpha = 0 }
            }
            self.jump(to: self.count - 1, duration: back) { [weak self] in
                guard let self else { return }
                self.finish()
                self.menu.dismiss()
                self.onClosed?()
            }
        }
    }

    private func finish() {
        stopLink()
        menu.menuPanel.infoRow?.alpha = 1
        morph.removeFromSuperview()
        messageView.textView.isHidden = false
        let date = messageView.dateLabel
        date.frame = savedDate.frame
        date.text = savedDate.text
        date.textAlignment = savedDate.alignment
        let bubble = messageView.bubbleView
        // Already home (see `close`): `dismiss()` has nothing left to move.
        bubble.frame = CGRect(origin: menu.sourceBubbleFrame.origin, size: layouts[count - 1].bubbleSize)
        messageView.backgroundView.frame = bubble.bounds
        tape.removeFromSuperview()
    }

    // MARK: The tape

    private var dragStart: CGFloat = 0
    /// A drag that began while a jump was playing waits for it to land (`settle`); meanwhile the finger's travel and a
    /// release are kept here.
    private var dragPending = false
    private var pendingTravel: CGFloat = 0
    private var pendingRelease: CGFloat?

    private func hookTape() {
        tape.onDragBegan = { [weak self] in
            guard let self else { return }
            guard self.jump != nil else {
                self.cancelTime()
                self.arrivedForward = false
                self.dragStart = self.position
                return
            }
            self.dragPending = true
            self.pendingTravel = 0
            self.pendingRelease = nil
            self.settle { [weak self] in
                guard let self else { return }
                self.dragPending = false
                self.arrivedForward = false
                // The tape carries on from the version the jump landed on, as far as the finger has moved since.
                self.dragStart = self.position - self.pendingTravel
                if let velocity = self.pendingRelease {
                    self.pendingRelease = nil
                    self.release(velocity: velocity)
                }
            }
        }
        tape.onDrag = { [weak self] travel in
            guard let self else { return }
            if self.dragPending {
                self.pendingTravel = travel
                return
            }
            let raw = self.dragStart + travel
            self.position = clamp(raw, 0, CGFloat(self.count - 1))
            // Past an end the tape gives a little, less and less.
            let over = raw - self.position
            self.tape.overscroll = over * 0.45 / (1 + abs(over) * 0.9)
            self.render()
        }
        tape.onDragEnded = { [weak self] velocity in
            guard let self else { return }
            if self.dragPending {
                self.pendingRelease = velocity
                return
            }
            self.release(velocity: velocity)
        }
        tape.onTap = { [weak self] offset in
            guard let self else { return }
            let target = Int(clamp((self.position + offset).rounded(), 0, CGFloat(self.count - 1)))
            self.settle { [weak self] in
                guard let self, target != Int(self.position.rounded()) else { return }
                self.jump(to: target, duration: 0.25 + Double(min(1, abs(CGFloat(target) - self.position))) * self.timing.step)
            }
        }
    }

    /// The finger lifts: the tape settles on a version on a spring that starts at the finger's speed (`velocity`, in
    /// versions per second). Pulled past an end, it springs back instead.
    private func release(velocity: CGFloat) {
        if tape.overscroll != 0 {
            overscrollSpring = Spring(target: 0, velocity: velocity * 0.45, from: tape.overscroll)
            return
        }
        // A flick carries on a little, then the tape settles on a version.
        let target = clamp((position + velocity * 0.16).rounded(), 0, CGFloat(count - 1))
        cancelTime()
        arrivedForward = false
        settleSpring = Spring(target: target, velocity: velocity, from: position)
    }

    // MARK: Drawing

    private func render() {
        let a: Int, b: Int, p: CGFloat, shownPosition: CGFloat
        if let jump {
            (a, b, p) = jump
            shownPosition = lerp(CGFloat(a), CGFloat(b), easeInOut(jump.p))
        } else {
            let k = Int(position.rounded())
            if arrivedForward, k > 0, abs(position - CGFloat(k)) < 0.0001 {
                (a, b, p) = (k - 1, k, 1)
            } else {
                a = Int(floor(position)).clamped(to: 0 ... count - 2)
                (b, p) = (a + 1, position - CGFloat(a))
            }
            shownPosition = position
        }
        morph.show(layouts, from: a, to: b, progress: p)
        // The bubble resizes with the words: from its top left corner, on the same curve as the words that move.
        let move = easeInOut(clamp((p - 0.2) / 0.6))
        let va = layouts[a], vb = layouts[b]
        let size = CGSize(width: lerp(va.bubbleSize.width, vb.bubbleSize.width, move), height: lerp(va.bubbleSize.height, vb.bubbleSize.height, move))
        let bubble = messageView.bubbleView
        bubble.frame = CGRect(origin: bubbleOrigin, size: size)
        messageView.backgroundView.frame = bubble.bounds
        messageView.backgroundView.layoutIfNeeded()
        // The time follows the bottom right corner and reads as the version on show does in the chat.
        let shown = Int(shownPosition.rounded()).clamped(to: 0 ... count - 1)
        let dateFrame = lerp(va.dateFrame, vb.dateFrame, move)
        let width = max(va.dateFrame.width, vb.dateFrame.width)
        messageView.dateLabel.frame = CGRect(x: dateFrame.maxX - width, y: dateFrame.minY, width: width, height: dateFrame.height)
        // "edited" fades in and out rather than popping (the label is right-aligned, so the time itself stays put).
        let dateText = layouts[shown].dateText
        if messageView.dateLabel.text != dateText {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.15
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            messageView.dateLabel.layer.add(fade, forKey: "dateText")
            messageView.dateLabel.text = dateText
        }
        tape.position = shownPosition
        tape.destination = jump?.b
        onRender?()
    }

    // MARK: Time

    private struct TimeAnimation {
        var from: CGFloat
        var to: CGFloat
        var isJump: Bool
        var start: CFTimeInterval
        var duration: Double
        var ease: (CGFloat) -> CGFloat
        var completion: (() -> Void)?
    }
    private var time: TimeAnimation?

    private struct ValueAnimation {
        var from: CGFloat
        var to: CGFloat
        var start: CFTimeInterval
        var duration: Double
        var ease: (CGFloat) -> CGFloat
        var apply: (CGFloat) -> Void
    }
    private var values: [ValueAnimation] = []
    private var link: CADisplayLink?

    /// A spring towards a version or towards no overscroll: critically damped (response 0.5 s, no bounce), since an
    /// overshoot past a version would flip the morph to the next edit and back.
    private struct Spring {
        var target: CGFloat
        var velocity: CGFloat
        var from: CGFloat
    }
    private var settleSpring: Spring?
    private var overscrollSpring: Spring?
    private var lastFrameTime: CFTimeInterval = 0

    /// Brings a morph in flight to a whole version in 0.15 s along its own path, then runs `action`: a jump keeps its
    /// two texts, a step eases to the nearest version. With nothing in flight, `action` runs now. So an interruption
    /// never swaps the words on show for another edit's in one frame.
    private func settle(then action: @escaping () -> Void) {
        let quick = 0.15
        if let jump, let animation = time, animation.isJump {
            // The same jump, its remaining progress squeezed into `quick` (its progress is linear in time).
            let p = jump.p
            let duration = quick / Double(max(0.001, 1 - p))
            time = TimeAnimation(from: animation.from, to: animation.to, isJump: true,
                                 start: CACurrentMediaTime() - Double(p) * duration, duration: duration,
                                 ease: { $0 }, completion: action)
            return
        }
        if time != nil || settleSpring != nil, abs(position - position.rounded()) > 0.001 {
            tween(to: position.rounded(), duration: quick, ease: easeOut, completion: action)
            return
        }
        action()
    }

    /// Moves through the versions one edit after another, each played in turn.
    func tween(to target: CGFloat, duration: Double, ease: @escaping (CGFloat) -> CGFloat = easeInOut, completion: (() -> Void)? = nil) {
        cancelTime()
        arrivedForward = false
        time = TimeAnimation(from: position, to: target, isJump: false, start: CACurrentMediaTime(), duration: max(0.001, duration), ease: ease, completion: completion)
    }

    /// Goes to a version; across more than one edit, as a single morph between the two texts.
    func jump(to target: Int, duration: Double, completion: (() -> Void)? = nil) {
        let from = Int((jump.map { lerp(CGFloat($0.a), CGFloat($0.b), easeInOut($0.p)) } ?? position).rounded())
        if abs(target - from) <= 1 {
            cancelTime()
            position = CGFloat(from)
            tween(to: CGFloat(target), duration: duration, completion: completion)
            return
        }
        cancelTime()
        arrivedForward = false
        jump = (from, target, 0)
        time = TimeAnimation(from: CGFloat(from), to: CGFloat(target), isJump: true, start: CACurrentMediaTime(), duration: max(0.001, duration), ease: { $0 }, completion: completion)
    }

    /// For the demo: one step, awaited.
    func play(to target: Int, duration: Double) async {
        await withCheckedContinuation { continuation in
            tween(to: CGFloat(target), duration: duration, completion: { continuation.resume() })
        }
    }

    private func cancelTime() {
        if let jump {
            position = lerp(CGFloat(jump.a), CGFloat(jump.b), easeInOut(jump.p))
            self.jump = nil
        }
        time = nil
        settleSpring = nil
        overscrollSpring = nil
    }

    private func animate(from: CGFloat, to: CGFloat, duration: Double, delay: Double = 0, ease: @escaping (CGFloat) -> CGFloat, apply: @escaping (CGFloat) -> Void) {
        apply(from)
        values.append(ValueAnimation(from: from, to: to, start: CACurrentMediaTime() + delay, duration: duration, ease: ease, apply: apply))
    }

    private func startLink() {
        let link = CADisplayLink(target: DisplayLinkTarget { [weak self] in self?.frame() }, selector: #selector(DisplayLinkTarget.tick))
        // ProMotion: the morph runs at the rate of the springs around it (needs CADisableMinimumFrameDurationOnPhone).
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        render()
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    private func frame() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(1.0 / 30, max(1.0 / 240, lastFrameTime == 0 ? 1.0 / 60 : now - lastFrameTime)))
        lastFrameTime = now
        if var spring = settleSpring {
            let side = position - spring.target
            (position, spring.velocity) = stepSpring(position, spring.velocity, to: spring.target, dt: dt)
            // Never past the version: stop on it.
            let crossed = side != 0 && (position - spring.target) * side <= 0
            if crossed || (abs(position - spring.target) < 0.0005 && abs(spring.velocity) < 0.01) {
                position = spring.target
                settleSpring = nil
                arrivedForward = spring.target > spring.from && spring.target == spring.target.rounded()
                render()
                if arrivedForward { morph.flashInserted() }
            } else {
                settleSpring = spring
            }
        }
        if var spring = overscrollSpring {
            let side = tape.overscroll
            var value = tape.overscroll
            (value, spring.velocity) = stepSpring(value, spring.velocity, to: 0, dt: dt)
            if side != 0 && value * side <= 0 || (abs(value) < 0.0005 && abs(spring.velocity) < 0.01) {
                tape.overscroll = 0
                overscrollSpring = nil
            } else {
                tape.overscroll = value
                overscrollSpring = spring
            }
        }
        values = values.filter { animation in
            let q = clamp(CGFloat((now - animation.start) / animation.duration))
            animation.apply(lerp(animation.from, animation.to, animation.ease(q)))
            return q < 1
        }
        if var animation = time {
            let q = clamp(CGFloat((now - animation.start) / animation.duration))
            if animation.isJump {
                jump?.p = q
            } else {
                position = lerp(animation.from, animation.to, animation.ease(q))
            }
            if q >= 1 {
                if animation.isJump {
                    jump = nil
                    position = animation.to
                }
                let forward = animation.to > animation.from && !animation.isJump
                time = nil
                arrivedForward = forward && animation.to == animation.to.rounded()
                render()
                if arrivedForward { morph.flashInserted() }
                let completion = animation.completion
                animation.completion = nil
                completion?()
                return
            }
        }
        render()
    }
}

/// One step of a critically damped spring (response 0.5 s: ω = 2π / 0.5, damping 2ω), semi-implicit Euler.
private func stepSpring(_ x: CGFloat, _ v: CGFloat, to target: CGFloat, dt: CGFloat) -> (CGFloat, CGFloat) {
    let omega: CGFloat = 2 * .pi / 0.5
    let a = -omega * omega * (x - target) - 2 * omega * v
    let v2 = v + a * dt
    return (x + v2 * dt, v2)
}

/// CADisplayLink keeps its target strongly; this breaks the cycle.
private final class DisplayLinkTarget: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func tick() { action() }
}
