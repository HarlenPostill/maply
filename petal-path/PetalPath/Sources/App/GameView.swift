import SwiftUI
import simd

let cream = Color(red: 0.98, green: 0.95, blue: 0.89)
let ink = Color(red: 0.29, green: 0.20, blue: 0.14)
let olive = Color(red: 0.42, green: 0.42, blue: 0.22)

/// The game map with one always-open sheet over it. The sheet is the whole UI: search and trips,
/// the wardrobe, and whatever the game adds next. Minimised it is a single row, so the world stays in
/// view; the HUD's floating controls ride on its top edge.
struct GameView: View {
    @StateObject private var state = GameState()
    @StateObject private var trip = TripPlanner.live()
    @StateObject private var tripLocator = TripLocator()
    @State private var dragStart: (yaw: Float, pitch: Float)?
    @State private var zoomStart: Float?
    @State private var detent = SheetDetent.peek
    /// Where the sheet was before the wardrobe raised it, to go back on Done.
    @State private var detentBeforeWardrobe: SheetDetent?
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Page { case home, trip, wardrobe }
    private var page: Page { state.settingsOpen ? .wardrobe : trip.isOpen ? .trip : .home }

    /// Enough for each page's minimised row, growing with the text size.
    private var peekHeight: CGFloat {
        let row: CGFloat = switch page {
        case .home: 62
        case .wardrobe: 58
        case .trip: trip.destination != nil && trip.editing == nil ? 57 : 66
        }
        return GameSheet<EmptyView, EmptyView>.grabberHeight + row * min(textScale, 1.8)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            MetalView(state: state)
                .ignoresSafeArea()
                .gesture(DragGesture().onChanged { g in
                    let s = dragStart ?? (state.cameraYaw, state.cameraPitch); dragStart = s
                    state.cameraYaw = s.yaw - Float(g.translation.width) * 0.007
                    state.cameraPitch = min(1.25, max(GameState.lowestPitch, s.pitch + Float(g.translation.height) * 0.003))
                }.onEnded { _ in dragStart = nil })
                .simultaneousGesture(MagnifyGesture().onChanged { g in
                    let s = zoomStart ?? state.cameraDistance; zoomStart = s
                    state.cameraDistance = min(520, max(130, s / Float(g.magnification)))
                }.onEnded { _ in zoomStart = nil })
                .accessibilityHidden(true)

            topHUD

            GeometryReader { geo in
                GameSheet(detent: $detent, available: geo.size.height, peekHeight: peekHeight,
                          bottomInset: geo.safeAreaInsets.bottom,
                          onCover: { [state] in state.sheetCover = $0 }) {
                    pageView
                        .id(page)
                        .transition(.opacity)
                } accessory: {
                    floatingControls
                }
            }
            // The keyboard never resizes the sheet; it pads the page inside instead.
            .ignoresSafeArea(.keyboard)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: page)
        .onChange(of: state.settingsOpen) { _, open in
            if open {
                detentBeforeWardrobe = detent
                detent = .half       // she is framed in the space above it
            } else {
                detent = detentBeforeWardrobe ?? .peek
                detentBeforeWardrobe = nil
            }
        }
        .onChange(of: trip.isOpen) { _, open in if !open { detent = .peek } }
        .onChange(of: trip.gameRoute, initial: true) { _, r in state.route = r }
        .alert("Location is off", isPresented: $state.locationBlocked) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Stay in Sydney", role: .cancel) {}
        } message: {
            Text("Allow Petal Path to use your location to walk where you are.")
        }
        #if DEBUG
        .task {
            if state.settingsOpen { detentBeforeWardrobe = .peek; detent = .half }
            try? await Task.sleep(for: .seconds(1))     // let the scene publish a position first
            trip.applyLaunchHooks(tripLocator.snapshot(state.tripLocation))
        }
        #endif
    }

    @ViewBuilder private var pageView: some View {
        switch page {
        case .wardrobe:
            SettingsView(state: state) { state.settingsOpen = false }
        case .trip:
            TripSheet(planner: trip, state: state, locator: tripLocator, detent: $detent)
        case .home:
            HomeSheet(state: state, helpMap: trip.helpMap,
                      search: {
                          // Start the glide with the tap, not a frame later when the trip page appears.
                          detent = .full
                          trip.open(with: tripLocator.snapshot(state.tripLocation))
                      },
                      wardrobe: { state.settingsOpen = true },
                      openGap: { g in
                          detent = .half
                          trip.openGap(g, with: tripLocator.snapshot(state.tripLocation))
                      })
        }
    }

    /// Street and status along the top, with the trip pointer. Fixed: the sheet slides under it.
    private var topHUD: some View {
        VStack {
            HStack(alignment: .top, spacing: 8) {
                // Out of her face in the dressing room.
                if page != .wardrobe {
                    VStack(alignment: .leading, spacing: 6) {
                        if let street = state.street {
                            Pill(text: street, weight: .bold).accessibilityIdentifier("street")
                        }
                        Pill(text: "\(state.backend) · \(state.fps) fps", weight: .medium).opacity(0.8)
                    }
                }
                Spacer()
                if let route = state.route, page != .wardrobe {
                    DestinationPointer(state: state, route: route) {
                        if !trip.isOpen { trip.open(with: tripLocator.snapshot(state.tripLocation)) }
                        if detent == .peek { detent = .half }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 6)
            Spacer()
        }
    }

    /// The joystick and quick controls. They ride on the sheet's top edge, moving with it for free.
    private var floatingControls: some View {
        VStack(spacing: 12) {
            if let notice = state.mapNotice ?? state.error { Pill(text: notice, weight: .semibold) }
            HStack(alignment: .bottom) {
                if page != .wardrobe { Joystick(state: state) }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    if state.useMyLocation && state.wandering {
                        HUDButton(title: "Back to me", icon: "scope") { state.returnToFix = true }
                            .accessibilityIdentifier("backToMe")
                    }
                    Link(destination: MapAttribution.copyright) {
                        Text(MapAttribution.text).font(.system(size: 11, weight: .medium, design: .rounded))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .foregroundStyle(ink).background(cream.opacity(0.85), in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("attribution")
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

/// Points from the character towards the trip's destination, turning with the camera, the way a
/// game marks an objective off screen. Straight-line distance only: it is not a route or guidance.
struct DestinationPointer: View {
    @ObservedObject var state: GameState
    var route: GameRoute
    var action: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let here = state.characterCoordinate
            let metres = here.distance(to: route.destination)
            let a = Mercator.project(here), b = Mercator.project(route.destination)
            let bearing = atan2(b.x - a.x, a.y - b.y)            // clockwise from north; Mercator y runs south
            let near = metres < 40
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: near ? "sparkles" : "location.north.fill")
                        .font(.body.weight(.bold)).foregroundStyle(cream)
                        .rotationEffect(near ? .zero : .radians(bearing + Double(state.cameraYaw)))
                        .frame(width: 32, height: 32)
                        .background(Color(red: 0.70, green: 0.29, blue: 0.42), in: Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(route.name).font(.system(.caption, design: .rounded, weight: .bold)).lineLimit(1)
                        Text(near ? TripCopy.nearDestination : TripCopy.distance(metres))
                            .font(.system(.caption2, design: .rounded, weight: .semibold)).monospacedDigit()
                            .opacity(0.8)
                    }
                    .foregroundStyle(ink)
                }
                .padding(.leading, 5).padding(.trailing, 12).padding(.vertical, 5)
                .frame(maxWidth: 200, minHeight: 44, alignment: .leading)
                .background(cream.opacity(0.94), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(near ? "\(route.name). \(TripCopy.nearDestination)" : TripCopy.towards(route.name, metres: metres))
            .accessibilityHint("Shows the trip.")
            .accessibilityIdentifier("destinationPointer")
        }
    }
}

struct HUDButton: View {
    let title: String; let icon: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 11)
                .frame(minHeight: 44)
                .foregroundStyle(ink).background(cream.opacity(0.92), in: Capsule())
        }
    }
}

struct Pill: View {
    let text: String; let weight: Font.Weight
    var body: some View {
        Text(text).font(.system(.caption, design: .rounded, weight: weight)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(cream.opacity(0.9), in: Capsule()).foregroundStyle(ink)
    }
}

/// Debug movement control. Writes `state.stick` directly, the scene reads it every frame.
struct Joystick: View {
    @ObservedObject var state: GameState
    @State private var knob = CGSize.zero
    private let radius: CGFloat = 58

    var body: some View {
        ZStack {
            Circle().fill(cream.opacity(0.5)).overlay(Circle().stroke(cream.opacity(0.9), lineWidth: 3))
            Circle().fill(cream).frame(width: 58, height: 58)
                .overlay(Circle().fill(olive.opacity(0.35)).frame(width: 26, height: 26))
                .shadow(color: ink.opacity(0.25), radius: 4, y: 2)
                .offset(knob)
        }
        .frame(width: radius * 2, height: radius * 2)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            var v = SIMD2(Float(g.location.x - radius), Float(g.location.y - radius))
            let l = simd_length(v), r = Float(radius)
            if l > r { v *= r / l }
            knob = CGSize(width: CGFloat(v.x), height: CGFloat(v.y))
            state.stick = SIMD2(v.x, -v.y) / r
        }.onEnded { _ in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { knob = .zero }
            state.stick = .zero
        })
        .accessibilityLabel("Joystick").accessibilityIdentifier("joystick")
    }
}
