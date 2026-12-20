import UIKit

/// What holding a message opens in Telegram: the chat blurs and dims, the bubble stays where it was (moving only as far
/// as the menu needs), the reactions sit above it and the actions below.
/// Sources: ContextControllerExtractedPresentationNode.swift (the layout), ContextControllerActionsStackNode.swift (the
/// menu), ChatInterfaceStateContextMenus.swift (the items and the "edited" row), ReactionContextNode.swift (the
/// reactions). Timings and the dim are the send menu's (`SendMenuView`), the same context controller.
///
/// The bubble shown is the message's own `bubbleView`, lifted out of the chat into this view for as long as the menu is
/// up, so a concept can change it in place. A concept can also put views into `featureContainer` (over the dim, under
/// the bubble), hide the reactions and the actions with `setOptionsHidden`, give the "edited" row an action
/// (`menuPanel.setInfoAction`) and take over a tap on the background (`onBackgroundTap`).
@MainActor
public final class MessageContextMenuView: UIView {
    public let messageView: MessageView
    public let theme: Theme
    /// Called once the menu is gone and the bubble is back in its message.
    public var onDismissed: (() -> Void)?
    /// When set, a tap on the background calls this instead of dismissing: a concept that has changed the bubble can
    /// put it back first, then call `dismiss()`.
    public var onBackgroundTap: (() -> Void)?

    public let backgroundView = UIVisualEffectView(effect: nil)
    private let dimView = UIView()
    public let featureContainer = PassthroughView()
    /// Holds the lifted bubble.
    public let bubbleHost = UIView()
    public let reactionsPanel: MessageReactionsPanel
    public let menuPanel: MessageMenuPanel

    /// The bubble's frame in the chat, in this view's coordinates, and where it sits with the menu up.
    public let sourceBubbleFrame: CGRect
    public private(set) var bubbleFrame: CGRect = .zero
    /// How far everything moved up so the menu fits (negative: down, so the reactions clear the top).
    public private(set) var shift: CGFloat = 0
    public let safeInsets: UIEdgeInsets
    public private(set) var optionsHidden = false
    private var sourceFrameInMessage: CGRect = .zero

