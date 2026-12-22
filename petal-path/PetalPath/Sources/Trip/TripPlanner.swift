import Foundation
import MapKit

/// State behind the trip sheet: search, the chosen start and destination, and the plan the route
/// service returned. It holds no routing logic.
@MainActor
final class TripPlanner: ObservableObject {
    enum Field: Equatable { case destination, start }
    enum SearchStatus: Equatable { case idle, searching, done, failed(PlaceSearchError) }
    enum Phase: Equatable {
        case choosing
        case planning
        case preview(RoutePlan)
        /// Maply has no surveyed route: Apple Maps' walking route or the straight line instead.
        case fallback(FallbackPlan)
        case failed(RoutePlanningError)
    }
    enum CoverageState: Equatable { case idle, loading, loaded, failed }

    @Published var isOpen = false
    /// The field search is filling in, or nil when not searching. Changing it ends any lookup
    /// still running for the old field.
    @Published private(set) var editing: Field?
    @Published var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    @Published private(set) var suggestions: [PlaceSuggestion] = []
    @Published private(set) var searchStatus = SearchStatus.idle
    @Published private(set) var resolving: PlaceSuggestion.ID?
    @Published private(set) var destination: Place?
    @Published private(set) var startPlace: Place?
    @Published private(set) var originChoice: OriginChoice?
    /// "My location" was chosen before the app could use location. It becomes the start once
    /// permission is given, unless another start is chosen first.
    @Published private(set) var wantsMyLocation = false
    @Published private(set) var phase = Phase.choosing
    /// The start the current plan or request was made from, captured when planning began.
    @Published private(set) var plannedOrigin: TripEndpoint?
    /// The surveyed area and the service's standing limits. Kept when a refresh fails.
    @Published private(set) var coverage: RouteCoverage?
    @Published private(set) var coverageState = CoverageState.idle
    /// Places the person asked to have mapped, shown on the home page.
    let helpMap: HelpMapList

    private let search: PlaceSearching
    private let client: RoutePlanningClient
    private let walking: WalkingDirections
    private let debounce: Duration
    private let now: () -> Date
    private var searchTask: Task<Void, Never>?
    private var planTask: Task<Void, Never>?
    private var coverageTask: Task<Void, Never>?
    /// Bumped whenever editing starts, stops or switches field. A lookup from an older session is dropped.
    private var editSession = 0
    /// Bumped for every plan request or reset. A reply for an older one is dropped.
    private var planGeneration = 0
    /// Where search is biased towards. Updated from the player's position when the sheet opens.
    private(set) var searchCentre = GeoCoordinate.circularQuay

    init(search: PlaceSearching, client: RoutePlanningClient, walking: WalkingDirections = NoWalkingDirections(),
         helpMap: HelpMapList? = nil, debounce: Duration = .milliseconds(300), now: @escaping () -> Date = Date.init) {
        self.search = search; self.client = client; self.walking = walking; self.debounce = debounce; self.now = now
        self.helpMap = helpMap ?? HelpMapList()
    }

    static func live() -> TripPlanner {
        TripPlanner(search: AppleMapsPlaceSearch(), client: RouteServiceConfiguration.makeClient(), walking: AppleWalkingDirections())
    }

    // MARK: Opening

    func open(with snapshot: TripLocationSnapshot) {
        searchCentre = MyLocationStatus.evaluate(snapshot, now: now()).fix?.coordinate ?? snapshot.character
        positionsChanged(snapshot)
        if destination == nil { beginEditing(.destination) }
        isOpen = true
        if coverage == nil || coverageState == .failed { loadCoverage() }
    }

    /// Readies planning without starting a search, for the Routes tab, whose sheet starts at its home.
    func activate(with snapshot: TripLocationSnapshot) {
        searchCentre = MyLocationStatus.evaluate(snapshot, now: now()).fix?.coordinate ?? snapshot.character
        positionsChanged(snapshot)
        isOpen = true
        if coverage == nil || coverageState == .failed { loadCoverage() }
    }

