import SwiftUI
import MapKit

/// Trip planning as a page of the game sheet. The route is drawn in the game world itself; Apple maps
/// appear inside the page wherever Apple Maps search results or the whole route are shown, as Apple's
/// terms ask, and a full-screen Apple map opens for a closer look at any leg or warning.
/// `TripPlanner` holds all the state; this only presents it.
struct TripSheet: View {
    @ObservedObject var planner: TripPlanner
    @ObservedObject var state: GameState
    @ObservedObject var locator: TripLocator
    @Binding var detent: SheetDetent
    /// Where on the route the person asked to see, from a warning or a step.
    @State private var focus: RouteFocus?
    @State private var mapOpen = false
    /// The leg a map marker asked the list to show.
    @State private var listTarget: ListTarget?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var snapshot: TripLocationSnapshot { locator.snapshot(state.tripLocation) }

    var body: some View {
        TripPanel(planner: planner, state: state, locator: locator, detent: $detent,
                  focusOnMap: { f in focus = f; mapOpen = true },
                  listTarget: listTarget)
            .fullScreenCover(isPresented: $mapOpen) {
                TripRouteMap(planner: planner, origin: planner.displayOrigin(snapshot), focus: $focus,
                             alwaysLight: state.alwaysLightTripMap,
                             selectLeg: { id in
                                 mapOpen = false
                                 listTarget = ListTarget(leg: id)
                                 if detent == .peek { detent = .half }
                             })
            }
            // The page only exists while trip planning is open, so it owns the trip's location reading.
            .onAppear {
                locator.start()
                if planner.editing != nil || typeSize.isAccessibilitySize { detent = .full }
                else if detent == .peek && planner.destination == nil { detent = .half }
            }
            .onDisappear { locator.stop(); focus = nil; mapOpen = false }
            .onChange(of: planner.editing) { _, field in
                // At accessibility text sizes the sheet stays tall, so the trip is readable without dragging.
                if field != nil || typeSize.isAccessibilitySize { detent = .full } else if detent == .full { detent = .half }
            }
            .onChange(of: planner.phase) { _, phase in
                focus = nil
                // At accessibility text sizes the result opens tall, so it is readable without dragging.
                switch phase {
                case .preview, .fallback: detent = typeSize.isAccessibilitySize ? .full : .half
                default: break
                }
            }
    }
}

/// The full-screen Apple map of the trip, over the game, for looking closely at a leg or a warning.
struct TripRouteMap: View {
    @ObservedObject var planner: TripPlanner
    var origin: TripEndpoint?
    @Binding var focus: RouteFocus?
    var alwaysLight: Bool
    var selectLeg: (Int) -> Void
    @State private var camera = MapCameraPosition.automatic
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TripMainMap(planner: planner, origin: origin, camera: $camera, focus: focus, alwaysLight: alwaysLight,
                    selectLeg: selectLeg, showRoute: { focus = nil })
            .overlay(alignment: .topLeading) {
                Button { dismiss() } label: {
                    Label("Back to game", systemImage: "chevron.down")
                        .font(.body.weight(.semibold)).padding(.horizontal, 6).frame(minHeight: 44)
                }
                .buttonStyle(.glass)
                .padding(.leading, 16).padding(.top, 8)
                .accessibilityIdentifier("closeRouteMap")
            }
            .accessibilityAction(.escape) { dismiss() }
    }
}

struct ListTarget: Equatable {
    var leg: Int
    var id = UUID()
}

/// An opaque sheet when the person turns on Reduce Transparency or Increase Contrast; the system
/// sheet otherwise.
private struct OpaqueSheet: ViewModifier {
    var opaque: Bool
    func body(content: Content) -> some View {
        if opaque { content.presentationBackground(Color(uiColor: .systemBackground)) } else { content }
    }
}

// MARK: Map

/// The full-screen Apple map: the search area, the chosen ends and, once planned, the route preview,
/// with numbered crossings that jump the list to their leg.
struct TripMainMap: View {
    @ObservedObject var planner: TripPlanner
    var origin: TripEndpoint?
    @Binding var camera: MapCameraPosition
    var focus: RouteFocus?
    var alwaysLight: Bool
    var selectLeg: (Int) -> Void
    var showRoute: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var plan: RoutePlan? { if case .preview(let p) = planner.phase { p } else { nil } }
    private var look: MapLook { MapLook(dark: colorScheme == .dark && !alwaysLight, highContrast: contrast == .increased) }