    public init(frame: CGRect, messageView: MessageView, theme: Theme, safeAreaInsets insets: UIEdgeInsets) {
        self.messageView = messageView
        self.theme = theme
        self.safeInsets = insets
        sourceFrameInMessage = messageView.bubbleView.frame
        sourceBubbleFrame = messageView.convert(messageView.bubbleView.frame, to: nil)
        reactionsPanel = MessageReactionsPanel(theme: theme)
        let message = messageView.message
        menuPanel = MessageMenuPanel(theme: theme, info: message.editDate.map { MessageMenuPanel.editedText($0) }, actions: [
            .init(title: "Reply", icon: Graphics.asset("TGMenuReplyIcon")),
            .init(title: "Copy", icon: Graphics.asset("TGMenuCopyIcon")),
            .init(title: "Pin", icon: Graphics.asset("TGMenuPinIcon")),
            .init(title: "Forward", icon: Graphics.asset("TGMenuForwardIcon")),
            .init(title: "Select", icon: Graphics.asset("TGMenuSelectIcon")),
        ])
        super.init(frame: frame)

        backgroundView.frame = bounds
        addSubview(backgroundView)
        // contextMenu.dimColor: 000000 @0.6 dark, 000A26 @0.2 day (DefaultDark/DayPresentationTheme).
        dimView.backgroundColor = theme.isDark ? UIColor(white: 0, alpha: 0.6) : UIColor(red: 0, green: 10 / 255, blue: 38 / 255, alpha: 0.2)
        dimView.frame = bounds
        addSubview(dimView)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(backgroundTapped)))
        featureContainer.frame = bounds
        addSubview(featureContainer)
        bubbleHost.frame = bounds
        bubbleHost.isUserInteractionEnabled = false
        addSubview(bubbleHost)
        addSubview(reactionsPanel)
        addSubview(menuPanel)
        menuPanel.onAction = { [weak self] _ in self?.dismiss() }
        layout()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private var menuTarget: CGRect = .zero
    private var reactionsTarget: CGRect = .zero

    private func layout() {
        let bubble = sourceBubbleFrame
        // The rounded body (the bubble minus its tail column): the menu and the reactions line up with it.
        let body = messageView.message.isOutgoing
            ? CGRect(x: bubble.minX, y: bubble.minY, width: bubble.width - Metrics.tailWidth, height: bubble.height)
            : CGRect(x: bubble.minX + Metrics.tailWidth, y: bubble.minY, width: bubble.width - Metrics.tailWidth, height: bubble.height)
        let menuSize = menuPanel.sizeThatFits(.zero)
        var menuX = messageView.message.isOutgoing ? body.maxX - menuSize.width : body.minX
        menuX = min(max(menuX, 11), bounds.width - 11 - menuSize.width)
        var menu = CGRect(x: menuX, y: bubble.maxY + 7, width: menuSize.width, height: menuSize.height)
        let reactionsSize = reactionsPanel.sizeThatFits(.zero)
        var reactionsX = messageView.message.isOutgoing ? body.maxX + 4 - reactionsSize.width : body.minX - 4
        reactionsX = min(max(reactionsX, 11), bounds.width - 11 - reactionsSize.width)
        var reactions = CGRect(x: reactionsX, y: bubble.minY - 8 - reactionsSize.height, width: reactionsSize.width, height: reactionsSize.height)
        // Everything moves up when the menu would run below the safe area, and down when the reactions would run
        // above it (ContextControllerExtractedPresentationNode: the content keeps clear of both edges).
        let bottom = bounds.height - safeInsets.bottom - 8, top = safeInsets.top + 8
        shift = max(0, menu.maxY - bottom)
        if reactions.minY - shift < top { shift = reactions.minY - top }
        menu.origin.y -= shift
        reactions.origin.y -= shift
        bubbleFrame = bubble.offsetBy(dx: 0, dy: -shift)
        menuTarget = menu
        reactionsTarget = reactions
        menuPanel.bounds = CGRect(origin: .zero, size: menu.size)
        // Grows from the corner nearest the bubble.
        let anchor = CGPoint(x: messageView.message.isOutgoing ? 1 : 0, y: 0)
        menuPanel.layer.anchorPoint = anchor
        menuPanel.layer.position = CGPoint(x: menu.minX + anchor.x * menu.width, y: menu.minY)
        reactionsPanel.frame = reactions
    }

    /// Moves the bubble (and whatever goes with it) to `frame`, e.g. when a concept needs other room than the menu's.
    public func setBubbleFrame(_ frame: CGRect) {
        bubbleFrame = frame
        messageView.bubbleView.frame = frame
    }

    // MARK: Appear / dismiss

    public func present() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let bubbleView = messageView.bubbleView
        bubbleView.frame = sourceBubbleFrame
        bubbleHost.addSubview(bubbleView)
        dimView.alpha = 0
        menuPanel.alpha = 0
        menuPanel.transform = CGAffineTransform(scaleX: 0.001, y: 0.001)
        // .spring(0.42) for the screen (the bezier); the menu's scale is a real spring, damping 104, stiffness 900,
        // mass 5 (ChatSendMessageContextScreen.swift:1292-1294, the same controller).
        Motion.spring(0.42) {
            self.backgroundView.effect = UIBlurEffect(style: self.theme.isDark ? .dark : .light)
            self.dimView.alpha = 1
            bubbleView.frame = self.bubbleFrame
        }
        UIView.animate(withDuration: 0.2) { self.menuPanel.alpha = 1 }
        let spring = UIViewPropertyAnimator(duration: 0.5, timingParameters: UISpringTimingParameters(mass: 5, stiffness: 900, damping: 104, initialVelocity: .zero))
        spring.addAnimations { self.menuPanel.transform = .identity }
        spring.startAnimation()
        reactionsPanel.animateIn()
    }

    public func dismiss() {
        isUserInteractionEnabled = false
        let bubbleView = messageView.bubbleView
        Motion.spring(0.4) {
            self.backgroundView.effect = nil
            self.dimView.alpha = 0
            bubbleView.frame = self.sourceBubbleFrame
            self.menuPanel.alpha = 0
            self.menuPanel.transform = CGAffineTransform(scaleX: 0.001, y: 0.001)
            self.reactionsPanel.alpha = 0
            self.reactionsPanel.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
            self.featureContainer.alpha = 0
        } completion: { _ in
            // The bubble goes back into the chat's window; this window stays up a moment longer with a copy of it, so
            // no frame shows the chat before the bubble has been drawn there again.
            if let cover = bubbleView.snapshotView(afterScreenUpdates: false) {
                cover.frame = bubbleView.frame
                self.bubbleHost.addSubview(cover)
            }
            self.messageView.insertSubview(bubbleView, at: 0)
            bubbleView.frame = self.sourceFrameInMessage
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.onDismissed?() }
        }
    }

    /// Starts fading the blur and the dim before `dismiss()`, for a concept that is still finishing something in the
    /// bubble when the user asks to leave. `dismiss()` then only has the rest to do.
    public func fadeOutBackground(duration: TimeInterval) {
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.backgroundView.effect = nil
            self.dimView.alpha = 0
        }
    }

    /// Hides the reactions and the actions (the bubble stays).
    public func setOptionsHidden(_ hidden: Bool, animated: Bool) {
        guard hidden != optionsHidden else { return }
        optionsHidden = hidden
        let apply = {
            self.menuPanel.alpha = hidden ? 0 : 1
            self.menuPanel.transform = hidden ? CGAffineTransform(scaleX: 0.6, y: 0.6) : .identity
            self.reactionsPanel.alpha = hidden ? 0 : 1
            self.reactionsPanel.transform = hidden ? CGAffineTransform(translationX: 0, y: 8).scaledBy(x: 0.96, y: 0.96) : .identity
        }
        menuPanel.isUserInteractionEnabled = !hidden
        if animated { Motion.spring(0.3, apply) } else { apply() }
    }

    @objc private func backgroundTapped() {
        if let onBackgroundTap { onBackgroundTap() } else { dismiss() }
    }
}