    func close() {
        isOpen = false
        endEditing()
    }

    /// Start and destination can trade places when both are places. My location and the character
    /// can't become a destination.
    var canSwapEnds: Bool { destination != nil && originChoice == .place && startPlace != nil }

    func swapEnds() {
        guard canSwapEnds, let s = startPlace, let d = destination else { return }
        startPlace = d
        destination = s
        resetPlan()
    }

    /// Ends the trip: the destination and any preview leave the sheet and the game map. The chosen
    /// start stays, as Apple Maps keeps My Location.
    func endTrip() {
        resetPlan()
        destination = nil
        close()
    }

    /// What the game paints on its own map: the preview's line once there is one, and the destination
    /// as soon as it is chosen. Nil when there is no trip.
    var gameRoute: GameRoute? {
        guard let destination else { return nil }
        // A fallback is not painted: Apple's walking line belongs on Apple maps only, and a straight line
        // drawn on the ground would read like a path through buildings. The HUD pointer still shows the way.
        guard case .preview(let plan) = phase else {
            return GameRoute(line: [], destination: destination.coordinate, name: destination.name)
        }
        let pieces: [GameRoute.Piece] = plan.legs.compactMap { l in
            guard l.coordinates.count > 1 else { return nil }
            if l.hasKnownProblem { return .init(style: .knownProblem, points: l.coordinates) }
            if l.kind == .mappedPath { return .init(style: .mapped, points: l.coordinates) }
            return nil
        }
        return GameRoute(line: plan.legs.flatMap(\.coordinates), destination: destination.coordinate, name: destination.name, pieces: pieces)
    }

    // MARK: Coverage

    func loadCoverage() {
        guard coverageTask == nil else { return }
        coverageState = .loading
        coverageTask = Task { [weak self, client] in
            do {
                let c = try await client.coverage()
                guard let self else { return }
                if let c { self.coverage = c; self.coverageState = .loaded } else { self.coverageState = .idle }
            } catch {
                self?.coverageState = .failed       // any earlier coverage stays in place
            }
            self?.coverageTask = nil
        }
    }

    /// Which end, if any, is known to be outside the surveyed area. Unknown until coverage loads;
    /// the service decides either way.
    func outsideCoverage(origin: TripEndpoint?) -> EndpointEnd? {
        guard let coverage else { return nil }
        if let o = origin, !coverage.contains(o.coordinate) { return .origin }
        if let d = destination, !coverage.contains(d.coordinate) { return .destination }
        return nil
    }

    /// Search area: about 20 km around the player, as a preference rather than a limit. Whether a
    /// place is inside the surveyed area is the route service's answer, not the search's.
    var searchRegion: MKCoordinateRegion {
        MKCoordinateRegion(center: searchCentre.clCoordinate, span: MKCoordinateSpan(latitudeDelta: 0.18, longitudeDelta: 0.18))
    }

    // MARK: Start

    func myLocationStatus(_ s: TripLocationSnapshot) -> MyLocationStatus { MyLocationStatus.evaluate(s, now: now()) }

    /// The character is only offered when she is somewhere other than the real position, and is
    /// always labelled as simulated.
    func characterAvailable(_ s: TripLocationSnapshot) -> Bool { s.characterSimulated }

    func isAvailable(_ c: OriginChoice, _ s: TripLocationSnapshot) -> Bool {
        switch c {
        case .myLocation: myLocationStatus(s).fix != nil
        case .character: characterAvailable(s)
        case .place: startPlace != nil
        }
    }

    /// Whenever the app may use device location, as Apple Maps does, whatever the game's walk mode,
    /// only the real fix is ever picked automatically: the character can still be chosen by hand, but
    /// a simulated start is never slipped in while waiting.
    func defaultOrigin(_ s: TripLocationSnapshot) -> OriginChoice? {
        if s.followingDevice || s.locationPermitted { return isAvailable(.myLocation, s) ? .myLocation : nil }
        return isAvailable(.character, s) ? .character : nil
    }