    /// Refit when an end moves by more than about 10 m or a new route arrives, not on GPS jitter.
    private var fitKey: String {
        func r(_ c: GeoCoordinate?) -> String { c.map { String(format: "%.4f,%.4f", $0.latitude, $0.longitude) } ?? "-" }
        return "\(r(origin?.coordinate))|\(r(planner.destination?.coordinate))|\(plan?.legs.count ?? -1)|\(plan?.routeMetres ?? -1)"
    }

    /// The person moved the map, or a warning is in view: offer the way back to the whole trip.
    private var showsRouteButton: Bool {
        planner.destination != nil && (camera.positionedByUser || focus != nil)
    }

    var body: some View {
        Map(position: $camera) {
            CoverageShade(coverage: planner.coverage, look: look)
            if let plan {
                RouteLines(plan: plan, look: look, focused: focus?.legs ?? [],
                           ends: [origin?.coordinate, planner.destination?.coordinate].compactMap { $0 }, onSelect: selectLeg)
            }
            if let focus, focus.legs.isEmpty, let p = focus.points.first {
                Annotation(TripCopy.showOnMap, coordinate: p.clCoordinate) {
                    Circle().stroke(Color.accentColor, lineWidth: 4).frame(width: 40, height: 40).accessibilityHidden(true)
                }
                .annotationTitles(.hidden)
            }
            UserAnnotation()
            // The blue dot already marks a device start; a second pin there would be read twice.
            if let origin, !isDevice(origin) {
                Annotation(origin.label, coordinate: origin.coordinate.clCoordinate, anchor: .center) {
                    Image(systemName: origin.source == .simulatedCharacter ? "figure.walk" : "figure.roll")
                        .font(.footnote.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(Color.blue, in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 3)).shadow(radius: 2, y: 1)
                        .accessibilityHidden(true)
                }
            }
            if let d = planner.destination {
                Marker(d.name, coordinate: d.coordinate.clCoordinate).tint(.red)
            }
        }
        // Muted, with no points of interest: the route stands out, and VoiceOver reaches the sheet
        // without passing dozens of shops and hotels first.
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .environment(\.colorScheme, look.dark ? .dark : .light)
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapPitchToggle()
            MapScaleView()
        }
        .overlay(alignment: .bottomTrailing) {
            if showsRouteButton {
                Button {
                    showRoute()
                    refit(animated: true)
                } label: {
                    Label(TripCopy.showRoute, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.body.weight(.semibold)).padding(.horizontal, 6).frame(minHeight: 44)
                }
                .buttonStyle(.glass)
                .padding(.trailing, 16).padding(.bottom, 12)
                .accessibilityIdentifier("showRoute")
                .transition(.opacity)
            }
        }
        .onAppear { refit(animated: false) }
        .onChange(of: fitKey) { refit(animated: true) }
        .onChange(of: focus) { _, f in
            guard let f else { return }
            set(mapFraming(f.points, minimumMetres: 120), animated: true)
        }
    }

    private func isDevice(_ e: TripEndpoint) -> Bool { if case .device = e.source { true } else { false } }

    private func refit(animated: Bool) {
        var points = [origin?.coordinate, planner.destination?.coordinate].compactMap { $0 }
        if let plan { points += plan.legs.flatMap(\.coordinates) }
        let target: MapCameraPosition = points.isEmpty
            ? .region(MKCoordinateRegion(center: planner.searchCentre.clCoordinate, latitudinalMeters: 1500, longitudinalMeters: 1500))
            : mapFraming(points, minimumMetres: 300)
        set(target, animated: animated)
    }

    /// Camera moves glide, or cut straight there with Reduce Motion.
    private func set(_ target: MapCameraPosition, animated: Bool) {
        if animated && !reduceMotion { withAnimation(.easeInOut(duration: 0.6)) { camera = target } } else { camera = target }
    }
}

// MARK: Sheet