// MARK: - Reactions

/// The quick reactions over the bubble: a glass capsule of 36pt items 8pt apart, 6pt in from its ends, 46pt high, and
/// the button that opens all of them (ReactionContextNode.swift; the same panel as the send menu's effects).
/// Telegram draws each reaction's own animation; here it is the system emoji.
@MainActor
public final class MessageReactionsPanel: UIView {
    private let glass = GlassView()
    private var items: [UIView] = []
    private let expand = UIImageView()
    static let reactions = ["❤️", "👍", "👎", "🔥", "🥰", "👏", "😁"]
    private static let item: CGFloat = 36, spacing: CGFloat = 8, side: CGFloat = 6, height: CGFloat = 46

    init(theme: Theme) {
        super.init(frame: .zero)
        glass.tint = theme.glassTint
        addSubview(glass)
        for reaction in Self.reactions {
            let label = UILabel()
            label.text = reaction
            label.font = .systemFont(ofSize: 29)
            label.textAlignment = .center
            glass.contentView.addSubview(label)
            items.append(label)
        }
        expand.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        expand.tintColor = theme.controlColor.withAlphaComponent(0.6)
        expand.contentMode = .center
        expand.backgroundColor = theme.controlColor.withAlphaComponent(0.08)
        expand.layer.cornerRadius = 15
        glass.contentView.addSubview(expand)
        items.append(expand)
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func sizeThatFits(_ size: CGSize) -> CGSize {
        let n = CGFloat(items.count)
        return CGSize(width: Self.side * 2 + Self.item * n + Self.spacing * (n - 1), height: Self.height)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        glass.cornerRadius = bounds.height / 2
        for (i, view) in items.enumerated() {
            let box = CGRect(x: Self.side + CGFloat(i) * (Self.item + Self.spacing), y: (bounds.height - Self.item) / 2, width: Self.item, height: Self.item)
            view.frame = view === expand ? box.insetBy(dx: 3, dy: 3) : box.insetBy(dx: -4, dy: -4)
        }
    }

    func animateIn() {
        alpha = 0
        UIView.animate(withDuration: 0.15) { self.alpha = 1 }
        for (i, view) in items.enumerated() {
            view.transform = CGAffineTransform(scaleX: 0.01, y: 0.01)
            Motion.spring(0.4, delay: 0.01 + 0.025 * Double(i)) { view.transform = .identity }
        }
    }
}

// MARK: - Menu

/// The actions under the bubble (ContextControllerActionsStackNode.swift): 10pt above the first item and below the
/// last (:996-1020), rows of 44pt with the icon in a 32pt slot at x 20 and the title at x 60, glass with a radius of
/// min(30, h/2) (:1580), 220…240 wide.
/// An edited message's menu starts with "edited today at 14:05" (ChatInterfaceStateContextMenus.swift:2353-2358,
/// `ChatReadReportContextItem` with `.edited`): regular 13.6 (0.8 of 17) in contextMenu.primaryColor, 11pt above and
/// below, the icon (Chat/Message/MenuEditIcon) at x 24, the text at x 60, 250 wide (:3653-3670, :3808-3855), then a
/// separator: a 20pt item with a 1pt line 18pt in from the sides in itemSeparatorColor (ContextControllerActionsStackNode
/// .swift:662-698). Telegram gives that row no action.
@MainActor
public final class MessageMenuPanel: UIView {
    public struct Action {
        public let title: String
        public let icon: UIImage?
        public init(title: String, icon: UIImage?) {
            self.title = title
            self.icon = icon
        }
    }

