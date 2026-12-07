import SwiftUI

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

/// What a page's draggable parts report to the sheet: the finger's travel and where it would coast to.
struct SheetDragHandler {
    var changed: (CGFloat) -> Void
    var ended: (_ translation: CGFloat, _ predicted: CGFloat) -> Void
}

extension EnvironmentValues {
    @Entry var sheetDrag: SheetDragHandler? = nil
    /// The detent the enclosing game sheet rests at, for pages that lay out differently when minimised.
    @Entry var sheetDetent: SheetDetent = .half
}

extension View {
    /// Lets this part of a page drag the sheet. Pages put it on their headers, not on scrolling
    /// content, so a scroll never fights the sheet. Buttons inside still take taps.
    func sheetDraggable() -> some View { modifier(SheetDraggable()) }
}

private struct SheetDraggable: ViewModifier {
    @Environment(\.sheetDrag) private var drag
    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            // Global space: the sheet moves under the finger, so local translation would feed back.
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { g in drag?.changed(g.translation.height) }
                .onEnded { g in drag?.ended(g.translation.height, g.predictedEndTranslation.height) })
    }
}

/// A bottom sheet that is always on screen, laid over the game. Unlike a system sheet it never
/// blocks the map: everything above it stays live, so the character can walk while the sheet is up.
///
/// Built for smoothness: the sheet is laid out once at full height and only ever moved with an
/// offset, so dragging and settling never lay its pages out again. Whoever changes `detent`, with or
/// without an animation, the sheet glides there itself on a spring that carries on the finger's speed.
/// The keyboard never resizes it; pages get the keyboard as bottom padding instead.
struct GameSheet<Content: View, Accessory: View>: View {
    @Binding var detent: SheetDetent
    /// Space the sheet can grow into, from the bottom safe area up to the top safe area.
    var available: CGFloat
    /// Height when minimised, above the home indicator.
    var peekHeight: CGFloat
    /// Below the sheet: the home indicator area, so the cover fraction counts it.
    var bottomInset: CGFloat = 0
    /// How much of the screen the sheet covers, 0...1, as it moves. Called during drags: keep it cheap.
    var onCover: (Float) -> Void = { _ in }
    @ViewBuilder var content: Content
    /// Floating controls that ride on the sheet's top edge, and fade out as it reaches full height.
    @ViewBuilder var accessory: Accessory

    /// The visible height. Animated directly; nothing else depends on it, so moving it is cheap.
    @State private var shown: CGFloat?
    @State private var keyboard: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var grabberHeight: CGFloat { 22 }

    func height(_ d: SheetDetent) -> CGFloat {
        switch d {
        case .peek: min(peekHeight, available)
        case .half: max(min(peekHeight, available), (available * 0.48).rounded())
        case .full: max(0, available - 8)
        }
    }

    private var full: CGFloat { height(.full) }
    private var visible: CGFloat { shown ?? height(detent) }

    /// Rubber-band past either end instead of stopping dead.
    private func banded(_ h: CGFloat) -> CGFloat {
        let lo = height(.peek), hi = full
        if h < lo { return lo - (lo - h) * 0.25 }
        if h > hi { return hi + (h - hi) * 0.12 }
        return h
    }

    var body: some View {
        let fade = max(0, min(1, (full - visible) / 60))
        VStack(spacing: 0) {
            grabber
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .environment(\.sheetDetent, detent)
                // Scroll views can reach their last rows above the off-screen part and the keyboard.
                // Set once per resting height, never animated, so it costs one layout per move.
                .safeAreaPadding(.bottom, max(0, full - height(detent)) + max(0, keyboard - bottomInset))
                .animation(nil, value: detent)
                .animation(nil, value: keyboard)
        }
        .frame(height: full, alignment: .top)
        .frame(maxWidth: .infinity)
        // Cut at the visible edge, so the next card never shows under the home indicator. A mask
        // only redraws as it moves; the content inside is not laid out again.
        .mask(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                .frame(height: max(0, min(full, visible)))
        }
        .background(alignment: .top) {
            // Taller than the sheet, so the home indicator area and an over-pull stay filled.
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                .fill(SheetColour.background)
                .frame(height: full + bottomInset + 200)
                .shadow(color: .black.opacity(0.16), radius: 12, y: -2)
        }
        .overlay(alignment: .top) {
            accessory
                .alignmentGuide(.top) { $0[.bottom] + 8 }
                .opacity(fade)
                .allowsHitTesting(fade > 0.5)
                .accessibilityHidden(fade < 0.5)
        }
        .offset(y: full - visible)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .environment(\.sheetDrag, SheetDragHandler(changed: dragChanged, ended: dragEnded))
        .onChange(of: detent) { _, d in glide(to: d, velocity: 0) }
        .onChange(of: available) { _, _ in if shown != nil { shown = height(detent) } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = UIScreen.main.bounds.height
            keyboard = max(0, screen - end.minY)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = 0 }
        .onAppear { report(height(detent)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gameSheet")
    }

    /// The handle. Draggable, a tap steps through the heights, and assistive tech gets the same
    /// as an adjustable control.
    private var grabber: some View {
        Button { step(detent == .full ? -2 : 1) } label: {
            Capsule().fill(SheetColour.grabber).frame(width: 40, height: 5)
                .frame(maxWidth: .infinity, minHeight: Self.grabberHeight)
        }
        .buttonStyle(.plain)
        .sheetDraggable()
        .accessibilityLabel("Sheet")
        .accessibilityValue(detent.name)
        .accessibilityHint("Swipe up or down to resize.")
        .accessibilityAdjustableAction { d in
            switch d {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("sheetGrabber")
    }

    private func step(_ by: Int) {
        detent = SheetDetent(rawValue: max(0, min(2, detent.rawValue + by))) ?? detent
    }

    // MARK: Motion

    @State private var dragStart: CGFloat?

    private func dragChanged(_ translation: CGFloat) {
        let start = dragStart ?? visible
        if dragStart == nil { dragStart = start }
        let h = banded(start - translation)
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { shown = h }
        report(h)
    }

    /// Picks the detent nearest to where the flick would carry the sheet, and keeps its speed.
    private func dragEnded(_ translation: CGFloat, _ predicted: CGFloat) {
        let start = dragStart ?? visible
        dragStart = nil
        let target = start - (translation + (predicted - translation) * 0.7)
        let next = SheetDetent.allCases.min { abs(height($0) - target) < abs(height($1) - target) } ?? detent
        // Points per second, from how far the flick would coast.
        let speed = -(predicted - translation) * 4
        if next == detent { glide(to: next, velocity: speed) } else {
            pendingVelocity = speed             // onChange glides, carrying this speed
            detent = next
        }
    }

    @State private var pendingVelocity: CGFloat = 0

    private func glide(to d: SheetDetent, velocity: CGFloat) {
        let target = height(d), from = visible
        let v = velocity != 0 ? velocity : pendingVelocity
        pendingVelocity = 0
        report(target)
        if reduceMotion || abs(target - from) < 0.5 { shown = target; return }
        // SwiftUI's spring takes speed relative to the distance left to travel.
        let relative = v / (target - from)
        withAnimation(.interpolatingSpring(.smooth(duration: 0.38, extraBounce: 0.04), initialVelocity: relative)) {
            shown = target
        }
    }

    private func report(_ h: CGFloat) {
        let screen = available + bottomInset + 60       // the top safe area is close enough
        onCover(Float(min(1, max(0, (h + bottomInset) / screen))))
    }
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
