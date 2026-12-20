import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import TelegramShell

/// One version of a message, laid out exactly as the chat lays out that text in that bubble: the bubble's size, where
/// the text and the time sit in it, and where every word is. Taken from a bubble the chat lays out off screen
/// (`ChatViewController.detachedMessageView`), so it is the chat's own layout, not an imitation.
struct VersionLayout {
    struct Word {
        let text: String
        /// In the text's coordinates (the bubble's text view).
        let rect: CGRect
    }

    let text: String
    let bubbleSize: CGSize
    let textOrigin: CGPoint
    let dateFrame: CGRect
    let dateText: String
    let words: [Word]

    @MainActor
    init(_ messageView: MessageView) {
        text = messageView.message.text
        bubbleSize = messageView.bubbleFrame.size
        textOrigin = messageView.textView.frame.origin
        dateFrame = messageView.dateLabel.frame
        dateText = MessageView.dateText(for: messageView.message)
        // Words split at spaces, each the union of its characters' rects (UTF-16 indices, as Core Text counts).
        let glyphs = Dictionary(messageView.textView.glyphRects.map { ($0.index, $0.rect) }, uniquingKeysWith: { a, _ in a })
        var words: [Word] = []
        var offset = 0
        for part in text.components(separatedBy: " ") {
            let length = (part as NSString).length
            let rect = (offset ..< offset + length).compactMap { glyphs[$0] }.reduce(CGRect.null) { $0.union($1) }
            if !part.isEmpty, !rect.isNull { words.append(Word(text: part, rect: rect)) }
            offset += length + 1
        }
        self.words = words
    }
}

/// Word-level diff between two versions (longest common subsequence): words kept, removed and added.
enum WordDiff {
    enum Kind { case keep, remove, insert }
    struct Item {
        let kind: Kind
        /// Index in the first version (keep, remove) and in the second (keep, insert).
        let a: Int?
        let b: Int?
    }

    static func items(_ a: [String], _ b: [String]) -> [Item] {
        let n = a.count, m = b.count
        var d = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    d[i][j] = a[i] == b[j] ? d[i + 1][j + 1] + 1 : max(d[i + 1][j], d[i][j + 1])
                }
            }
        }
        var out: [Item] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                out.append(Item(kind: .keep, a: i, b: j)); i += 1; j += 1
            } else if j < m, i == n || d[i][j + 1] >= d[i + 1][j] {
                out.append(Item(kind: .insert, a: nil, b: j)); j += 1
            } else {
                out.append(Item(kind: .remove, a: i, b: nil)); i += 1
            }
        }
        return out
    }
}

/// A word on its way between two versions: drawn as the bubble draws text, with a strike line for when it goes.
final class MorphWordView: UILabel {
    let strike = UIView()

    init(text: String, font: UIFont, color: UIColor, strikeColor: UIColor) {
        super.init(frame: .zero)
        self.text = text
        self.font = font
        textColor = color
        sizeToFit()
        layer.cornerRadius = 5
        // The strike runs through the middle of the x-height, from just before the word to just after it, and is
        // drawn from the left.
        strike.backgroundColor = strikeColor
        strike.layer.cornerRadius = 1
        strike.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        strike.frame = CGRect(x: -1, y: round(bounds.height * 0.54) - 1, width: bounds.width + 2, height: 2)
        addSubview(strike)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The word, blurred, for crossfading with the sharp text: a word grows in out of a blur and softens as it
    /// crumbles, as in the web sketch (blur 6 px in, 4 px out). UIKit has no animatable per-view blur, so the sharp
    /// label and one pre-blurred copy are crossfaded. The copy is rendered off the main thread (Core Image's first
    /// render takes the better part of a second) and cached; until it arrives the word just fades.
    let blurred = UIImageView()
    private static var cache: [String: UIImage] = [:]

    func prepareBlur(radius: CGFloat, color: UIColor) {
        guard let text, !text.isEmpty, let font else { return }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = "\(text)|\(radius)|\(Int(r * 255)),\(Int(g * 255)),\(Int(b * 255)),\(Int(a * 255))|\(font.pointSize)"
        let pad = radius * 2
        blurred.frame = bounds.insetBy(dx: -pad, dy: -pad)
        blurred.alpha = 0
        insertSubview(blurred, belowSubview: strike)
        if let image = Self.cache[key] {
            blurred.image = image
            return
        }
        let size = bounds.size
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        WordBlur.queue.async { [weak self] in
            let image = WordBlur.render(text: text, font: font, color: color, size: size, radius: radius, scale: scale)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let image else { return }
                    Self.cache[key] = image
                    if let self, self.text == text { self.blurred.image = image }
                }
            }
        }
    }
}