    static let rowHeight: CGFloat = 44
    static let verticalPadding: CGFloat = 10
    static let infoFont = UIFont.systemFont(ofSize: floor(17 * 0.8))
    static let separatorHeight: CGFloat = 20

    private let theme: Theme
    private let glass = GlassView()
    private let highlightView = UIView()
    private var rows: [(action: Action, view: UIView)] = []
    /// The "edited today at 14:05" row, if the message was edited.
    public let infoRow: UIView?
    private let infoLabel = UILabel()
    private let infoChevron = UIImageView()
    private let separator = UIView()
    private var infoAction: (() -> Void)?
    var onAction: ((Action) -> Void)?

    /// "edited today at 14:05" (Chat_PrivateMessageEditTimestamp_TodayAt).
    static func editedText(_ date: Date) -> String {
        "edited today at \(MessageView.timeFormatter.string(from: date))"
    }

    init(theme: Theme, info: String?, actions: [Action]) {
        self.theme = theme
        infoRow = info == nil ? nil : UIView()
        super.init(frame: .zero)
        glass.tint = theme.glassTint
        addSubview(glass)
        highlightView.backgroundColor = theme.isDark ? UIColor(white: 1, alpha: 0.1) : UIColor(white: 0, alpha: 0.1)
        highlightView.alpha = 0
        glass.contentView.addSubview(highlightView)
        // contextMenu.primaryColor: black in Day, white in Night.
        let primary: UIColor = theme.isDark ? .white : .black
        if let infoRow, let info {
            let icon = UIImageView(image: Graphics.asset("TGMenuEditIcon"))
            icon.tintColor = primary
            icon.sizeToFit()
            icon.tag = 1
            infoRow.addSubview(icon)
            infoLabel.text = info
            infoLabel.font = Self.infoFont
            infoLabel.textColor = primary
            infoRow.addSubview(infoLabel)
            infoChevron.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            infoChevron.tintColor = primary.withAlphaComponent(0.5)
            infoChevron.contentMode = .center
            infoChevron.isHidden = true
            infoRow.addSubview(infoChevron)
            infoRow.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(infoTapped)))
            glass.contentView.addSubview(infoRow)
            // itemSeparatorColor: white @0.15 in Night, 3C3C43 @0.2 in Day.
            separator.backgroundColor = theme.isDark ? UIColor(white: 1, alpha: 0.15) : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.2)
            glass.contentView.addSubview(separator)
        }
        for action in actions {
            let row = UIView()
            let icon = UIImageView(image: action.icon?.withRenderingMode(.alwaysTemplate))
            icon.tintColor = theme.controlColor
            icon.contentMode = .center
            icon.frame = CGRect(x: 20, y: 0, width: 32, height: Self.rowHeight)
            row.addSubview(icon)
            let label = UILabel()
            label.text = action.title
            label.font = .systemFont(ofSize: 17)
            label.textColor = theme.controlColor
            label.sizeToFit()
            label.frame = CGRect(x: 60, y: (Self.rowHeight - label.bounds.height) / 2, width: label.bounds.width, height: label.bounds.height)
            row.addSubview(label)
            row.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:))))
            glass.contentView.addSubview(row)
            rows.append((action, row))
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var infoHeight: CGFloat { infoRow == nil ? 0 : 11 * 2 + ceil(Self.infoFont.lineHeight) }

    public override func sizeThatFits(_ size: CGSize) -> CGSize {
        let titles = rows.compactMap { ($0.view.subviews.last as? UILabel)?.bounds.width }.max() ?? 0
        var width = min(240, max(220, 60 + titles + 18))
        if infoRow != nil { width = 250 }
        let height = Self.verticalPadding * 2 + infoHeight + (infoRow == nil ? 0 : Self.separatorHeight) + Self.rowHeight * CGFloat(rows.count)
        return CGSize(width: width, height: height)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        glass.cornerRadius = min(30, bounds.height / 2)
        var y = Self.verticalPadding
        if let infoRow {
            infoRow.frame = CGRect(x: 0, y: y, width: bounds.width, height: infoHeight)
            if let icon = infoRow.viewWithTag(1) {
                icon.frame.origin = CGPoint(x: 24, y: floor((infoHeight - icon.bounds.height) / 2))
            }
            let chevronWidth: CGFloat = infoChevron.isHidden ? 0 : 24
            infoLabel.frame = CGRect(x: 60, y: 11, width: bounds.width - 60 - 18 - chevronWidth, height: ceil(Self.infoFont.lineHeight))
            infoChevron.frame = CGRect(x: bounds.width - 18 - 16, y: 0, width: 16, height: infoHeight)
            y += infoHeight
            separator.frame = CGRect(x: 18, y: y + floor((Self.separatorHeight - 1) / 2), width: bounds.width - 36, height: 1)
            y += Self.separatorHeight
        }
        for row in rows {
            row.view.frame = CGRect(x: 0, y: y, width: bounds.width, height: Self.rowHeight)
            y += Self.rowHeight
        }
    }

    /// Gives the "edited" row an action: it gets a chevron and highlights when tapped. nil takes it away again.
    public func setInfoAction(_ action: (() -> Void)?) {
        infoAction = action
        infoChevron.isHidden = action == nil
        setNeedsLayout()
    }

    private func highlight(_ frame: CGRect?) {
        guard let frame else { highlightView.alpha = 0; return }
        let rect = frame.insetBy(dx: 10, dy: 0)
        highlightView.frame = rect
        highlightView.layer.cornerRadius = min(20, rect.height / 2)
        highlightView.alpha = 1
    }

    /// What a tap on the "edited" row does, for a scripted demo.
    public func performInfoAction() { infoTapped() }

    @objc private func infoTapped() {
        guard let infoAction, let infoRow else { return }
        highlight(infoRow.frame)
        UIView.animate(withDuration: 0.25, delay: 0.1) { self.highlightView.alpha = 0 }
        infoAction()
    }

    @objc private func rowTapped(_ tap: UITapGestureRecognizer) {
        guard let row = rows.first(where: { $0.view === tap.view }) else { return }
        highlight(row.view.frame)
        if row.action.title == "Copy", let text = (superview as? MessageContextMenuView)?.messageView.message.text {
            UIPasteboard.general.string = text
        }
        onAction?(row.action)
    }
}
