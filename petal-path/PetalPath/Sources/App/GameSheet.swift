import SwiftUI
import UIKit

/// The three resting heights of the game sheet. It never closes: at `peek` it still shows one row,
/// so search, the trip in progress or whatever the game puts there is always a thumb away.
enum SheetDetent: Int, CaseIterable, Comparable {
    case peek, half, full

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var name: String {
        switch self {
        case .peek: "Minimised"
        case .half: "Half height"
        case .full: "Full height"
        }
    }
}

/// The sheet's own colours: the game's cream by day and a warm cocoa by night, so it reads as part of
/// the game rather than a system panel. System colours inside it (secondary text, fills) still adapt.
enum SheetColour {
    static let background = Color(uiColor: adaptiveColour(light: (0.98, 0.95, 0.89), dark: (0.15, 0.12, 0.10),
                                                          lightHigh: (1, 1, 1), darkHigh: (0.05, 0.04, 0.03)))
    static let card = Color(uiColor: adaptiveColour(light: (1, 0.99, 0.96), dark: (0.22, 0.18, 0.15),
                                                    lightHigh: (1, 1, 1), darkHigh: (0.12, 0.10, 0.08)))
    static let grabber = Color(uiColor: adaptiveColour(light: (0.29, 0.20, 0.14), dark: (0.98, 0.95, 0.89))).opacity(0.3)
}

enum SheetMetrics {
    /// The handle strip at the top of the sheet.
    static let grabberHeight: CGFloat = 22
}

// MARK: SwiftUI entry point

/// A map-style bottom sheet that is always on screen. The map behind it stays live.
///
/// The sheet is UIKit, not a SwiftUI gesture: a `UIPanGestureRecognizer` drives it and
/// coordinates with the `UIScrollView` inside the page, the way Apple Maps' sheet does. A drag on
/// any part of the sheet moves it. At full height the list scrolls, and once the list is back at its
/// top, pulling further down moves the sheet again, all in one gesture. The map, the page and the
/// accessory are SwiftUI views inside hosting controllers. The page is laid out once at full height
/// and only moved, so a drag never lays it out again.
struct GameSheet<Background: View, Content: View, Accessory: View>: UIViewControllerRepresentable {
    @Binding var detent: SheetDetent
    /// Height when minimised, above the tab bar or home indicator.
    var peekHeight: CGFloat
    var middleFraction: CGFloat
    var fill: UIColor
    /// Hosting controllers don't inherit the SwiftUI environment, so the tint is passed in.
    var tint: Color
    @ViewBuilder var background: Background
    @ViewBuilder var content: Content
    /// A floating control that rides on the sheet's top edge at the leading side, and fades out as the
    /// sheet reaches full height.
    @ViewBuilder var accessory: Accessory

    func makeUIViewController(context: Context) -> SheetController {
        let c = SheetController(detent: detent, peekHeight: peekHeight, fill: fill)
        update(c)
        return c
    }

    func updateUIViewController(_ c: SheetController, context: Context) {
        update(c)
        c.peekHeight = peekHeight
        c.fill = fill
        if c.detent != detent { c.move(to: detent, velocity: 0) }
    }

    private func update(_ c: SheetController) {
        c.middleFraction = middleFraction
        let binding = $detent
        c.onDetent = { d in if binding.wrappedValue != d { binding.wrappedValue = d } }
        c.backgroundHost.rootView = AnyView(background.tint(tint))
        c.contentHost.rootView = AnyView(SheetPage(layout: c.layout, content: content).tint(tint))
        c.accessoryHost.rootView = AnyView(accessory.tint(tint))
        c.accessoryChanged()
    }
}

/// What the page needs from the sheet: space at the bottom for the off-screen part and the keyboard,
/// so a scroll view can reach its last rows. It changes once per resting height, never during a drag.
final class SheetLayout: ObservableObject {
    @Published var bottomPadding: CGFloat = 0
}

private struct SheetPage<Content: View>: View {
    @ObservedObject var layout: SheetLayout
    var content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaPadding(.bottom, layout.bottomPadding)
            .animation(nil, value: layout.bottomPadding)
    }
}

// MARK: UIKit sheet

final class SheetController: UIViewController, UIGestureRecognizerDelegate {
    private(set) var detent: SheetDetent
    var middleFraction: CGFloat = 0.48 { didSet { if middleFraction != oldValue { settleIfIdle() } } }
    var peekHeight: CGFloat { didSet { if peekHeight != oldValue { settleIfIdle() } } }
    var fill: UIColor { didSet { shadowView.backgroundColor = fill; clipView.backgroundColor = fill } }
    var onDetent: (SheetDetent) -> Void = { _ in }

