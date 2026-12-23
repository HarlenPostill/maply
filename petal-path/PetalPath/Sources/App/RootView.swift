import SwiftUI
import MapKit

enum AppTab: Hashable { case play, routes, search }

/// Two states in native tabs: Play, the 3D game, and Routes, step-free walking directions on Maply's
/// survey data. Search is the tab bar's search role and fills in the destination. A trip in progress
/// rides above the tab bar in both.
struct RootView: View {
    @StateObject private var state = GameState()
    @StateObject private var trip = TripPlanner.live()
    @StateObject private var locator = TripLocator()
    @State private var tab = AppTab.play
    @State private var profileOpen = false
    @State private var searching = false
    @AppStorage(MobilityKey.pace) private var pace = MobilityMode.manualChair.defaultPace

    private var snapshot: TripLocationSnapshot { locator.snapshot(state.tripLocation) }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Play", systemImage: "sparkles", value: AppTab.play) {
                PlayView(state: state, showTrip: { tab = .routes })
            }
            Tab("Routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath", value: AppTab.routes) {
                RoutesView(planner: trip, state: state, locator: locator,
                           playRoute: { tab = .play }, search: { tab = .search },
                           openProfile: { profileOpen = true })
            }
            Tab(value: AppTab.search, role: .search) {
                SearchTab(planner: trip, snapshot: { snapshot }, chosen: { tab = .routes })
            }
        }
        .tabBarMinimizeBehavior(.never)
        // On the TabView, so the search tab expands into the tab bar's own field.
        .searchable(text: $trip.query, isPresented: $searching, prompt: TripCopy.searchPrompt(.destination))
        .textInputAutocapitalization(.words).autocorrectionDisabled()
        .modifier(TripAccessoryModifier(planner: trip, pace: pace, hidden: tab == .routes, open: { tab = .routes }))
        .tint(tab == .play ? RouteColour.rose : RouteColour.route)
        .sheet(isPresented: $profileOpen) { MobilityProfileView() }
        .onChange(of: trip.gameRoute, initial: true) { _, r in state.route = r }
        .onChange(of: tab, initial: true) { _, t in
            // Location is read only while planning is on screen.
            if t == .play { locator.stop() } else { locator.start(); trip.activate(with: snapshot) }
            searching = t == .search
        }
        .alert("Location is off", isPresented: $state.locationBlocked) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Stay in Sydney", role: .cancel) {}
        } message: {
            Text("Enable location in Settings or explore Sydney instead.")
        }
        #if DEBUG
        .task {
            try? await Task.sleep(for: .seconds(1))     // let the scene publish a position first
            trip.applyLaunchHooks(snapshot)
            if trip.isOpen { tab = .routes }
        }
        #endif
    }
}

// MARK: Play

/// The game, full screen, with its controls in glass over it.
struct PlayView: View {
    @ObservedObject var state: GameState
    var showTrip: () -> Void
    @State private var dragStart: (yaw: Float, pitch: Float)?
    @State private var zoomStart: Float?