    /// Fills an empty start once one is available, and drops a character start that no longer
    /// exists. Never replaces a start the person chose with a different kind.
    func positionsChanged(_ s: TripLocationSnapshot) {
        if originChoice == .character && !characterAvailable(s) { originChoice = nil }
        if wantsMyLocation, myLocationStatus(s) != .off {
            wantsMyLocation = false
            if originChoice != .myLocation { originChoice = .myLocation; resetPlan() }
        }
        if originChoice == nil, let d = defaultOrigin(s) { originChoice = d }
    }

    func chooseOrigin(_ c: OriginChoice, _ s: TripLocationSnapshot) {
        if c == .place && startPlace == nil { beginEditing(.start); return }
        guard isAvailable(c, s) else { return }
        wantsMyLocation = false
        if c != originChoice { originChoice = c; resetPlan() }
        else if case .failed = phase { resetPlan() }
    }

    /// The single "My location" row. Chosen at once while the app may use location, even before a
    /// close fix arrives (planning waits for one). Otherwise it is remembered until permission is
    /// given, and this returns true so the caller can ask. The game's walk mode never changes.
    @discardableResult
    func chooseMyLocation(_ s: TripLocationSnapshot) -> Bool {
        guard myLocationStatus(s) != .off else { wantsMyLocation = true; return true }
        wantsMyLocation = false
        if originChoice != .myLocation { originChoice = .myLocation; resetPlan() }
        else if case .failed = phase { resetPlan() }
        return false
    }

    /// Resolves the chosen start against the latest positions. A device fix is checked again here,
    /// so a fix that went stale while the sheet was open is never sent.
    func originEndpoint(_ s: TripLocationSnapshot) -> TripEndpoint? {
        switch originChoice {
        case .myLocation:
            guard let fix = myLocationStatus(s).fix else { return nil }
            return TripEndpoint(coordinate: fix.coordinate, label: TripCopy.myLocation, source: .device(accuracy: fix.horizontalAccuracy))
        case .character:
            guard s.characterSimulated else { return nil }
            return TripEndpoint(coordinate: s.character, label: TripCopy.characterPosition, source: .simulatedCharacter)
        case .place:
            guard let p = startPlace else { return nil }
            return TripEndpoint(coordinate: p.coordinate, label: p.name, source: .searchedPlace)
        case nil:
            return nil
        }
    }

    /// The start a shown preview was planned from no longer matches the chosen start: a different
    /// kind of start, a move of more than 25 m, or no longer available. A device reading that is
    /// only old or rough is not a change: it isn't sent, but it still shows whether the device moved.
    func previewStartChanged(_ s: TripLocationSnapshot) -> Bool {
        guard case .preview = phase, let planned = plannedOrigin else { return false }
        guard let current = originEndpoint(s) else {
            guard originChoice == .myLocation, case .device = planned.source, myLocationStatus(s) != .off else { return true }
            guard let last = s.deviceFix else { return false }
            return last.coordinate.distance(to: planned.coordinate) > max(25, last.horizontalAccuracy)
        }
        func kind(_ e: TripEndpoint) -> Int { switch e.source { case .device: 0; case .simulatedCharacter: 1; case .searchedPlace: 2 } }
        return kind(current) != kind(planned) || current.coordinate.distance(to: planned.coordinate) > 25
    }

    /// The start to draw on the map: the chosen one, or while it waits for a fresh reading, the one
    /// the shown preview was planned from, so the pin doesn't vanish and the map doesn't jump.
    func displayOrigin(_ s: TripLocationSnapshot) -> TripEndpoint? {
        if let o = originEndpoint(s) { return o }
        if case .preview = phase { return plannedOrigin }
        return nil
    }

    // MARK: Search

