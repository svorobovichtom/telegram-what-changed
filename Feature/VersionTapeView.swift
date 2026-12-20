import UIKit
import TelegramShell

/// The versions of a message as a tape across the screen under it, on the blurred chat with no backing, like the tape
/// Voice Scrub lays a voice message out on: a long tick per version, three short ones between, a fixed needle in the
/// middle, and over it a glass pill with the version on show and its time. Dragging the tape sideways moves through
/// the versions, older to the left; a tap on a tick goes to it.
///
/// The view only draws `position` (0 = the original, count − 1 = the current text) and reports the finger; the
/// feature owns time and the morph.
@MainActor
final class VersionTapeView: UIView {
    struct Version {
        let name: String
        let time: String
    }

    static let height: CGFloat = 100
    /// Points between two versions.
    static let spacing: CGFloat = 62
    private static let minorTicks = 3

    var versions: [Version] = [] { didSet { rebuild() } }
    /// Where the tape is, in versions; may run past the ends while the finger pulls (`overscroll`).
    var position: CGFloat = 0 { didSet { setNeedsLayout() } }
    /// How far past an end the tape is pulled, in versions, after the rubber band.
    var overscroll: CGFloat = 0 { didSet { setNeedsLayout() } }
    /// 0…1 while the tape opens: the ticks run out from the needle to the edges, the needle grows, the pill comes.
    var unfold: CGFloat = 1 { didSet { setNeedsLayout() } }
    /// While the message jumps across several versions in one morph, the pill names where it is going rather than
    /// rolling through every version on the way.
    var destination: Int? { didSet { setNeedsLayout() } }

    var onDragBegan: (() -> Void)?
    /// The finger's travel since the drag began, in versions (positive: towards newer).
    var onDrag: ((CGFloat) -> Void)?
    /// The drag ended with this velocity, in versions per second.
    var onDragEnded: ((CGFloat) -> Void)?
    /// A tap on the tape, this many versions from the needle.
    var onTap: ((CGFloat) -> Void)?

    private let active: UIColor
    private let inactive: UIColor
    private let track = UIView()
    private let trackMask = CAGradientLayer()
    private var ticks: [(layer: CALayer, at: CGFloat, major: Bool)] = []
    private let needle = UIView()
    private let needleDot = UIView()
    private let pill: GlassView
    private let pillLabel = UILabel()
    private let tick = UISelectionFeedbackGenerator()
    private var shown: Int?
    private var lastShowTime: CFTimeInterval = 0
    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    private let nameFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
    private let timeFont = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
    private let primary: UIColor
    private let secondary: UIColor