/// Renders blurred words off the main thread.
enum WordBlur {
    static let queue = DispatchQueue(label: "concept.what-changed.word-blur", qos: .userInitiated)
    nonisolated(unsafe) private static let context = CIContext()

    /// Pays Core Image's start-up cost early, off the main thread, so the first morph doesn't wait for it.
    static func warmUp() {
        queue.async { _ = render(text: "a", font: .systemFont(ofSize: 17), color: .white, size: CGSize(width: 10, height: 20), radius: 4, scale: 3) }
    }

    nonisolated static func render(text: String, font: UIFont, color: UIColor, size: CGSize, radius: CGFloat, scale: CGFloat) -> UIImage? {
        let pad = radius * 2
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let sharp = UIGraphicsImageRenderer(size: CGSize(width: size.width + pad * 2, height: size.height + pad * 2), format: format).image { _ in
            (text as NSString).draw(at: CGPoint(x: pad, y: pad), withAttributes: [.font: font, .foregroundColor: color])
        }
        guard let input = CIImage(image: sharp) else { return nil }
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = input.clampedToExtent()
        blur.radius = Float(radius * scale)
        guard let output = blur.outputImage?.cropped(to: input.extent),
              let cgImage = context.createCGImage(output, from: input.extent) else { return nil }
        return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    }
}

/// Plays a message's edit as a morph of its words, inside its own bubble: removed words get struck through in red and
/// crumble away, kept words slide to their new places, new words grow in. `progress` 0 is version `a`, 1 is `b`; any
/// two versions can be morphed straight into each other.
@MainActor
final class TextMorphView: UIView {
    struct Timing {
        /// How far apart the removed (and the added) words start, as a share of the morph.
        var stagger: CGFloat = 0.16
    }

    private let font: UIFont
    private let textColor: UIColor
    private let removedColor: UIColor
    private let freshColor: UIColor
    var timing = Timing()

    private struct Token {
        let item: WordDiff.Item
        let view: MorphWordView
        /// 0…1: where among the removed (or added) words this one is, for the stagger.
        let order: CGFloat
        /// A removed word tips one way or the other as it falls.
        let tilt: CGFloat
    }
    private var tokens: [Token] = []
    private var key: (Int, Int)?