    func beginEditing(_ f: Field) {
        editSession += 1
        editing = f
        query = ""; suggestions = []; searchStatus = .idle; resolving = nil
    }

    /// Leaves search without changing anything that was already chosen.
    func endEditing() {
        editSession += 1
        searchTask?.cancel()
        editing = nil
        query = ""; suggestions = []; searchStatus = .idle; resolving = nil
    }

    func retrySearch() { scheduleSearch() }

    private func scheduleSearch() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard editing != nil, q.count >= 2 else {
            suggestions = []; searchStatus = .idle; return
        }
        searchStatus = .searching
        let region = searchRegion, delay = debounce, session = editSession
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.editSession == session else { return }
            do {
                let found = try await self.search.suggestions(for: q, near: region)
                guard !Task.isCancelled, self.editSession == session else { return }
                self.suggestions = found; self.searchStatus = .done
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, self.editSession == session else { return }
                self.suggestions = []
                self.searchStatus = .failed(error as? PlaceSearchError ?? .offline)
            }
        }
    }

    func select(_ s: PlaceSuggestion) async {
        guard let field = editing else { return }
        let session = editSession
        resolving = s.id
        do {
            let place = try await search.resolve(s)
            guard editSession == session, editing == field else { return }   // cancelled or moved on
            resolving = nil
            set(place, for: field)
        } catch {
            guard editSession == session else { return }
            resolving = nil
            searchStatus = .failed(error as? PlaceSearchError ?? .offline)
        }
    }

    /// Sets a place directly. Search uses this, and so does the debug destination hook.
    func set(_ place: Place, for field: Field) {
        switch field {
        case .destination:
            if destination != place { destination = place; resetPlan() }
        case .start:
            wantsMyLocation = false
            if startPlace != place || originChoice != .place { startPlace = place; originChoice = .place; resetPlan() }
        }
        endEditing()
    }

    /// Opens search for a new destination. The current one stays until a new one is chosen.
    func changeDestination() { beginEditing(.destination) }

    // MARK: Planning

    func canPlan(_ s: TripLocationSnapshot) -> Bool {
        guard destination != nil, phase != .planning, let c = originChoice else { return false }
        return isAvailable(c, s)
    }

    func plan(_ s: TripLocationSnapshot) {
        guard let destination else { return }
        guard let origin = originEndpoint(s) else {
            if originChoice == .character { originChoice = nil }
            phase = .failed(.startNotAvailable); return
        }
        let request = RoutePlanRequest(origin: origin, destination: TripEndpoint(coordinate: destination.coordinate, label: destination.name, source: .searchedPlace))
        planTask?.cancel()
        planGeneration += 1
        let generation = planGeneration
        plannedOrigin = origin
        if coverage == nil && coverageState != .loading { loadCoverage() }
        phase = .planning
        // Known to be outside the surveyed area: not sent to Maply, straight to the fallback.
        let outside = outsideCoverage(origin: origin)
        planTask = Task { [weak self, client] in
            do {
                if let outside { throw NoRouteAnswer(error: .outsideCoverage(outside), straightLineMetres: nil) }
                let plan = try await client.plan(request)
                guard !Task.isCancelled, let self, self.planGeneration == generation else { return }
                self.phase = .preview(plan)
                // The service moved to new data: refresh the area and limits, keeping the old ones until then.
                if let v = plan.release.graphVersion, !plan.isSample, self.coverage?.graphVersion != v { self.loadCoverage() }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, let self, self.planGeneration == generation else { return }
                let answer = error as? NoRouteAnswer
                    ?? (error as? RoutePlanningError).flatMap { $0.isNoRouteAnswer ? NoRouteAnswer(error: $0) : nil }
                if let answer {
                    await self.fallBack(answer, request: request, generation: generation)
                } else {
                    self.phase = .failed(error as? RoutePlanningError ?? .invalidResponse)
                }
            }
        }
    }

    /// Maply answered that it has no surveyed route. Ask Apple Maps for a walking route between the
    /// same ends; if that fails too, show the straight line. Planning stays on screen meanwhile.
    private func fallBack(_ answer: NoRouteAnswer, request: RoutePlanRequest, generation: Int) async {
        let o = request.origin.coordinate, d = request.destination.coordinate
        let straight = answer.straightLineMetres ?? o.distance(to: d)
        let (gap, end) = FallbackPlan.gapPoint(answer.error, origin: o, destination: d)
        var f = FallbackPlan(tier: .straightLine, reason: answer.error, origin: request.origin, destination: request.destination,
                             line: [o, d], distanceMetres: straight, straightLineMetres: straight, gap: gap, gapEnd: end)
        if let walk = try? await walking.walkingRoute(from: o, to: d), walk.coordinates.count > 1 {
            f.tier = .standardWalking; f.line = walk.coordinates
            f.distanceMetres = walk.distanceMetres; f.expectedTravelTime = walk.expectedTravelTime
        }
        guard !Task.isCancelled, planGeneration == generation else { return }
        phase = .fallback(f)
    }

    /// "Help map this": remembers where survey data is missing, on this device only.
    func saveGap() {
        guard case .fallback(let f) = phase else { return }
        // Only the app's own label and a coordinate rounded to about 11 m are kept: never an Apple Maps
        // place name or exact search result.
        let name: String = switch f.gapEnd {
        case .destination: TripCopy.gapNearDestination
        case .origin: TripCopy.gapNearStart
        case nil: TripCopy.gapBetweenEnds
        }
        helpMap.add(HelpMapGap(name: name, latitude: HelpMapGap.rounded(f.gap.latitude),
                               longitude: HelpMapGap.rounded(f.gap.longitude),
                               reason: TripCopy.gapReason(f.reason), savedAt: now()))
    }

    var gapSaved: Bool {
        guard case .fallback(let f) = phase else { return false }
        return helpMap.contains(near: f.gap)
    }

    /// Opens a saved gap as the destination.
    func openGap(_ g: HelpMapGap, with snapshot: TripLocationSnapshot) {
        set(Place(name: g.name, address: nil, coordinate: g.coordinate), for: .destination)
        open(with: snapshot)
    }

    /// Stops a request in flight, for the Cancel button while waiting. Nothing else changes.
    func cancelPlanning() {
        guard phase == .planning else { return }
        resetPlan()
    }

    /// Back to choosing, dropping any preview or request in flight.
    func resetPlan() {
        planTask?.cancel(); planTask = nil
        planGeneration += 1
        phase = .choosing
        plannedOrigin = nil
    }

    #if DEBUG
    /// Test hooks for runs without touch, such as Mac Catalyst: `PP_TRIP=1` opens the sheet,
    /// `PP_DEST=lat,lon[,name]` sets a destination without searching, `PP_TRIP_PLAN=1` plans at once.
    func applyLaunchHooks(_ s: TripLocationSnapshot, environment: [String: String] = RouteServiceConfiguration.debugEnvironment) {
        guard environment["PP_TRIP"] != nil || environment["PP_DEST"] != nil else { return }
        if let p = environment["PP_DEST"]?.split(separator: ",", maxSplits: 2), p.count >= 2,
           let lat = Double(p[0]), let lon = Double(p[1]) {
            set(Place(name: p.count > 2 ? String(p[2]) : "Debug destination", address: nil,
                      coordinate: GeoCoordinate(latitude: lat, longitude: lon)), for: .destination)
        }
        open(with: s)
        if environment["PP_TRIP_PLAN"] != nil { plan(s) }
    }
    #endif
}

extension GameState {
    /// The positions trip planning may use, read at the moment it is asked.
    var tripLocation: TripLocationSnapshot {
        TripLocationSnapshot(followingDevice: useMyLocation, deviceFix: deviceFix,
                             character: characterCoordinate, characterSimulated: characterSimulated)
    }
}