    let layout = SheetLayout()
    let backgroundHost = UIHostingController(rootView: AnyView(EmptyView()))
    let contentHost = UIHostingController(rootView: AnyView(EmptyView()))
    let accessoryHost = UIHostingController(rootView: AnyView(EmptyView()))

    /// The fill and shadow. A fixed size that only moves, so its shadow path never changes.
    private let shadowView = UIView()
    /// Clips the page at the sheet's visible bottom edge, so nothing shows through the tab bar.
    private let clipView = UIView()
    private let grabber = SheetGrabberView()
    private let pan = UIPanGestureRecognizer()

    /// The visible height of the sheet, measured up from the bottom safe area.
    private var visible: CGFloat = 0
    private var keyboard: CGFloat = 0
    private var dragging = false
    private var animating = false

    // Scroll coordination for the current touch.
    private var scrollView: UIScrollView?
    private var lockingScroll = false
    private var offsetObservation: NSKeyValueObservation?

    init(detent: SheetDetent, peekHeight: CGFloat, fill: UIColor) {
        self.detent = detent
        self.peekHeight = peekHeight
        self.fill = fill
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Geometry

    private var bottomLine: CGFloat { view.bounds.height - view.safeAreaInsets.bottom }
    private var available: CGFloat { max(0, bottomLine - view.safeAreaInsets.top) }
    private var full: CGFloat { max(0, available - 8) }

    private func height(_ d: SheetDetent) -> CGFloat {
        let peek = min(peekHeight, available)
        switch d {
        case .peek: return peek
        case .half: return max(peek, (available * middleFraction).rounded())
        case .full: return full
        }
    }

    /// Rubber-band past either end instead of stopping dead.
    private func banded(_ h: CGFloat) -> CGFloat {
        let lo = height(.peek), hi = full
        if h < lo { return lo - (lo - h) * 0.25 }
        if h > hi { return hi + (h - hi) * 0.12 }
        return h
    }

    // MARK: Setup

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        embed(backgroundHost, in: view)
        backgroundHost.view.backgroundColor = .clear
        backgroundHost.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        shadowView.backgroundColor = fill
        shadowView.layer.cornerRadius = 28
        shadowView.layer.cornerCurve = .continuous
        shadowView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.16
        shadowView.layer.shadowRadius = 12
        shadowView.layer.shadowOffset = CGSize(width: 0, height: -2)
        view.addSubview(shadowView)

        clipView.backgroundColor = fill
        clipView.clipsToBounds = true
        clipView.layer.cornerRadius = 28
        clipView.layer.cornerCurve = .continuous
        clipView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        clipView.accessibilityIdentifier = "gameSheet"
        view.addSubview(clipView)

        grabber.onStep = { [weak self] by in self?.step(by) }
        clipView.addSubview(grabber)

        embed(contentHost, in: clipView)
        contentHost.view.backgroundColor = .clear
        // The sheet supplies the page's insets itself. Without this, the window's safe area and the
        // keyboard would change as the sheet moves and lay the page out again on every frame.
        contentHost.safeAreaRegions = []
        contentHost.sizingOptions = []

        embed(accessoryHost, in: view)
        accessoryHost.view.backgroundColor = .clear
        accessoryHost.safeAreaRegions = []
        accessoryHost.sizingOptions = []
        grabber.detent = detent

        pan.addTarget(self, action: #selector(handlePan(_:)))
        pan.delegate = self
        clipView.addGestureRecognizer(pan)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(keyboardChanged(_:)),
                       name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        nc.addObserver(self, selector: #selector(keyboardChanged(_:)),
                       name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    private func embed(_ child: UIViewController, in container: UIView) {
        addChild(child)
        container.addSubview(child.view)
        child.didMove(toParent: self)
    }

    private var laidOutSize: CGSize = .zero
    private var laidOutInsets: UIEdgeInsets = .zero

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backgroundHost.view.frame = view.bounds
        let size = view.bounds.size
        guard size != laidOutSize || view.safeAreaInsets != laidOutInsets else { return }
        laidOutSize = size; laidOutInsets = view.safeAreaInsets

        // Fixed-size layers; only their position changes as the sheet moves.
        let w = size.width
        let shadowHeight = full + view.safeAreaInsets.bottom + 200
        shadowView.bounds = CGRect(x: 0, y: 0, width: w, height: shadowHeight)
        shadowView.layer.shadowPath = UIBezierPath(
            roundedRect: shadowView.bounds, byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(width: 28, height: 28)).cgPath
        grabber.frame = CGRect(x: 0, y: 0, width: w, height: SheetMetrics.grabberHeight)
        contentHost.view.frame = CGRect(x: 0, y: SheetMetrics.grabberHeight, width: w,
                                        height: max(0, full - SheetMetrics.grabberHeight))
        if !dragging { visible = height(detent) }
        accessoryChanged()
        place(visible)
        updatePagePadding()
    }

    /// Positions everything for a visible height. Cheap: frames only, no SwiftUI layout.
    private func place(_ h: CGFloat) {
        visible = h
        let top = bottomLine - h
        let w = view.bounds.width
        shadowView.frame.origin = CGPoint(x: 0, y: top)
        clipView.frame = CGRect(x: 0, y: top, width: w, height: max(0, h))

        let a = accessorySize
        let x = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? w - 16 - a.width : 16
        accessoryHost.view.frame = CGRect(x: x, y: top - 8 - a.height, width: a.width, height: a.height)
        let fade = max(0, min(1, (full - h) / 60))
        accessoryHost.view.alpha = fade
        accessoryHost.view.isUserInteractionEnabled = fade > 0.5
        accessoryHost.view.accessibilityElementsHidden = fade < 0.5
    }

    private var accessorySize: CGSize = .zero

    /// Measures the accessory after SwiftUI changes it. A small view, measured off the drag path.
    func accessoryChanged() {
        guard isViewLoaded, view.bounds.width > 0 else { return }
        let fit = accessoryHost.sizeThatFits(in: CGSize(width: view.bounds.width - 32, height: 200))
        guard fit != accessorySize else { return }
        accessorySize = fit
        if !dragging && !animating { place(visible) }
    }

    private func updatePagePadding() {
        let pad = max(0, full - height(detent)) + max(0, keyboard - view.safeAreaInsets.bottom)
        guard layout.bottomPadding != pad else { return }
        // Not during a SwiftUI update pass.
        DispatchQueue.main.async { [layout] in layout.bottomPadding = pad }
    }

    // MARK: Moving

    /// Glides to a detent on a spring that carries the finger's speed (points per second, up positive).
    func move(to d: SheetDetent, velocity: CGFloat) {
        guard !dragging else { return }
        let changed = d != detent
        detent = d
        grabber.detent = d
        updatePagePadding()
        if changed { onDetent(d) }
        guard isViewLoaded, view.window != nil else { visible = height(d); return }

        let target = height(d)
        let distance = target - visible
        if UIAccessibility.isReduceMotionEnabled || abs(distance) < 0.5 {
            place(target); return
        }
        let relative = abs(distance) > 1 ? max(-40, min(40, velocity / distance)) : 0
        animating = true
        UIView.animate(springDuration: 0.42, bounce: 0.06, initialSpringVelocity: relative,
                       delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.place(target)
        } completion: { _ in
            self.animating = false
        }
    }

    private func settleIfIdle() {
        guard isViewLoaded, !dragging else { return }
        updatePagePadding()
        let target = height(detent)
        if abs(target - visible) > 0.5 {
            UIView.animate(springDuration: 0.3, bounce: 0) { self.place(target) }
        }
    }

    private func step(_ by: Int) {
        move(to: SheetDetent(rawValue: max(0, min(2, detent.rawValue + by))) ?? detent, velocity: 0)
    }

    /// Catches an in-flight spring where it is on screen, so a finger can grab the moving sheet.
    private func stopAnimation() {
        guard animating, let shown = clipView.layer.presentation()?.frame.minY else { return }
        for layer in [shadowView.layer, clipView.layer, accessoryHost.view.layer] { layer.removeAllAnimations() }
        animating = false
        place(bottomLine - shown)
    }

    // MARK: Gestures

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === pan { scrollView = nil }
        return true
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pan else { return true }
        let v = pan.velocity(in: view)
        return abs(v.y) >= abs(v.x)     // horizontal carousels keep their swipes
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        guard g === pan, let sv = other.view as? UIScrollView, other === sv.panGestureRecognizer,
              sv.isDescendant(of: clipView) else { return false }
        let vertical = sv.alwaysBounceVertical
            || sv.contentSize.height > sv.bounds.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom
        let horizontalOnly = sv.contentSize.width > sv.bounds.width + 1 && !vertical
        if !horizontalOnly, scrollView == nil || sv.isDescendant(of: scrollView!) { scrollView = sv }
        return true
    }

    private func scrollTop(_ sv: UIScrollView) -> CGFloat { -sv.adjustedContentInset.top }

    private func lock(_ on: Bool) {
        lockingScroll = on
        guard on, let sv = scrollView else { return }
        let top = scrollTop(sv)
        if sv.contentOffset.y != top { sv.contentOffset.y = top }
        if offsetObservation == nil {
            // The scroll view's own pan runs alongside ours; hold its content still while the sheet moves.
            offsetObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
                guard let self, self.lockingScroll else { return }
                let top = self.scrollTop(sv)
                if abs(sv.contentOffset.y - top) > 0.01 { sv.contentOffset.y = top }
            }
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            stopAnimation()
            dragging = true
            g.setTranslation(.zero, in: view)
        case .changed:
            let dy = g.translation(in: view).y
            g.setTranslation(.zero, in: view)
            var moveSheet = true
            if let sv = scrollView {
                let atTop = sv.contentOffset.y <= scrollTop(sv) + 0.5
                if visible > full + 0.5 { moveSheet = true }                    // pulled past the top
                else if visible >= full - 0.5 { moveSheet = dy > 0 && atTop }   // full: the list scrolls
                else { moveSheet = true }
            }
            lock(moveSheet && scrollView != nil)
            if moveSheet {
                var h = banded(visible - dy)
                if scrollView != nil && dy < 0 { h = min(h, full) }             // the list takes over at the top
                place(h)
            }
        case .ended, .cancelled, .failed:
            dragging = false
            let velocity = -g.velocity(in: view).y
            if lockingScroll, let sv = scrollView {
                // Our sheet took this flick; stop the list coasting off with it.
                DispatchQueue.main.async { sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: self.scrollTop(sv)), animated: false) }
            }
            let sheetOwned = lockingScroll || scrollView == nil || visible < full - 0.5 || visible > full + 0.5
            lockingScroll = false
            offsetObservation = nil
            scrollView = nil
            guard sheetOwned else { return }
            let projected = visible + velocity * 0.18
            var next = SheetDetent.allCases.min { abs(height($0) - projected) < abs(height($1) - projected) } ?? detent
            // A clear flick always goes at least one step its way.
            if abs(velocity) > 600, next == nearest(visible) {
                let dir = velocity > 0 ? 1 : -1
                next = SheetDetent(rawValue: max(0, min(2, next.rawValue + dir))) ?? next
            }
            move(to: next, velocity: velocity)
        default:
            break
        }
    }

    private func nearest(_ h: CGFloat) -> SheetDetent {
        SheetDetent.allCases.min { abs(height($0) - h) < abs(height($1) - h) } ?? detent
    }

    // MARK: Keyboard

    @objc private func keyboardChanged(_ n: Notification) {
        guard let window = view.window else { return }
        var kb: CGFloat = 0
        if n.name != UIResponder.keyboardWillHideNotification,
           let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            let local = view.convert(end, from: window.screen.coordinateSpace)
            kb = max(0, view.bounds.maxY - local.minY)
        }
        guard kb != keyboard else { return }
        keyboard = kb
        updatePagePadding()
    }
}