    init(font: UIFont, textColor: UIColor, removedColor: UIColor, freshColor: UIColor) {
        self.font = font
        self.textColor = textColor
        self.removedColor = removedColor
        self.freshColor = freshColor
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows the morph from `versions[a]` to `versions[b]` at `progress`.
    func show(_ versions: [VersionLayout], from a: Int, to b: Int, progress p: CGFloat) {
        if key.map({ $0 != (a, b) }) ?? true { build(versions, a, b) }
        let va = versions[a], vb = versions[b]
        let stagger = timing.stagger, span = max(0.2, 0.5 - stagger)
        let move = easeInOut(clamp((p - 0.2) / 0.6))
        // Reduce Motion: words fade and strike where they stand; only the reflow of the kept words still moves.
        let reduce = UIAccessibility.isReduceMotionEnabled
        for token in tokens {
            let view = token.view
            let size = view.bounds.size
            switch token.item.kind {
            case .keep:
                let from = va.words[token.item.a!].rect.origin, to = vb.words[token.item.b!].rect.origin
                view.center = CGPoint(x: lerp(from.x, to.x, move) + size.width / 2, y: lerp(from.y, to.y, move) + size.height / 2)
                view.alpha = 1
                view.transform = .identity
                view.textColor = textColor
                view.strike.transform = CGAffineTransform(scaleX: 0.001, y: 1)
                view.blurred.alpha = 0
            case .remove:
                let origin = va.words[token.item.a!].rect.origin
                let r = clamp((p - token.order * stagger) / span)
                let struck = easeOut(clamp(r / 0.45)), fall = easeInOut(clamp((r - 0.45) / 0.55))
                // Struck and red, then it softens into a blur as it falls, and fades late so the blur shows.
                view.textColor = mix(textColor, removedColor, struck * 0.85).withAlphaComponent(1 - fall)
                view.strike.transform = CGAffineTransform(scaleX: max(0.001, struck), y: 1)
                view.strike.alpha = 1 - fall
                view.blurred.alpha = fall
                view.alpha = 1 - fall * fall
                view.center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2 + (reduce ? 0 : fall * 12))
                view.transform = reduce ? .identity
                    : CGAffineTransform(rotationAngle: fall * token.tilt * .pi / 180).scaledBy(x: 1 - 0.2 * fall, y: 1 - 0.2 * fall)
            case .insert:
                let origin = vb.words[token.item.b!].rect.origin
                let q = easeOut(clamp((p - 0.4 - token.order * stagger * 0.6) / span))
                // A soft smudge first, sharpening as it grows.
                view.alpha = min(1, q * 2.5)
                view.blurred.alpha = 1 - q
                view.center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2 - (reduce ? 0 : (1 - q) * 8))
                let scale = reduce ? 1 : 0.7 + 0.3 * q
                view.transform = CGAffineTransform(scaleX: scale, y: scale)
                view.textColor = textColor.withAlphaComponent(q)
                view.strike.transform = CGAffineTransform(scaleX: 0.001, y: 1)
            }
        }
    }

    /// The words that came in with the last step forward stay lit for a moment, so the eye finds what is new.
    func flashInserted() {
        for token in tokens where token.item.kind == .insert {
            let view = token.view
            view.layer.removeAllAnimations()
            view.backgroundColor = freshColor
            UIView.animate(withDuration: 1.4, delay: 0.1, options: [.curveEaseOut, .allowUserInteraction]) {
                view.backgroundColor = .clear
            }
        }
    }

    private func build(_ versions: [VersionLayout], _ a: Int, _ b: Int) {
        key = (a, b)
        tokens.forEach { $0.view.removeFromSuperview() }
        let va = versions[a], vb = versions[b]
        let items = WordDiff.items(va.words.map(\.text), vb.words.map(\.text))
        let removed = items.filter { $0.kind == .remove }.count, added = items.filter { $0.kind == .insert }.count
        var removedIndex = 0, addedIndex = 0
        tokens = items.map { item in
            let text = item.kind == .insert ? vb.words[item.b!].text : va.words[item.a!].text
            let view = MorphWordView(text: text, font: font, color: textColor, strikeColor: removedColor)
            addSubview(view)
            switch item.kind {
            case .insert: view.prepareBlur(radius: 6, color: textColor)
            case .remove: view.prepareBlur(radius: 4, color: mix(textColor, removedColor, 0.85))
            case .keep: break
            }
            var order: CGFloat = 0, tilt: CGFloat = 0
            switch item.kind {
            case .remove:
                order = removed > 1 ? CGFloat(removedIndex) / CGFloat(removed - 1) : 0
                tilt = (removedIndex % 2 == 0 ? -1 : 1) * CGFloat(4 + (removedIndex * 7) % 6)
                removedIndex += 1
            case .insert:
                order = added > 1 ? CGFloat(addedIndex) / CGFloat(added - 1) : 0
                addedIndex += 1
            case .keep:
                break
            }
            return Token(item: item, view: view, order: order, tilt: tilt)
        }
    }
}

// MARK: - Curves and helpers

func clamp(_ x: CGFloat, _ a: CGFloat = 0, _ b: CGFloat = 1) -> CGFloat { min(b, max(a, x)) }
func lerp(_ a: CGFloat, _ b: CGFloat, _ q: CGFloat) -> CGFloat { a + (b - a) * q }
func lerp(_ a: CGRect, _ b: CGRect, _ q: CGFloat) -> CGRect {
    CGRect(x: lerp(a.minX, b.minX, q), y: lerp(a.minY, b.minY, q), width: lerp(a.width, b.width, q), height: lerp(a.height, b.height, q))
}
func easeInOut(_ q: CGFloat) -> CGFloat { q < 0.5 ? 4 * q * q * q : 1 - pow(-2 * q + 2, 3) / 2 }
func easeOut(_ q: CGFloat) -> CGFloat { 1 - pow(1 - q, 3) }

func mix(_ a: UIColor, _ b: UIColor, _ q: CGFloat) -> UIColor {
    var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
    var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
    a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
    b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
    return UIColor(red: lerp(ar, br, q), green: lerp(ag, bg, q), blue: lerp(ab, bb, q), alpha: lerp(aa, ba, q))
}