    var body: some View {
        ZStack {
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

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
        }
        .sheet(isPresented: $state.settingsOpen) {
            SettingsView(state: state) { state.settingsOpen = false }
                .padding(.top, 20)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationBackground(SheetColour.background)
        }
        .onChange(of: state.settingsOpen, initial: true) { _, open in state.sheetCover = open ? 0.5 : 0 }
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 8) {
            if !state.settingsOpen {
                VStack(alignment: .leading, spacing: 6) {
                    if let street = state.street {
                        Pill(text: street, weight: .bold).accessibilityIdentifier("street")
                    }
                }
            }
            Spacer()
            if let route = state.route, !state.settingsOpen {
                DestinationPointer(state: state, route: route, action: showTrip)
            }
        }
        .padding(.horizontal, 16).padding(.top, 6)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if let notice = state.mapNotice ?? state.error { Pill(text: notice, weight: .semibold) }
            HStack(alignment: .bottom) {
                if !state.settingsOpen { Joystick(state: state) }
                Spacer()
                VStack(alignment: .trailing, spacing: 10) {
                    if state.useMyLocation && state.wandering {
                        Button { state.returnToFix = true } label: {
                            Label("Back to me", systemImage: "scope").font(.system(.subheadline, design: .rounded, weight: .semibold))
                                .frame(minHeight: 36)
                        }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("backToMe")
                    }
                    Button { state.useMyLocation.toggle() } label: {
                        Image(systemName: state.useMyLocation ? "location.fill" : "building.2.fill")
                            .font(.title3).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel(state.useMyLocation ? "Back to Sydney" : "Use my location")
                    .accessibilityIdentifier("locationMode")
                    Button { state.settingsOpen = true } label: {
                        Image(systemName: "tshirt.fill").font(.title3).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel("Wardrobe and settings").accessibilityIdentifier("settings")
                    Link(destination: MapAttribution.copyright) {
                        Text(MapAttribution.text).font(.system(size: 11, weight: .medium, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .foregroundStyle(ink).background(cream.opacity(0.85), in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("attribution")
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 8)
        }
    }
}

// MARK: Routes

/// The routing state: a full-screen Apple map of the surveyed area and the trip, with the planning
/// sheet over it. The sheet sits above the tab bar and never blocks the map.
struct RoutesView: View {
    @ObservedObject var planner: TripPlanner
    @ObservedObject var state: GameState
    @ObservedObject var locator: TripLocator
    var playRoute: () -> Void
    var search: () -> Void
    var openProfile: () -> Void
    @State private var camera = MapCameraPosition.automatic
    @State private var focus: RouteFocus?
    @State private var listTarget: ListTarget?
    @State private var detent = SheetDetent.half
    @AppStorage(MobilityKey.mode) private var mode = MobilityMode.manualChair.rawValue
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    private var snapshot: TripLocationSnapshot { locator.snapshot(state.tripLocation) }
    private var home: Bool { planner.destination == nil && planner.editing == nil }

    private var peekHeight: CGFloat {
        let row: CGFloat = home ? 70 : planner.editing == nil ? 57 : 66
        return SheetMetrics.grabberHeight + row * min(textScale, 1.8)
    }

    var body: some View {
        GeometryReader { geo in
            // Keep the map visible on entry and make room for the route actions after selection.
            let middle: CGFloat = home ? 0.45 : 0.66
            let sheetTop = detent == .peek ? peekHeight : (geo.size.height * middle).rounded()
            GameSheet(detent: $detent, peekHeight: peekHeight, middleFraction: middle, fill: .systemGroupedBackground,
                      tint: RouteColour.route) {
                TripMainMap(planner: planner, origin: planner.displayOrigin(snapshot), camera: $camera, focus: focus,
                            alwaysLight: state.alwaysLightTripMap,
                            selectLeg: { id in
                                listTarget = ListTarget(leg: id)
                                if detent == .peek { detent = .half }
                            },
                            showRoute: { focus = nil })
                    .safeAreaPadding(.bottom, sheetTop)
            } content: {
                Group {
                    if home {
                        RoutesHome(planner: planner, helpMap: planner.helpMap, search: search,
                                   openProfile: openProfile,
                                   openGap: { g in planner.openGap(g, with: snapshot) })
                    } else {
                        TripPanel(planner: planner, state: state, locator: locator, detent: $detent,
                                  focusOnMap: { f in
                                      focus = f
                                      if detent == .full { detent = .half }
                                  },
                                  listTarget: listTarget, playRoute: playRoute, openProfile: openProfile)
                    }
                }
                .id(home)
            } accessory: {
                profileButton
            }
            .ignoresSafeArea()
        }
        .onChange(of: typeSize) { _, size in
            if size.isAccessibilitySize && detent == .half { detent = .full }
        }
        .onChange(of: planner.editing) { _, field in
            // The destination is typed in the Search tab, in the tab bar's own field.
            if field == .destination { search(); return }
            if field != nil || typeSize.isAccessibilitySize { detent = .full } else if detent == .full { detent = .half }
        }
        .onChange(of: planner.phase) { _, phase in
            focus = nil
            switch phase {
            case .preview, .fallback: detent = typeSize.isAccessibilitySize ? .full : .half
            default: break
            }
        }
        .onChange(of: planner.destination) { _, d in
            guard d != nil else { return }
            if typeSize.isAccessibilitySize { detent = .full }
            else if detent == .peek { detent = .half }
        }
    }

    /// Who the route is for, floating on the sheet's top edge.
    private var profileButton: some View {
        Button(action: openProfile) {
            Image(systemName: (MobilityMode(rawValue: mode) ?? .manualChair).icon)
                .font(.title3).frame(width: 36, height: 36)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle)
        .accessibilityLabel("Mobility profile")
    }
}

/// The Routes sheet with no trip: where to, who for, and places that still need mapping.
struct RoutesHome: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var planner: TripPlanner
    @ObservedObject var helpMap: HelpMapList
    var search: () -> Void
    var openProfile: () -> Void
    var openGap: (HelpMapGap) -> Void
    @AppStorage(MobilityKey.mode) private var mode = MobilityMode.manualChair.rawValue
    @AppStorage(MobilityKey.slopeLimit) private var slopeLimit = 8.33

    var body: some View {
        VStack(spacing: 0) {
            Button(action: search) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("Where to?").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .font(.body)
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(.fill.tertiary, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16).padding(.bottom, 12)
            .accessibilityLabel("Where to?").accessibilityHint("Search for a destination.")
            .accessibilityIdentifier("planTrip")

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HomeSection(title: "Travelling as") {
                        let m = MobilityMode(rawValue: mode) ?? .manualChair
                        Button(action: openProfile) {
                            PanelRow(icon: m.icon, colour: RouteColour.route, title: m.title,
                                     detail: "Slope limit \(RouteStats.percent(slopeLimit))", chevron: true)
                        }
                        .buttonStyle(.plain)
                        .background(RouteColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    if !helpMap.gaps.isEmpty {
                        HomeSection(title: TripCopy.helpMapTitle) {
                            Text(TripCopy.helpMapIntro).font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            VStack(spacing: 0) {
                                ForEach(Array(helpMap.gaps.enumerated()), id: \.element.id) { i, g in
                                    if i > 0 { Divider().padding(.leading, 56) }
                                    Button { openGap(g) } label: {
                                        PanelRow(icon: "mappin.and.ellipse", colour: olive, title: g.name, detail: g.reason, chevron: true)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) { helpMap.remove(g.id) } label: { Label("Remove", systemImage: "trash") }
                                    }
                                    .accessibilityAction(named: "Remove") { helpMap.remove(g.id) }
                                    .accessibilityIdentifier("helpMapGap")
                                }
                            }
                            .background(RouteColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                    }
                    HomeSection(title: "Slope key") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                            key("Gentle", RouteColour.gentle)
                            key("Moderate", RouteColour.moderate)
                            key("Steep", RouteColour.steep)
                            key("No data", RouteColour.noData)
                        }
                        .font(.footnote.weight(.medium))
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func key(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 5) { Capsule().fill(c).frame(width: 18, height: 6); Text(t) }
    }
}

// MARK: Search

/// The search tab: the tab bar's own field types the destination; results come from Apple Maps.
struct SearchTab: View {
    @ObservedObject var planner: TripPlanner
    var snapshot: () -> TripLocationSnapshot
    var chosen: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if !planner.suggestions.isEmpty {
                    Section {
                        ForEach(planner.suggestions) { s in
                            Button {
                                Task {
                                    await planner.select(s)
                                    if planner.editing == nil { chosen() }
                                }
                            } label: {
                                PanelRow(icon: "mappin", colour: .red, title: s.title,
                                         detail: s.subtitle.isEmpty ? nil : s.subtitle, busy: planner.resolving == s.id)
                            }
                            .buttonStyle(.plain)
                            .disabled(planner.resolving != nil)
                            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        }
                    } header: {
                        // Apple's terms want Apple Maps search results shown with an Apple map.
                        PlaceMap(region: planner.searchRegion, coverage: planner.coverage, height: 120)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .padding(.bottom, 8)
                            .accessibilityHidden(true)
                    } footer: {
                        Text(TripCopy.appleMapsCredit)
                    }
                } else {
                    if !planner.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Section { status }
                    } else if planner.destination == nil {
                        PlaceMap(region: planner.searchRegion, coverage: planner.coverage, height: 190)
                            .listRowInsets(EdgeInsets())
                            .accessibilityHidden(true)
                    }
                    if let d = planner.destination {
                        Section("Current trip") {
                            Button(action: chosen) {
                                PanelRow(icon: "figure.roll", colour: RouteColour.route, title: d.name, detail: d.address, chevron: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Search")
        }
        .onAppear {
            planner.activate(with: snapshot())
            if planner.editing != .destination { planner.beginEditing(.destination) }
        }
        .onDisappear { if planner.editing == .destination { planner.endEditing() } }
    }

    @ViewBuilder private var status: some View {
        let q = planner.query.trimmingCharacters(in: .whitespaces)
        switch planner.searchStatus {
        case .idle:
            Text(q.count < 2 ? TripCopy.searchHint : "Searching…").foregroundStyle(.secondary)
        case .searching:
            HStack(spacing: 8) { ProgressView(); Text("Searching…") }.foregroundStyle(.secondary)
        case .done:
            Text(TripCopy.noResults).foregroundStyle(.secondary)
        case .failed(let e):
            VStack(alignment: .leading, spacing: 6) {
                Text(TripCopy.searchFailure(e)).foregroundStyle(.secondary)
                if e != .notFound { Button(TripCopy.tryAgain) { planner.retrySearch() } }
            }
        }
    }
}

// MARK: Trip accessory

/// The trip in progress, above the tab bar in both tabs, like Music's now playing.
struct TripAccessory: View {
    @ObservedObject var planner: TripPlanner
    var pace: Double
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "figure.roll").font(.body.weight(.semibold)).foregroundStyle(RouteColour.route)
                VStack(alignment: .leading, spacing: 0) {
                    Text(planner.destination.map { "To \($0.name)" } ?? "Plan a trip")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tripAccessory")
    }

    private var detail: String {
        switch planner.phase {
        case .preview(let p):
            let s = RouteStats(p)
            return "\(s.minutes(pace: pace)) min · \(TripCopy.distance(s.metres))" + (s.maxGrade.map { " · max \(RouteStats.percent($0))" } ?? "")
        case .fallback(let f): return TripCopy.fallbackTitle(f.tier) + " · not checked"
        case .planning: return TripCopy.planning
        case .failed: return "Couldn't plan a route"
        case .choosing: return planner.destination == nil ? "Search in Routes" : "Ready to plan"
        }
    }
}

private struct TripAccessoryModifier: ViewModifier {
    @ObservedObject var planner: TripPlanner
    var pace: Double
    var hidden: Bool
    var open: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: planner.destination != nil && !hidden) {
                TripAccessory(planner: planner, pace: pace, open: open)
            }
        } else {
            content.tabViewBottomAccessory {
                TripAccessory(planner: planner, pace: pace, open: open)
            }
        }
    }
}

// MARK: Mobility profile

/// Who the person travels as. Saved on this device only. Routing still plans for a manual wheelchair
/// whatever is chosen here; the slope limit and pace change what route cards highlight and estimate.
struct MobilityProfileView: View {
    @AppStorage(MobilityKey.mode) private var mode = MobilityMode.manualChair.rawValue
    @AppStorage(MobilityKey.slopeLimit) private var slopeLimit = 8.33
    @AppStorage(MobilityKey.pace) private var pace = MobilityMode.manualChair.defaultPace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Travelling as", selection: $mode) {
                        ForEach(MobilityMode.allCases) { m in Label(m.title, systemImage: m.icon).tag(m.rawValue) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                    .onChange(of: mode) { _, m in pace = (MobilityMode(rawValue: m) ?? .manualChair).defaultPace }
                } header: { Text("Travelling as") }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Slope limit")
                            Spacer()
                            Text(RouteStats.percent(slopeLimit)).monospacedDigit().foregroundStyle(RouteColour.grade(slopeLimit))
                        }
                        Slider(value: $slopeLimit, in: 3...12, step: 0.5)
                            .accessibilityLabel("Slope limit")
                            .accessibilityValue(RouteStats.percent(slopeLimit))
                        GradeStrip(grade: GradeMetres(gentle: 5, moderate: 3.33, steep: 3.67), height: 6)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Pace")
                            Spacer()
                            Text(String(format: "%.1f km/h", pace)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: $pace, in: 1.5...6, step: 0.1)
                            .accessibilityLabel("Pace")
                            .accessibilityValue(String(format: "%.1f kilometres per hour", pace))
                    }
                } footer: {
                    Text("These settings change alerts and time estimates. Routes still use the manual wheelchair profile.")
                }
            }
            .navigationTitle("Mobility profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