/// The handle: a tap steps through the heights, and assistive tech gets an adjustable control.
private final class SheetGrabberView: UIView {
    var onStep: (Int) -> Void = { _ in }
    var detent: SheetDetent = .half { didSet { accessibilityValue = detent.name } }
    private let pill = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let base = adaptiveColour(light: (0.29, 0.20, 0.14), dark: (0.98, 0.95, 0.89))
        pill.backgroundColor = UIColor { base.resolvedColor(with: $0).withAlphaComponent(0.3) }
        pill.layer.cornerRadius = 2.5
        addSubview(pill)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityLabel = "Sheet"
        accessibilityHint = "Swipe up or down to resize."
        accessibilityTraits = .adjustable
        accessibilityIdentifier = "sheetGrabber"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = CGRect(x: (bounds.width - 40) / 2, y: (bounds.height - 5) / 2, width: 40, height: 5)
    }

    @objc private func tapped() { onStep(detent == .full ? -2 : 1) }
    override func accessibilityIncrement() { onStep(1) }
    override func accessibilityDecrement() { onStep(-1) }
}

/// A page title row with an optional round close button, matching the trip sheet's.
struct SheetHeader<Trailing: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.title2, design: .rounded, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// The round close button every page uses.
struct SheetCloseButton: View {
    var label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.body.weight(.bold)).foregroundStyle(.secondary)
                .frame(width: 36, height: 36).background(.fill.tertiary, in: Circle())
                .frame(width: 44, height: 44).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