    init(theme: Theme) {
        // The tape's colours are Voice Scrub's: what has been passed in white at night and in the accent by day, the
        // rest white @0.34 / black @0.26 (VoiceScrubFeature.swift:203-204).
        active = theme.isDark ? .white : theme.accent
        inactive = theme.isDark ? UIColor(white: 1, alpha: 0.34) : UIColor(white: 0, alpha: 0.26)
        primary = theme.isDark ? .white : .black
        secondary = primary.withAlphaComponent(0.5)
        pill = GlassView(tint: theme.glassTint)
        super.init(frame: .zero)

        track.layer.mask = trackMask
        // The ticks fade out towards the screen's edges.
        trackMask.startPoint = CGPoint(x: 0, y: 0.5)
        trackMask.endPoint = CGPoint(x: 1, y: 0.5)
        trackMask.colors = [UIColor.clear, .black, .black, .clear].map(\.cgColor)
        trackMask.locations = [0, 0.16, 0.84, 1]
        addSubview(track)
        needle.backgroundColor = active
        needle.layer.cornerRadius = 1.5
        needle.layer.anchorPoint = CGPoint(x: 0.5, y: 1)
        addSubview(needle)
        needleDot.backgroundColor = active
        needleDot.layer.cornerRadius = 4.5
        addSubview(needleDot)
        pill.cornerRadius = 15
        pillLabel.textAlignment = .center
        pill.contentView.addSubview(pillLabel)
        pill.clipsToBounds = true
        addSubview(pill)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        ticks.forEach { $0.layer.removeFromSuperlayer() }
        ticks = []
        for i in versions.indices {
            let major = CALayer()
            major.cornerRadius = 1.5
            track.layer.addSublayer(major)
            ticks.append((major, CGFloat(i), true))
            guard i < versions.count - 1 else { continue }
            for k in 1 ... Self.minorTicks {
                let minor = CALayer()
                minor.cornerRadius = 1
                minor.opacity = 0.6
                track.layer.addSublayer(minor)
                ticks.append((minor, CGFloat(i) + CGFloat(k) / CGFloat(Self.minorTicks + 1), false))
            }
        }
        shown = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width, center = width / 2
        track.frame = CGRect(x: 0, y: 42, width: width, height: 48)
        trackMask.frame = track.bounds
        let visible = position + overscroll
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in ticks {
            let dx = (t.at - visible) * Self.spacing
            // Ticks grow as they pass the needle.
            let near = exp(-pow(dx / 56, 2))
            // On open they run out from the needle to the edges.
            let out = easeOut(clamp(unfold * 1.7 - abs(dx) / center * 0.75))
            let height = (t.major ? 22 * (1 + 0.8 * near) : 9 * (1 + 0.6 * near)) * out
            let w: CGFloat = t.major ? 3 : 2
            t.layer.frame = CGRect(x: center + dx - w / 2, y: track.bounds.height - 6 - height, width: w, height: height)
            // The part already passed is lit, like the played part of a voice message.
            t.layer.backgroundColor = (t.at <= position + 0.001 ? active : inactive).cgColor
            if t.major { t.layer.opacity = Float(0.7 + 0.3 * near) }
        }
        CATransaction.commit()

        let grow = easeOut(clamp(unfold / 0.6))
        needle.bounds = CGRect(x: 0, y: 0, width: 3, height: 50)
        needle.center = CGPoint(x: center, y: 90)
        needle.transform = CGAffineTransform(scaleX: 1, y: max(0.001, grow))
        needleDot.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
        needleDot.center = CGPoint(x: center, y: 90)
        needleDot.alpha = grow

        let index = (destination ?? Int(position.rounded())).clamped(to: 0 ... max(0, versions.count - 1))
        if !versions.isEmpty, index != shown { show(index) }
        let pillIn = easeOut(clamp((unfold - 0.25) / 0.6))
        pill.alpha = pillIn
        let size = pill.bounds.size
        pill.center = CGPoint(x: center, y: 4 + size.height / 2)
        if pill.layer.animation(forKey: "bump") == nil {
            let scale = 0.85 + 0.15 * pillIn
            pill.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    /// The pill takes the new version's name and time: the label rolls up (forward) or down, the pill eases to its new
    /// width and gives a small bump, the needle's dot clicks, and the phone ticks.
    private func show(_ index: Int) {
        let previous = shown
        shown = index
        let version = versions[index]
        let text = NSMutableAttributedString(string: version.name, attributes: [.font: nameFont, .foregroundColor: primary])
        text.append(NSAttributedString(string: "  " + version.time, attributes: [.font: timeFont, .foregroundColor: secondary]))
        let width = ceil(text.size().width) + 26
        guard let previous, unfold > 0.9 else {
            lastShowTime = CACurrentMediaTime()
            pillLabel.attributedText = text
            pill.bounds = CGRect(x: 0, y: 0, width: width, height: 30)
            pillLabel.frame = pill.bounds
            return
        }
        // A version that comes less than 0.2 s after the last one (a fast flick) swaps the label with a quick fade and no
        // bump, so rolls don't stack into two labels and the bump doesn't restart on every tick.
        let now = CACurrentMediaTime()
        let fast = now - lastShowTime < 0.2
        lastShowTime = now
        pillLabel.layer.removeAnimation(forKey: "roll")
        let transition = CATransition()
        if reduceMotion {
            // Reduce Motion: the label swaps by fading, no roll.
            transition.type = .fade
            transition.duration = 0.15
            transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        } else if fast {
            transition.type = .fade
            transition.duration = 0.1
            transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        } else {
            transition.type = .push
            transition.subtype = index > previous ? .fromTop : .fromBottom
            transition.duration = 0.24
            transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
        }
        pillLabel.layer.add(transition, forKey: "roll")
        pillLabel.attributedText = text
        UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.pill.bounds = CGRect(x: 0, y: 0, width: width, height: 30)
            self.pillLabel.frame = self.pill.bounds
        }
        if !fast && !reduceMotion {
            let bump = CAKeyframeAnimation(keyPath: "transform.scale")
            bump.values = [1, 1.06, 1]
            bump.keyTimes = [0, 0.4, 1]
            bump.duration = 0.26
            pill.layer.add(bump, forKey: "bump")
        }
        if !reduceMotion, !fast || needleDot.layer.animation(forKey: "click") == nil {
            let click = CAKeyframeAnimation(keyPath: "transform.scale")
            click.values = [1, 1.8, 1]
            click.keyTimes = [0, 0.4, 1]
            click.duration = 0.3
            needleDot.layer.add(click, forKey: "click")
        }
        tick.selectionChanged()
    }

    /// Where the pill sits once the tape is open, in this view's coordinates (as `layoutSubviews` places it).
    var pillRestFrame: CGRect {
        let size = pill.bounds.size
        return CGRect(x: bounds.midX - size.width / 2, y: 4, width: size.width, height: size.height)
    }

    // MARK: Finger

    private var lastTranslation: CGFloat = 0

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let x = pan.translation(in: self).x
        switch pan.state {
        case .began:
            tick.prepare()
            onDragBegan?()
            onDrag?(-x / Self.spacing)
        case .changed:
            onDrag?(-x / Self.spacing)
        case .ended, .cancelled, .failed:
            onDragEnded?(-pan.velocity(in: self).x / Self.spacing)
        default:
            break
        }
    }

    @objc private func handleTap(_ tap: UITapGestureRecognizer) {
        onTap?((tap.location(in: self).x - bounds.width / 2) / Self.spacing)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point) && unfold > 0.5
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(range.upperBound, max(range.lowerBound, self)) }
}