/// The sheet's contents, in Apple Maps' order: search, then the place, then directions and the route.
/// Once a destination is chosen, a header stays pinned above the scrolling part, so the collapsed
/// sheet always shows the trip and its close button.
struct TripPanel: View {
    @ObservedObject var planner: TripPlanner
    @ObservedObject var state: GameState
    @ObservedObject var locator: TripLocator
    @Binding var detent: SheetDetent
    var focusOnMap: (RouteFocus) -> Void
    var listTarget: ListTarget?
    @FocusState private var searchFocused: Bool
    @AccessibilityFocusState private var resultFocused: Bool
    @State private var noticeOpen = false
    @State private var slowPlanning = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private var snapshot: TripLocationSnapshot { locator.snapshot(state.tripLocation) }
    private var plan: RoutePlan? { if case .preview(let p) = planner.phase { p } else { nil } }
    private var fallback: FallbackPlan? { if case .fallback(let f) = planner.phase { f } else { nil } }

    var body: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                if planner.editing == nil, let d = planner.destination {
                    if detent == .peek {
                        compactHeader(d)
                            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 12)
                            .sheetDraggable()
                    } else if !typeSize.isAccessibilitySize {
                        header(d, scroll: scroll)
                            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 10)
                            .sheetDraggable()
                        Divider()
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let field = planner.editing {
                            searchPanel(field)
                        } else if let d = planner.destination {
                            // At accessibility sizes the header scrolls with the rest, so nothing is cut off.
                            if typeSize.isAccessibilitySize { header(d, scroll: scroll).id("head") }
                            content(d).id("result")
                        } else {
                            HStack(alignment: .top) {
                                searchButton
                                closeButton
                            }
                            Text(TripCopy.previewNotice).font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, planner.editing == nil && planner.destination != nil ? 14 : 4).padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            // At the collapsed height the header's top stays in view; anything that doesn't fit is cut at the bottom.
            .frame(maxHeight: .infinity, alignment: .top)
            .onChange(of: planner.phase) { _, phase in
                switch phase {
                case .preview, .failed, .fallback:
                    move { scroll.scrollTo(typeSize.isAccessibilitySize ? "head" : "result", anchor: .top) }
                    announce(phase)
                    resultFocused = true
                default: break
                }
            }
            .onChange(of: listTarget) { _, t in
                guard let t else { return }
                move { scroll.scrollTo("leg-\(t.leg)", anchor: .center) }
            }
        }
        .onChange(of: snapshot) { _, s in planner.positionsChanged(s) }
        // VoiceOver's escape gesture, and Switch Control's, always leaves: search first, then the trip.
        .accessibilityAction(.escape) {
            if planner.editing != nil && (planner.destination != nil || planner.editing == .start) { planner.endEditing() } else { planner.close() }
        }
        .task {
            // Ask for a current reading on open, and again while the last one is stale.
            if state.useMyLocation { state.wantsFreshFix = true }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                if case .stale = planner.myLocationStatus(snapshot) {
                    if state.useMyLocation { state.wantsFreshFix = true }
                    locator.refresh()
                }
            }
        }
        .task(id: planner.phase == .planning) {
            slowPlanning = false
            guard planner.phase == .planning else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, planner.phase == .planning else { return }
            slowPlanning = true
            AccessibilityNotification.Announcement(TripCopy.planningSlow).post()
        }
    }

    private func move(_ action: @escaping () -> Void) {
        if reduceMotion { action() } else { withAnimation(.easeOut(duration: 0.25), action) }
    }

    // MARK: Header

    /// The trip at a glance, always visible: where to, from where, how far, what wasn't checked,
    /// the preview notice once, Steps, and the only close button.
    private func header(_ d: Place, scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.name).font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("destinationName")
                    if let searched = d.searchedFor, plan == nil {
                        Text(TripCopy.matchedFor(searched) + (d.address.map { " · \($0)" } ?? ""))
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("searchedFor")
                    }
                    if plan != nil, let o = planner.plannedOrigin ?? planner.originEndpoint(snapshot) {
                        Button { planner.beginEditing(.start) } label: {
                            Text("From \(o.label)").font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 30, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("From \(o.label)").accessibilityHint(TripCopy.changeStart)
                        .accessibilityIdentifier("headerFrom")
                    } else if let a = d.address, d.searchedFor == nil {
                        Text(a).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                closeButton
            }

            if let plan {
                AdaptiveRow {
                    Text(TripCopy.distance(plan.routeMetres)).font(.title.bold()).monospacedDigit()
                } trailing: {
                    Button {
                        detent = .full
                        move { scroll.scrollTo("steps", anchor: .top) }
                    } label: {
                        Label(TripCopy.stepsButton, systemImage: "list.bullet")
                            .font(.body.weight(.semibold)).frame(minHeight: 44).padding(.horizontal, 4)
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .accessibilityHint("Shows each street and crossing along the route.")
                    .accessibilityIdentifier("stepsButton")
                }
                Text(RouteSummary.headerLine(plan, groups: groups(plan)))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("routeHeaderLine")
                // The preview is painted on the game map: drop the sheet and play.
                Button {
                    move { detent = .peek }
                } label: {
                    Label(TripCopy.walkButton, systemImage: "gamecontroller.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(olive)
                .accessibilityHint(TripCopy.walkHint)
                .accessibilityIdentifier("walkRoute")
            }
            previewNotice
        }
        .accessibilityElement(children: .contain)
        .accessibilityFocused($resultFocused)
        .accessibilityIdentifier("tripHeader")
    }

    /// The collapsed sheet: just the trip's name, distance and what wasn't checked, with close.
    private func compactHeader(_ d: Place) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(.headline).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let plan {
                    Text("Preview only · " + TripCopy.distance(plan.routeMetres) + " · " + RouteSummary.headerLine(plan, groups: groups(plan)))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                } else if let fallback {
                    Text(TripCopy.fallbackTitle(fallback.tier) + " · " + TripCopy.distance(fallback.distanceMetres) + " · not checked")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text(TripCopy.previewNoticeShort).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            closeButton
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tripHeaderCompact")
    }

    /// The preview notice, stated once. Short by default and always wrapping; a tap shows it in full.
    private var previewNotice: some View {
        Button { noticeOpen.toggle() } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(TripCopy.previewNoticeShort, systemImage: "info.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if noticeOpen {
                    Text(TripCopy.previewNotice + " " + TripCopy.previewLine)
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(noticeOpen ? "Expanded" : "Collapsed")
        .accessibilityHint(noticeOpen ? "Shows the short notice." : "Shows the full notice.")
        .accessibilityIdentifier("previewNotice")
    }

    /// The one close button: in the sheet, where a thumb and Switch Control can reach it. With a
    /// destination it ends the trip, clearing it from the game map; minimising keeps it.
    private var closeButton: some View {
        SheetCloseButton(label: planner.destination == nil ? TripCopy.closeTrip : TripCopy.endTrip) {
            if planner.destination == nil { planner.close() } else { planner.endTrip() }
        }
        .accessibilityIdentifier("tripDone")
    }

    private func groups(_ plan: RoutePlan) -> [WarningGroup] {
        RouteSummary.groups(for: plan, origin: planner.plannedOrigin, destinationName: planner.destination?.name ?? "")
    }

    // MARK: Search

    /// Looks like the search field and opens search, as in Apple Maps' collapsed sheet.
    private var searchButton: some View {
        Button { planner.changeDestination() } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(TripCopy.searchPrompt(.destination)).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(.fill.tertiary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chooseDestination")
    }

    private func searchPanel(_ field: TripPlanner.Field) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(TripCopy.searchPrompt(field), text: $planner.query)
                        .textInputAutocapitalization(.words).autocorrectionDisabled()
                        .submitLabel(.search).focused($searchFocused)
                        .onSubmit { searchFocused = false }
                        .accessibilityIdentifier("tripSearchField")
                    if !planner.query.isEmpty {
                        Button { planner.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).accessibilityLabel("Clear search")
                    }
                }
                .padding(.leading, 14).padding(.trailing, planner.query.isEmpty ? 14 : 2).frame(minHeight: 48)
                .background(.fill.tertiary, in: Capsule())
                // Always a way out. Cancel goes back to the trip; Close leaves trip planning.
                if field == .start || planner.destination != nil {
                    Button("Cancel") { planner.endEditing() }
                        .frame(minHeight: 44).accessibilityIdentifier("cancelSearch")
                } else {
                    Button(TripCopy.close) { planner.close() }
                        .frame(minHeight: 44)
                        .accessibilityLabel(TripCopy.closeTrip).accessibilityIdentifier("tripDone")
                }
            }

            if field == .start { startOptions }

            searchStatus

            if !planner.suggestions.isEmpty {
                // Apple's terms want Apple Maps search results shown with an Apple map.
                PlaceMap(region: planner.searchRegion, coverage: planner.coverage, height: 120)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    ForEach(Array(planner.suggestions.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { Divider().padding(.leading, 56) }
                        Button { Task { await planner.select(s) } } label: {
                            PanelRow(icon: "mappin", colour: .red, title: s.title, detail: s.subtitle.isEmpty ? nil : s.subtitle,
                                     busy: planner.resolving == s.id)
                        }
                        .buttonStyle(.plain)
                        .disabled(planner.resolving != nil)
                    }
                }
                .background(SheetColour.card, in: RoundedRectangle(cornerRadius: 14))
                Text(TripCopy.appleMapsCredit).font(.caption).foregroundStyle(.secondary)
            } else if field == .destination {
                Text(TripCopy.previewNotice).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { searchFocused = true }
    }

    /// When choosing a start: the ready-made starts first, as Apple Maps puts My Location first.
    /// One "My location" row: it uses the device, asking for permission if needed, without
    /// changing how the game walks.
    private var startOptions: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let s = snapshot, my = planner.myLocationStatus(s)
            VStack(spacing: 0) {
                Button {
                    if locator.permission == .denied {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } else if planner.chooseMyLocation(s) {
                        locator.requestPermission()
                    }
                    planner.endEditing()
                } label: {
                    PanelRow(icon: "location.fill", colour: .blue, title: TripCopy.myLocation,
                             detail: locator.permission == .denied && my == .off ? TripCopy.myLocationDenied : TripCopy.myLocationDetail(my),
                             selected: planner.originChoice == .myLocation)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("originMyLocation")
                if planner.characterAvailable(s) {
                    Divider().padding(.leading, 56)
                    Button {
                        planner.chooseOrigin(.character, s); planner.endEditing()
                    } label: {
                        PanelRow(icon: "figure.walk", colour: .purple, title: TripCopy.characterPosition, detail: TripCopy.characterDetail,
                                 selected: planner.originChoice == .character)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("originCharacter")
                }
                if let p = planner.startPlace {
                    Divider().padding(.leading, 56)
                    Button {
                        planner.chooseOrigin(.place, s); planner.endEditing()
                    } label: {
                        PanelRow(icon: "mappin", colour: .red, title: p.name, detail: p.address, selected: planner.originChoice == .place)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("originPlace")
                }
            }
            .background(SheetColour.card, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder private var searchStatus: some View {
        let q = planner.query.trimmingCharacters(in: .whitespaces)
        switch planner.searchStatus {
        case .idle:
            if q.count < 2 && planner.editing == .destination { hint(TripCopy.searchHint) }
        case .searching:
            HStack(spacing: 8) { ProgressView(); Text("Searching…") }.font(.footnote).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
        case .done:
            if planner.suggestions.isEmpty { hint(TripCopy.noResults) }
        case .failed(let e):
            VStack(alignment: .leading, spacing: 4) {
                hint(TripCopy.searchFailure(e))
                if e != .notFound { Button(TripCopy.tryAgain) { planner.retrySearch() }.frame(minHeight: 44) }
            }
        }
    }

    private func hint(_ s: String) -> some View {
        Text(s).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("searchStatus")
    }

    // MARK: Place, directions and the result

    @ViewBuilder private func content(_ d: Place) -> some View {
        if let plan {
            RouteSummaryView(plan: plan, origin: planner.plannedOrigin, destination: d, coverage: planner.coverage,
                             coverageState: planner.coverageState, startChanged: planner.previewStartChanged(snapshot),
                             planAgain: { planner.plan(snapshot) },
                             retryCoverage: { planner.loadCoverage() }, focus: focusOnMap,
                             highlightedLeg: listTarget?.leg, showsOverviewMap: true)

            // Changing either end, after the result, as Apple Maps keeps From and To in reach.
            directionsCard(d)
        } else if let fallback {
            fallbackCard(fallback)
            directionsCard(d)
        } else {
            PlaceMap(region: planner.searchRegion, start: planner.originEndpoint(snapshot), destination: d,
                     coverage: planner.coverage, height: 160)
                .accessibilityHidden(true)
            directionsCard(d)
            planArea(d)
        }
    }

    /// From and To, like Apple Maps' directions card. Tapping a row changes that end.
    private func directionsCard(_ d: Place) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let s = snapshot
            let origin = planner.originEndpoint(s)
            VStack(spacing: 0) {
                Button { planner.beginEditing(.start) } label: {
                    PanelRow(icon: originIcon, colour: .blue, title: origin?.label ?? originFallback,
                             detail: originDetail(s), caption: "From", chevron: true)
                }
                .buttonStyle(.plain).accessibilityIdentifier("changeStart")
                Divider().padding(.leading, 56)
                Button { planner.changeDestination() } label: {
                    PanelRow(icon: "mappin", colour: .red, title: d.name,
                             detail: [d.searchedFor.map(TripCopy.matchedFor), d.address].compactMap { $0 }.nilIfEmpty?.joined(separator: " · "),
                             caption: "To", chevron: true)
                }
                .buttonStyle(.plain).accessibilityIdentifier("changeDestination")
            }
            .background(SheetColour.card, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var originFallback: String {
        planner.originChoice == .myLocation || planner.wantsMyLocation ? TripCopy.myLocation : TripCopy.chooseStart
    }

    private var originIcon: String {
        switch planner.originChoice {
        case .myLocation: "location.fill"
        case .character: "figure.walk"
        case .place: "mappin"
        case nil: planner.wantsMyLocation ? "location.fill" : "questionmark"
        }
    }

    private func originDetail(_ s: TripLocationSnapshot) -> String? {
        switch planner.originChoice {
        case .myLocation: TripCopy.myLocationDetail(planner.myLocationStatus(s))
        case .character: TripCopy.characterDetail
        case .place: planner.startPlace?.address
        case nil: planner.wantsMyLocation ? TripCopy.myLocationDetail(planner.myLocationStatus(s)) : nil
        }
    }

    // MARK: Planning

    @ViewBuilder private func planArea(_ d: Place) -> some View {
        if let outside = planner.outsideCoverage(origin: planner.originEndpoint(snapshot)) {
            card {
                Label(TripCopy.outsideArea(outside, area: nil), systemImage: "map").font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(TripCopy.coverageApproximate + " " + TripCopy.outsideFallbackNote).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                recoveryButton(for: outside)
            }
            .accessibilityIdentifier("outsideCoverage")
        }
        switch planner.phase {
        case .choosing:
            VStack(alignment: .leading, spacing: 8) {
                planButton
                Text(TripCopy.sendsNote).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .planning:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) { ProgressView(); Text(TripCopy.planning).fixedSize(horizontal: false, vertical: true) }
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .accessibilityElement(children: .combine)
                if slowPlanning {
                    Text(TripCopy.planningSlow).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("planningSlow")
                }
                Button(TripCopy.cancelPlanning) { planner.cancelPlanning() }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).frame(minHeight: 44)
                    .accessibilityLabel("Cancel planning").accessibilityIdentifier("cancelPlanning")
            }
        case .failed(let e):
            card {
                Label(TripCopy.planningFailure(e), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($resultFocused)
                    .accessibilityIdentifier("planningFailure")
                failureActions(e)
            }
        case .preview, .fallback:
            EmptyView()
        }
    }

    /// Maply had no surveyed route: Apple Maps' walking route or the straight line, said plainly,
    /// with why Maply couldn't plan it and a way to remember the gap.
    private func fallbackCard(_ f: FallbackPlan) -> some View {
        card {
            Label(TripCopy.fallbackTitle(f.tier), systemImage: f.tier == .straightLine ? "line.diagonal" : "figure.walk")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($resultFocused)
                .accessibilityIdentifier("fallbackTitle")
            Text(TripCopy.fallbackDetail(f)).font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("fallbackDetail")
            FallbackMap(fallback: f, height: 200)
                .accessibilityHidden(true)
            AdaptiveRow {
                Text(TripCopy.distance(f.distanceMetres)).font(.title2.bold()).monospacedDigit()
            } trailing: {
                if f.tier == .standardWalking { Text(TripCopy.straightLine(f.straightLineMetres)).font(.footnote).foregroundStyle(.secondary) }
            }
            if let t = f.expectedTravelTime, f.tier == .standardWalking {
                Text(TripCopy.walkingTime(t)).font(.footnote).foregroundStyle(.secondary)
            }
            if f.tier == .standardWalking {
                Text(TripCopy.fallbackMapNote).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(TripCopy.fallbackWhy).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                Text(TripCopy.planningFailure(f.reason)).font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("fallbackReason")
            }
            let saved = planner.gapSaved
            Button { planner.saveGap() } label: {
                Label(saved ? TripCopy.helpMapSaved : TripCopy.helpMapButton, systemImage: saved ? "checkmark.circle.fill" : "mappin.and.ellipse")
                    .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(olive)
            .disabled(saved)
            .accessibilityHint(TripCopy.helpMapNote)
            .accessibilityIdentifier("helpMapThis")
            Text(TripCopy.helpMapNote).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            failureActions(f.reason)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fallbackCard")
    }

    private var planButton: some View {
        Button { planner.plan(snapshot) } label: {
            Label(TripCopy.planButton, systemImage: "figure.roll")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .disabled(!planner.canPlan(snapshot))
        .accessibilityIdentifier("planRoute")
    }

    /// Every failure says what to change, at the explanation.
    @ViewBuilder private func failureActions(_ e: RoutePlanningError) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            switch e {
            case .outsideCoverage(let w), .tooFarFromNetwork(let w, _), .noEligibleFootpathNearby(let w, _):
                recoveryButton(for: w ?? .destination)
            case .noRoute(_, let o, let d):
                if o { recoveryButton(for: .origin) }
                if d || !o { recoveryButton(for: .destination) }
            case .sameLocation:
                recoveryButton(for: .destination)
            case .startNotAvailable:
                Text(TripCopy.chooseStart).font(.footnote)
            default:
                EmptyView()
            }
            if TripCopy.canRetry(e) {
                actionButton(TripCopy.tryAgain, "arrow.clockwise") { planner.plan(snapshot) }
            }
        }
    }

    private func recoveryButton(for end: EndpointEnd) -> some View {
        end == .destination
            ? actionButton(TripCopy.changeDestination, "mappin.and.ellipse") { planner.changeDestination() }
            : actionButton(TripCopy.changeStart, "figure.roll") { planner.beginEditing(.start) }
    }

    private func actionButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.body.weight(.semibold)).frame(minHeight: 44)
        }
        .buttonStyle(.bordered).buttonBorderShape(.capsule)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(SheetColour.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func announce(_ phase: TripPlanner.Phase) {
        switch phase {
        case .preview(let plan):
            let g = RouteSummary.groups(for: plan, origin: planner.plannedOrigin, destinationName: planner.destination?.name ?? "")
            AccessibilityNotification.Announcement(RouteSummary.announcement(for: plan, groups: g)).post()
        case .failed(let e):
            AccessibilityNotification.Announcement(TripCopy.planningFailure(e)).post()
        case .fallback(let f):
            AccessibilityNotification.Announcement(TripCopy.fallbackTitle(f.tier) + ". " + TripCopy.fallbackDetail(f)).post()
        default: break
        }
    }
}

/// One list row in Apple Maps' style: a round coloured icon, a title and a grey detail line.
struct PanelRow: View {
    var icon: String
    var colour: Color
    var title: String
    var detail: String?
    var caption: String? = nil
    var selected = false
    var busy = false
    var chevron = false
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 32

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize).background(colour, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if let caption { Text(caption).font(.caption).foregroundStyle(.secondary) }
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if busy { ProgressView() }
            if selected { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.blue) }
            if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
