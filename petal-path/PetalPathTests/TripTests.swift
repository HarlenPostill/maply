import XCTest
import MapKit
import simd
@testable import PetalPath

// MARK: Stubs

@MainActor
final class StubPlaceSearch: PlaceSearching {
    var queries: [String] = []
    var results: [PlaceSuggestion] = []
    var failure: PlaceSearchError?
    var places: [String: Place] = [:]

    func suggestions(for query: String, near region: MKCoordinateRegion) async throws -> [PlaceSuggestion] {
        queries.append(query)
        if let failure { throw failure }
        return results
    }
    func resolve(_ s: PlaceSuggestion) async throws -> Place {
        guard let p = places[s.id] else { throw PlaceSearchError.notFound }
        return p
    }
}

final class RecordingClient: RoutePlanningClient, @unchecked Sendable {
    var requests: [RoutePlanRequest] = []
    var result: Result<RoutePlan, Error> = .failure(RoutePlanningError.notConnected)
    var coverageResult: RouteCoverage?
    var coverageError: Error?
    func coverage() async throws -> RouteCoverage? {
        if let coverageError { throw coverageError }
        return coverageResult
    }
    func plan(_ request: RoutePlanRequest) async throws -> RoutePlan {
        requests.append(request)
        return try result.get()
    }
}

/// Holds each plan until the test lets it go, to test replies that arrive late.
final class GatedClient: RoutePlanningClient, @unchecked Sendable {
    var gates: [CheckedContinuation<Void, Never>] = []
    var reply: RoutePlan
    init(reply: RoutePlan) { self.reply = reply }
    func coverage() async throws -> RouteCoverage? { nil }
    func plan(_ request: RoutePlanRequest) async throws -> RoutePlan {
        await withCheckedContinuation { gates.append($0) }
        return reply
    }
    func release() { gates.forEach { $0.resume() }; gates = [] }
}

/// Holds each place lookup until the test lets it go.
@MainActor
final class GatedPlaceSearch: PlaceSearching {
    var gates: [CheckedContinuation<Void, Never>] = []
    var place: Place
    init(place: Place) { self.place = place }
    func suggestions(for query: String, near region: MKCoordinateRegion) async throws -> [PlaceSuggestion] { [] }
    func resolve(_ s: PlaceSuggestion) async throws -> Place {
        await withCheckedContinuation { gates.append($0) }
        return place
    }
    func release() { gates.forEach { $0.resume() }; gates = [] }
}

/// Replies in order and records what was sent.
final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
    var replies: [() throws -> (Data, Int)]
    var sent: [URLRequest] = []
    init(_ replies: [() throws -> (Data, Int)]) { self.replies = replies }
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        sent.append(request)
        let (data, status) = try replies.removeFirst()()
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private let quay = GeoCoordinate.circularQuay
private let townHall = GeoCoordinate(latitude: -33.8732, longitude: 151.2061)
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func fix(_ c: GeoCoordinate = quay, accuracy: Double = 8, age: TimeInterval = 2) -> LocationFix {
    LocationFix(coordinate: c, horizontalAccuracy: accuracy, timestamp: t0.addingTimeInterval(-age))
}

/// The backend's generated contract examples. Tests fail if they move or drift.
private func example(_ name: String) throws -> Data {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "atlas/docs/routing-examples/\(name)")
    return try Data(contentsOf: url)
}

private func tampered(_ name: String, _ change: (inout [String: Any]) -> Void) throws -> Data {
    var o = try JSONSerialization.jsonObject(with: example(name)) as! [String: Any]
    change(&o)
    return try JSONSerialization.data(withJSONObject: o)
}

private func plan(legs: [RouteLeg] = [], warnings: [ServiceWarning] = [], observations: Int = 4,
                  slope: SlopeObservations = SlopeObservations(), limits: [String] = []) -> RoutePlan {
    RoutePlan(routeMetres: 300, streetMetres: 300, connectorMetres: 0, endpointGapMetres: 10,
              evidence: EvidenceMetres(observed: 300), designation: DesignationMetres(ordinary: 300), imagery: ImageryAgeMetres(withinThreeYears: 300),
              imageryMonths: nil, crossings: 0, sharedSurfaceTransitions: 0, connectors: 0, observations: observations, flaggedObservations: 0,
              slope: slope, warnings: warnings, legs: legs, origin: nil, destination: nil, limits: limits, release: ReleaseInfo())
}

private func warning(_ id: Int, _ code: String, _ s: ServiceWarning.Severity, leg: Int? = nil, on: String? = nil, _ m: String = "Message.") -> ServiceWarning {
    ServiceWarning(id: id, code: code, severity: s, leg: leg, at: nil, observedOn: on, message: m)
}

@MainActor
private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 2) async {
    let end = Date().addingTimeInterval(timeout)
    while !condition() && Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
}

// MARK: Real fix separation

final class LocationFixTests: XCTestCase {
    func testLatestFixIsTheRawReadingAndIgnoresJoystickWander() {
        let g = GPSLocationSource(start: quay)
        g.receive(townHall, accuracy: 9, at: t0)
        g.steer(SIMD2(0, 10))                       // walk north with the joystick
        for _ in 0..<120 { g.tick(dt: 1.0 / 60) }
        XCTAssertTrue(g.isWandering)
        XCTAssertGreaterThan(g.coordinate.latitude, townHall.latitude)
        XCTAssertEqual(g.latestFix, LocationFix(coordinate: townHall, horizontalAccuracy: 9, timestamp: t0))
    }

    func testRoughFixesAreRecordedHonestlyAndStopClearsThem() {
        let g = GPSLocationSource(start: quay)
        g.receive(townHall, accuracy: 9, at: t0)
        g.receive(quay, accuracy: 480, at: t0.addingTimeInterval(1))   // too rough to move the avatar
        XCTAssertEqual(g.latestFix?.horizontalAccuracy, 480)
        g.receive(quay, accuracy: -1, at: t0.addingTimeInterval(2))    // invalid: not a reading
        XCTAssertEqual(g.latestFix?.horizontalAccuracy, 480)
        g.stop()
        XCTAssertNil(g.latestFix)
    }

    func testMyLocationNeedsAFreshCloseFixWhileFollowingTheDevice() {
        func status(_ following: Bool, _ f: LocationFix?) -> MyLocationStatus {
            MyLocationStatus.evaluate(TripLocationSnapshot(followingDevice: following, deviceFix: f, character: quay, characterSimulated: false), now: t0)
        }
        XCTAssertEqual(status(false, fix()), .off)
        XCTAssertEqual(status(true, nil), .finding)
        XCTAssertEqual(status(true, fix(age: 31)), .stale)
        XCTAssertEqual(status(true, fix(accuracy: 51)), .rough(accuracy: 51))
        XCTAssertEqual(status(true, fix(accuracy: 50, age: 30)).fix, fix(accuracy: 50, age: 30))
    }
}

// MARK: Planner

@MainActor
final class TripPlannerTests: XCTestCase {
    private var search: StubPlaceSearch!
    private var client: RecordingClient!
    private var planner: TripPlanner!
    private let destination = Place(name: "Town Hall", address: "George St", coordinate: townHall)

    override func setUp() async throws {
        search = StubPlaceSearch(); client = RecordingClient()
        planner = TripPlanner(search: search, client: client, debounce: .milliseconds(30), now: { t0 })
    }

    private func snap(following: Bool = true, fix f: LocationFix? = fix(), character: GeoCoordinate = quay, simulated: Bool = false,
                      permitted: Bool = false) -> TripLocationSnapshot {
        TripLocationSnapshot(followingDevice: following, deviceFix: f, character: character, characterSimulated: simulated,
                             locationPermitted: permitted)
    }

    private func previewArrived() -> Bool { if case .preview = planner.phase { true } else { false } }

    func testDefaultStartIsTheRealFixWhenUsable() {
        planner.open(with: snap())
        XCTAssertEqual(planner.originChoice, .myLocation)
        XCTAssertFalse(planner.characterAvailable(snap()))
    }

    func testJoystickModeOffersOnlyTheSimulatedCharacter() {
        let s = snap(following: false, fix: nil, simulated: true)
        planner.open(with: s)
        XCTAssertEqual(planner.originChoice, .character)
        XCTAssertNil(planner.myLocationStatus(s).fix)
    }

    func testRoughFixOnTheRealPositionOffersNoStartRatherThanTheCharacter() {
        let s = snap(fix: fix(accuracy: 140), simulated: false)
        planner.open(with: s)
        XCTAssertNil(planner.originChoice)
        XCTAssertFalse(planner.characterAvailable(s))
    }

    func testAFixArrivingLaterBecomesTheStartOnlyIfNoneWasChosen() {
        planner.open(with: snap(fix: fix(age: 60)))
        XCTAssertNil(planner.originChoice)
        planner.positionsChanged(snap())
        XCTAssertEqual(planner.originChoice, .myLocation)

        planner.set(Place(name: "Central", address: nil, coordinate: townHall), for: .start)
        planner.positionsChanged(snap())
        XCTAssertEqual(planner.originChoice, .place)
    }

    func testMyLocationSendsTheRawFixNotTheWanderingCharacter() async {
        let wandered = GeoCoordinate(latitude: -33.85, longitude: 151.22)
        let s = snap(fix: fix(townHall, accuracy: 12), character: wandered, simulated: true)
        planner.open(with: s)
        planner.set(destination, for: .destination)
        client.result = .success(plan())
        planner.plan(s)
        await waitUntil(previewArrived)
        XCTAssertEqual(client.requests.first?.origin, TripEndpoint(coordinate: townHall, label: TripCopy.myLocation, source: .device(accuracy: 12)))
    }

    func testCharacterStartIsLabelledSimulatedAndWarnedFirst() async {
        let s = snap(following: false, fix: nil, character: quay, simulated: true)
        planner.open(with: s)
        planner.set(destination, for: .destination)
        client.result = .success(plan())
        planner.plan(s)
        await waitUntil(previewArrived)
        XCTAssertEqual(client.requests.first?.origin.source, .simulatedCharacter)
        let g = RouteSummary.groups(for: plan(), origin: planner.plannedOrigin, destinationName: "Town Hall")
        XCTAssertEqual(g.first?.code, "simulated_start")
        XCTAssertEqual(g.first?.severity, .prominent)
    }

    func testTheGameMapShowsTheDestinationThenThePreviewAndEndTripClearsBoth() async {
        let s = snap()
        planner.open(with: s)
        XCTAssertNil(planner.gameRoute)
        planner.set(destination, for: .destination)
        XCTAssertEqual(planner.gameRoute?.destination, townHall)
        XCTAssertEqual(planner.gameRoute?.line, [])
        client.result = .success(plan())
        planner.plan(s)
        await waitUntil(previewArrived)
        XCTAssertEqual(planner.gameRoute?.line, plan().legs.flatMap(\.coordinates))

        planner.endTrip()
        XCTAssertNil(planner.gameRoute)
        XCTAssertNil(planner.destination)
        XCTAssertFalse(planner.isOpen)
        XCTAssertEqual(planner.phase, .choosing)
        XCTAssertEqual(planner.originChoice, .myLocation)          // the start choice stays
    }

    func testRouteOverlayMeshStaysOnShortGroundEdgesAndCountsMetresAlong() {
        let a = GeoCoordinate(latitude: -33.8619, longitude: 151.2107)
        let b = GeoCoordinate(latitude: -33.8700, longitude: 151.2107)          // about 900 m south
        let mesh = RouteOverlay.mesh(GameRoute(line: [a, b], destination: b, name: "B"))
        XCTAssertFalse(mesh.indices.isEmpty)
        XCTAssertTrue(mesh.indices.allSatisfy { Int($0) < mesh.vertices.count })
        let fill = mesh.vertices.filter { $0.kind == GroundKind.route }
        XCTAssertEqual(fill.map(\.u).max() ?? 0, Float(a.distance(to: b)), accuracy: 10)
        XCTAssertTrue(mesh.vertices.contains { $0.kind == GroundKind.destination })
        // The bent world needs ground triangles no longer than 48 m.
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let p = (0..<3).map { SIMD2(mesh.vertices[Int(mesh.indices[t + $0])].x, mesh.vertices[Int(mesh.indices[t + $0])].z) }
            let longest = max(simd_distance(p[0], p[1]), simd_distance(p[1], p[2]), simd_distance(p[2], p[0]))
            XCTAssertLessThanOrEqual(longest * Float(Mercator.groundScale(latitude: a.latitude)), 48)
        }
    }

    func testADestinationAloneIsStillMarkedOnTheGameMap() {
        let d = GeoCoordinate(latitude: -33.87, longitude: 151.21)
        let mesh = RouteOverlay.mesh(GameRoute(line: [], destination: d, name: "D"))
        XCTAssertTrue(mesh.vertices.allSatisfy { $0.kind == GroundKind.destination })
        XCTAssertFalse(mesh.indices.isEmpty)
    }

    func testAFixThatGoesStaleIsCheckedAgainAndNeverSent() {
        planner.open(with: snap())
        planner.set(destination, for: .destination)
        planner.plan(snap(fix: fix(age: 45)))
        XCTAssertEqual(planner.phase, .failed(.startNotAvailable))
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testADestinationOutsideTheSurveyedAreaIsNotSentAndFallsBack() async throws {
        client.coverageResult = try RoutePreviewDecoding.coverage(example("coverage.json"))
        planner.open(with: snap())
        await waitUntil { self.planner.coverage != nil }
        planner.set(destination, for: .destination)         // Town Hall is outside the synthetic test town
        planner.plan(snap())
        await waitUntil { if case .fallback = self.planner.phase { true } else { false } }
        guard case .fallback(let f) = planner.phase else { return XCTFail("\(planner.phase)") }
        XCTAssertEqual(f.reason, .outsideCoverage(.origin))
        XCTAssertEqual(f.tier, .straightLine, "no walking directions in this planner")
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testNotConnectedServiceSaysSoAndNothingIsInvented() async {
        planner.open(with: snap())
        planner.set(destination, for: .destination)
        planner.plan(snap())
        await waitUntil { self.planner.phase != .planning }
        XCTAssertEqual(planner.phase, .failed(.notConnected))
    }

    func testSearchWaitsForTypingToPauseAndUsesTheLastQuery() async {
        planner.open(with: snap())
        XCTAssertEqual(planner.editing, .destination)
        for q in ["To", "Tow", "Town", "Town H"] { planner.query = q }
        await waitUntil { self.planner.searchStatus == .done }
        XCTAssertEqual(search.queries, ["Town H"])
    }

    func testOneLetterDoesNotSearch() async {
        planner.open(with: snap())
        planner.query = "T"
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(search.queries.isEmpty)
        XCTAssertEqual(planner.searchStatus, .idle)
    }

    func testSearchFailureIsShownNotSwallowed() async {
        search.failure = .busy
        planner.open(with: snap())
        planner.query = "Town Hall"
        await waitUntil { self.planner.searchStatus != .searching }
        XCTAssertEqual(planner.searchStatus, .failed(.busy))
    }

    func testChoosingASuggestionSetsTheDestinationAndClearsAnOldPreview() async {
        let s = PlaceSuggestion(title: "Town Hall", subtitle: "George St", completion: nil)
        search.places[s.id] = destination
        planner.open(with: snap())
        planner.query = "Town Hall"
        await planner.select(s)
        XCTAssertEqual(planner.destination, destination)
        XCTAssertNil(planner.editing)

        client.result = .success(plan())
        planner.plan(snap())
        await waitUntil(previewArrived)
        planner.changeDestination()
        XCTAssertEqual(planner.editing, .destination)
        XCTAssertEqual(planner.destination, destination, "the old destination stays until a new one is chosen")
        XCTAssertTrue(previewArrived())
        planner.endEditing()
        XCTAssertEqual(planner.destination, destination)
        XCTAssertTrue(previewArrived(), "cancelling an edit keeps the preview")

        let other = Place(name: "Central", address: nil, coordinate: GeoCoordinate(latitude: -33.883, longitude: 151.206))
        planner.changeDestination()
        planner.set(other, for: .destination)
        XCTAssertEqual(planner.phase, .choosing, "a new destination drops the old preview")
    }

    func testFollowingTheDeviceWhileFindingNeverPicksTheCharacter() {
        let finding = snap(following: true, fix: nil, simulated: true)
        planner.open(with: finding)
        XCTAssertNil(planner.originChoice, "waiting for a fix, not a simulated start")
        XCTAssertTrue(planner.characterAvailable(finding), "still there to choose by hand")
        planner.positionsChanged(finding)
        XCTAssertNil(planner.originChoice)
        planner.positionsChanged(snap())
        XCTAssertEqual(planner.originChoice, .myLocation)
    }

    func testAStartThatBecameUnavailableIsNeverSwappedForTheCharacter() {
        planner.open(with: snap())
        planner.set(destination, for: .destination)
        XCTAssertEqual(planner.originChoice, .myLocation)
        let staleButCharacterThere = snap(fix: fix(age: 45), simulated: true)
        planner.open(with: staleButCharacterThere)
        XCTAssertEqual(planner.originChoice, .myLocation, "kept as the person's choice, waiting")
        XCTAssertFalse(planner.canPlan(staleButCharacterThere))
        planner.plan(staleButCharacterThere)
        XCTAssertEqual(planner.phase, .failed(.startNotAvailable))
        XCTAssertEqual(planner.originChoice, .myLocation)
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testAPreviewKnowsWhenItsCapturedStartNoLongerMatches() async {
        planner.open(with: snap())
        planner.set(destination, for: .destination)
        client.result = .success(plan())
        planner.plan(snap())
        await waitUntil(previewArrived)
        XCTAssertFalse(planner.previewStartChanged(snap()))
        XCTAssertFalse(planner.previewStartChanged(snap(fix: fix(GeoCoordinate(latitude: quay.latitude + 0.0001, longitude: quay.longitude)))), "10 m of jitter")
        XCTAssertTrue(planner.previewStartChanged(snap(fix: fix(townHall))), "moved well away")
        XCTAssertFalse(planner.previewStartChanged(snap(fix: fix(age: 45))), "an old reading of the same place is not a change")
        XCTAssertFalse(planner.previewStartChanged(snap(fix: nil)), "waiting for a reading is not a change")
        XCTAssertTrue(planner.previewStartChanged(snap(fix: fix(townHall, age: 45))), "an old reading that moved is")
        XCTAssertFalse(planner.previewStartChanged(snap(fix: fix(GeoCoordinate(latitude: quay.latitude + 0.0003, longitude: quay.longitude), accuracy: 60))),
                       "a rough reading within its own accuracy is not a move")
        XCTAssertTrue(planner.previewStartChanged(snap(following: false, fix: nil, simulated: true)), "location turned off")
        XCTAssertEqual(planner.plannedOrigin?.source, .device(accuracy: 8), "the preview keeps the start it was planned from")
        XCTAssertEqual(planner.displayOrigin(snap(fix: fix(age: 45)))?.coordinate, quay, "the pin stays while the reading is old")
    }

    func testPermittedLocationIsTheDefaultStartWhateverTheGameIsDoing() {
        // The game walks the joystick character, but the app may use location: start from the device.
        let joystick = snap(following: false, fix: fix(), simulated: true, permitted: true)
        planner.open(with: joystick)
        XCTAssertEqual(planner.originChoice, .myLocation)
        XCTAssertTrue(planner.characterAvailable(joystick), "the character can still be chosen by hand")
        XCTAssertEqual(planner.originEndpoint(joystick)?.source, .device(accuracy: 8))
    }

    func testPermittedButStillFindingNeverFallsBackToTheCharacter() {
        let finding = snap(following: false, fix: nil, simulated: true, permitted: true)
        planner.open(with: finding)
        XCTAssertNil(planner.originChoice)
        planner.positionsChanged(snap(following: false, fix: fix(), simulated: true, permitted: true))
        XCTAssertEqual(planner.originChoice, .myLocation)
    }

    func testWithoutPermissionTheCharacterIsTheDefaultAndMyLocationWaitsForPermission() {
        let noPermission = snap(following: false, fix: nil, simulated: true)
        planner.open(with: noPermission)
        XCTAssertEqual(planner.originChoice, .character)
        XCTAssertTrue(planner.chooseMyLocation(noPermission), "asks for permission")
        XCTAssertTrue(planner.wantsMyLocation)
        XCTAssertEqual(planner.originChoice, .character, "nothing changes until permission is given")
        planner.positionsChanged(snap(following: false, fix: nil, simulated: true, permitted: true))
        XCTAssertEqual(planner.originChoice, .myLocation, "chosen once allowed, while it finds a fix")
        XCTAssertFalse(planner.wantsMyLocation)
        XCTAssertFalse(planner.canPlan(snap(following: false, fix: nil, simulated: true, permitted: true)))
    }

    func testChoosingMyLocationWhileFindingKeepsItWaiting() {
        let finding = snap(following: false, fix: nil, simulated: true, permitted: true)
        planner.open(with: snap(following: false, fix: nil, simulated: true))
        XCTAssertFalse(planner.chooseMyLocation(finding))
        XCTAssertEqual(planner.originChoice, .myLocation)
        planner.chooseOrigin(.character, finding)
        XCTAssertEqual(planner.originChoice, .character)
        XCTAssertFalse(planner.wantsMyLocation)
    }

    func testPlanningCanBeCancelled() async {
        let gated = GatedClient(reply: plan())
        planner = TripPlanner(search: search, client: gated, debounce: .milliseconds(30), now: { t0 })
        planner.open(with: snap())
        planner.set(destination, for: .destination)
        planner.plan(snap())
        await waitUntil { !gated.gates.isEmpty }
        planner.cancelPlanning()
        XCTAssertEqual(planner.phase, .choosing)
        gated.release()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(planner.phase, .choosing, "a cancelled request's reply is dropped")
        XCTAssertEqual(planner.destination, destination)
    }

    func testALatePlanReplyAfterTheTripChangedIsDropped() async {
        let gated = GatedClient(reply: plan())
        planner = TripPlanner(search: search, client: gated, debounce: .milliseconds(30), now: { t0 })
        planner.open(with: snap())
        planner.set(destination, for: .destination)
        planner.plan(snap())
        await waitUntil { !gated.gates.isEmpty }
        XCTAssertEqual(planner.phase, .planning)
        planner.set(Place(name: "Central", address: nil, coordinate: GeoCoordinate(latitude: -33.883, longitude: 151.206)), for: .destination)
        gated.release()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(planner.phase, .choosing, "the reply for the old destination is never shown")
    }

    func testALookupThatFinishesAfterCancelIsIgnored() async {
        let gated = GatedPlaceSearch(place: Place(name: "Late", address: nil, coordinate: townHall))
        planner = TripPlanner(search: gated, client: client, debounce: .milliseconds(30), now: { t0 })
        planner.open(with: snap())
        planner.set(destination, for: .destination)
        planner.changeDestination()
        let lookup = Task { await planner.select(PlaceSuggestion(title: "Late", subtitle: "", completion: nil)) }
        await waitUntil { !gated.gates.isEmpty }
        planner.endEditing()
        gated.release()
        await lookup.value
        XCTAssertEqual(planner.destination, destination, "a cancelled search never changes the trip")
        XCTAssertNil(planner.editing)
    }

    func testCoverageFailureIsRecordedAndEarlierCoverageKept() async throws {
        client.coverageResult = try RoutePreviewDecoding.coverage(example("coverage.json"))
        planner.open(with: snap())
        await waitUntil { self.planner.coverageState == .loaded }
        client.coverageError = RoutePlanningError.loading
        planner.loadCoverage()
        await waitUntil { self.planner.coverageState == .failed }
        XCTAssertNotNil(planner.coverage, "a failed refresh keeps the limits already shown")
    }

    func testSearchedStartIsUsedAsAPlace() {
        planner.open(with: snap(following: false, fix: nil, simulated: true))
        planner.chooseOrigin(.place, snap())
        XCTAssertEqual(planner.editing, .start)
        planner.set(Place(name: "Central", address: nil, coordinate: GeoCoordinate(latitude: -33.883, longitude: 151.206)), for: .start)
        XCTAssertEqual(planner.originChoice, .place)
        XCTAssertEqual(planner.originEndpoint(snap())?.source, .searchedPlace)
    }
}

// MARK: Destination resolution

final class PlaceMatchTests: XCTestCase {
    private func place(_ name: String) -> Place { Place(name: name, address: nil, coordinate: townHall) }

    func testTheTappedNameWinsOverTheFirstAnswer() {
        let s = PlaceSuggestion(title: "Town Hall", subtitle: "Sydney NSW 2000", completion: nil)
        XCTAssertEqual(AppleMapsPlaceSearch.bestMatch(for: s, in: [place("Town Hall Stop"), place("Town Hall")])?.name, "Town Hall")
        XCTAssertEqual(AppleMapsPlaceSearch.bestMatch(for: s, in: [place("Town Hall Stop"), place("Sydney Town Hall")])?.name, "Sydney Town Hall")
        XCTAssertEqual(AppleMapsPlaceSearch.bestMatch(for: s, in: [place("town hall")])?.name, "town hall", "case doesn't matter")
    }

    func testAMismatchKeepsItsOwnNameRatherThanBorrowingTheTappedOne() {
        let s = PlaceSuggestion(title: "Town Hall", subtitle: "", completion: nil)
        let only = AppleMapsPlaceSearch.bestMatch(for: s, in: [place("Town Hall Stop")])
        XCTAssertEqual(only?.name, "Town Hall Stop", "never shown as Town Hall while routing to the stop")
        XCTAssertEqual(AppleMapsPlaceSearch.matchScore(s, only!), 1)
        XCTAssertEqual(AppleMapsPlaceSearch.bestMatch(for: s, in: [place("Central"), place("Museum")])?.name, "Central", "ties keep Apple's order")
        XCTAssertNil(AppleMapsPlaceSearch.bestMatch(for: s, in: []))
    }
}

// MARK: Contract: maply-route-preview/1

final class RoutePreviewContractTests: XCTestCase {
    func testTheExamplePreviewDecodesFaithfully() throws {
        let p = try RoutePreviewDecoding.plan(example("route-preview.json"))
        XCTAssertEqual(p.readiness, .planningPreview)
        XCTAssertFalse(p.isSample)
        XCTAssertEqual(p.routeMetres, 130)
        XCTAssertEqual(p.endpointGapMetres, 18)
        XCTAssertEqual(p.evidence.total, p.streetMetres, accuracy: 0.05, "evidence partitions street metres")
        XCTAssertEqual(p.legs.map(\.kind), [.endpointGap, .footpath, .crossing, .footpath, .endpointGap])
        XCTAssertNil(p.legs[2].lengthMetres, "crossings are not measured")
        XCTAssertEqual(p.legs[2].coordinates.count, 1)
        XCTAssertEqual(p.legs[2].streetName, "Side Street")
        XCTAssertEqual(p.legs[2].nearby?.kerbRampPresent, 1)
        XCTAssertEqual(p.legs[1].facing, "north")
        XCTAssertEqual(p.legs[3].evidence, EvidenceMetres(observed: 45, uncertain: 15, unknown: 0))
        XCTAssertEqual(p.legs[0].gapEnd, .origin)
        XCTAssertEqual(p.crossings, 1)
        XCTAssertEqual(p.observations, 9)
        XCTAssertEqual(p.imageryMonths, MonthRange(from: "2019-06", to: "2024-03"))
        XCTAssertEqual(p.imagery.olderThanThreeYears, 30)
        XCTAssertEqual(p.warnings.count, 6)
        XCTAssertEqual(p.warnings.first { $0.code == "steep_slope_observed" }?.severity, .prominent)
        XCTAssertEqual(p.release.graphVersion, try RoutePreviewDecoding.coverage(example("coverage.json")).graphVersion)
        XCTAssertEqual(p.imagery, ImageryAgeMetres(withinThreeYears: 100, olderThanThreeYears: 30, undated: 0, noObservation: 0))
        XCTAssertEqual(p.origin?.gapMetres, 16)
    }

    func testSlopeCountsAreTagsNeverInventedAsLevel() throws {
        let s = try RoutePreviewDecoding.plan(example("route-preview.json")).slope
        XCTAssertEqual(s.observationsWithoutSlope, 8)
        XCTAssertEqual(s.count(.steep), 1)
        XCTAssertEqual(s.entries.first, .init(feature: .footpath, axis: .longitudinal, category: .steep, count: 1))
        XCTAssertTrue(s.entries.contains(.init(feature: .footpath, axis: .cross, category: .apparentlyLevel, count: 1)))
        XCTAssertFalse(s.hasUnreadFeatures)
    }

    func testAnUnknownSlopeCategoryIsFlaggedNotDropped() throws {
        let data = try tampered("route-preview.json") { o in
            var s = o["slope_observations"] as! [String: Any]
            s["footpath"] = ["longitudinal": ["very_steep": 2]]
            o["slope_observations"] = s
        }
        XCTAssertTrue(try RoutePreviewDecoding.plan(data).slope.hasUnreadFeatures)
    }

    func testAnythingButANavigationOffUnverifiedPreviewIsRefused() throws {
        for change: (inout [String: Any]) -> Void in [
            { $0["navigation_allowed"] = true },
            { $0["status"] = "verified" },
            { $0["api_version"] = "maply-route-preview/2" },
            { $0.removeValue(forKey: "navigation_allowed") },
        ] {
            XCTAssertThrowsError(try RoutePreviewDecoding.plan(tampered("route-preview.json", change))) {
                XCTAssertEqual($0 as? RoutePlanningError, .invalidResponse)
            }
        }
    }

    func testAnUnfamiliarSeverityIsNeverPlayedDown() throws {
        let data = try tampered("route-preview.json") { o in
            var w = o["warnings"] as! [[String: Any]]
            w[0]["severity"] = "critical"
            o["warnings"] = w
        }
        XCTAssertEqual(try RoutePreviewDecoding.plan(data).warnings[0].severity, .prominent)
    }

    func testCoverageDecodesTheBoundaryAndLimits() throws {
        let c = try RoutePreviewDecoding.coverage(example("coverage.json"))
        let p = try RoutePreviewDecoding.plan(example("route-preview.json"))
        XCTAssertTrue(c.contains(GeoCoordinate(latitude: -33.89982, longitude: 151.20141)), "the example origin is inside")
        XCTAssertFalse(c.contains(quay))
        XCTAssertEqual(c.graphVersion, p.release.graphVersion)
        XCTAssertNotNil(c.limitMessages["preview_only"])
        XCTAssertTrue(p.limits.allSatisfy { c.limitMessages[$0] != nil }, "every route limit has wording")
    }

    func testRequestCarriesOnlyTheContractFields() throws {
        let r = RoutePlanRequest(origin: TripEndpoint(coordinate: quay, label: "A", source: .device(accuracy: 5)),
                                 destination: TripEndpoint(coordinate: townHall, label: "B", source: .searchedPlace))
        let with = try JSONSerialization.jsonObject(with: RoutePreviewDecoding.requestBody(r, expectedGraphVersion: "r1-x")) as! [String: Any]
        XCTAssertEqual(Set(with.keys), ["origin", "destination", "expected_graph_version"])
        XCTAssertEqual(with["origin"] as? [String: Double], ["lat": quay.latitude, "lng": quay.longitude])
        let without = try JSONSerialization.jsonObject(with: RoutePreviewDecoding.requestBody(r, expectedGraphVersion: nil)) as! [String: Any]
        XCTAssertEqual(Set(without.keys), ["origin", "destination"], "the service rejects unknown or null fields")
    }

    func testEveryExampleErrorMapsToAPlainFailure() throws {
        let all = try JSONSerialization.jsonObject(with: example("errors.json")) as! [String: Any]
        let status = ["outside_coverage": 422, "too_far_from_network": 422, "no_eligible_footpath_nearby": 422, "same_location": 422,
                      "no_route": 404, "snapshot_changed": 409, "invalid_request": 400, "data_unavailable": 503, "busy": 503, "route_timeout": 504]
        for (name, body) in all {
            let data = try JSONSerialization.data(withJSONObject: body)
            let code = ((body as! [String: Any])["error"] as! [String: Any])["code"] as! String
            let f = RoutePreviewDecoding.failure(status: status[code] ?? 400, data: data)
            switch code {
            case "snapshot_changed": XCTAssertEqual(f, .snapshotChanged)
            case "invalid_request": XCTAssertEqual(f, .planning(.serviceError))
            default:
                guard case .planning(let e) = f else { return XCTFail(name) }
                XCTAssertNotEqual(e, .serviceError, "\(name) should map to its own message")
            }
        }
        let d = RoutePreviewDecoding.failure(status: 404, data: try JSONSerialization.data(withJSONObject: all["no_route_disconnected"]!))
        XCTAssertEqual(d, .planning(.noRoute(.disconnected, originIsolated: true, destinationIsolated: false)))
    }

    func testBarrierExclusionsKeepTheirReasons() {
        let body = #"{"api_version":"maply-route-preview/1","error":{"code":"no_eligible_footpath_nearby","message":"x","details":{"which":"destination","max_m":40,"excluded_nearby":1,"excluded_reasons":["fixed_barrier_flagged","footpath_absent"]}}}"#
        XCTAssertEqual(RoutePreviewDecoding.failure(status: 422, data: Data(body.utf8)),
                       .planning(.noEligibleFootpathNearby(.destination, reasons: [.fixedBarrierFlagged, .footpathAbsent])))
    }
}

// MARK: HTTP client

final class MaplyRouteServiceTests: XCTestCase {
    private let request = RoutePlanRequest(origin: TripEndpoint(coordinate: quay, label: "A", source: .searchedPlace),
                                           destination: TripEndpoint(coordinate: townHall, label: "B", source: .searchedPlace))
    private let url = URL(string: "http://127.0.0.1:8765")!

    func testAChangedSnapshotReloadsCoverageAndAsksOnceMore() async throws {
        let changed = try JSONSerialization.data(withJSONObject: (JSONSerialization.jsonObject(with: example("errors.json")) as! [String: Any])["snapshot_changed"]!)
        let t = ScriptedTransport([{ (changed, 409) }, { (try example("coverage.json"), 200) }, { (try example("route-preview.json"), 200) }])
        let p = try await MaplyRouteService(baseURL: url, transport: t).plan(request)
        XCTAssertEqual(p.routeMetres, 130)
        XCTAssertEqual(t.sent.map { $0.url!.path() }, ["/v1/route-preview", "/v1/coverage", "/v1/route-preview"])
        let retried = try JSONSerialization.jsonObject(with: t.sent[2].httpBody!) as! [String: Any]
        XCTAssertEqual(retried["expected_graph_version"] as? String, try RoutePreviewDecoding.coverage(example("coverage.json")).graphVersion)
    }

    func testOnlyOneRetryOnAChangedSnapshot() async throws {
        let changed = try JSONSerialization.data(withJSONObject: (JSONSerialization.jsonObject(with: example("errors.json")) as! [String: Any])["snapshot_changed"]!)
        let t = ScriptedTransport([{ (changed, 409) }, { (try example("coverage.json"), 200) }, { (changed, 409) }])
        do { _ = try await MaplyRouteService(baseURL: url, transport: t).plan(request); XCTFail() }
        catch { XCTAssertEqual(error as? RoutePlanningError, .serviceError) }
    }

    func testOfflineCancelledAndLoadingAreDistinct() async throws {
        let s1 = MaplyRouteService(baseURL: url, transport: ScriptedTransport([{ throw URLError(.notConnectedToInternet) }]))
        do { _ = try await s1.plan(request); XCTFail() } catch { XCTAssertEqual(error as? RoutePlanningError, .unavailable) }

        let s2 = MaplyRouteService(baseURL: url, transport: ScriptedTransport([{ throw URLError(.cancelled) }]))
        do { _ = try await s2.plan(request); XCTFail() } catch { XCTAssertTrue(error is CancellationError) }

        let loading = try JSONSerialization.data(withJSONObject: (JSONSerialization.jsonObject(with: example("errors.json")) as! [String: Any])["data_unavailable"]!)
        let s3 = MaplyRouteService(baseURL: url, transport: ScriptedTransport([{ (loading, 503) }]))
        do { _ = try await s3.plan(request); XCTFail() } catch { XCTAssertEqual(error as? RoutePlanningError, .loading) }
    }

    func testOnlyLoopbackHTTPIsAcceptedForLocalTesting() {
        XCTAssertNotNil(RouteServiceConfiguration.loopbackURL("http://127.0.0.1:8765"))
        XCTAssertNotNil(RouteServiceConfiguration.loopbackURL("http://localhost:8765"))
        XCTAssertNil(RouteServiceConfiguration.loopbackURL("http://192.168.1.20:8765"))
        XCTAssertNil(RouteServiceConfiguration.loopbackURL("https://example.com"))
        XCTAssertNil(RouteServiceConfiguration.loopbackURL("off"))
    }

    func testDebugBuildsUseTheLocalServiceUnlessTurnedOff() async {
        let local = RouteServiceConfiguration.makeClient(environment: [:], deployed: nil, build: .init(debug: true, runsOnThisMac: true))
        XCTAssertTrue(local is MaplyRouteService)
        if let s = local as? MaplyRouteService { let base = await s.baseURL; XCTAssertEqual(base.absoluteString, "http://127.0.0.1:8765") }
        XCTAssertTrue(RouteServiceConfiguration.makeClient(environment: ["PP_ROUTE_API": "off"], deployed: nil, build: .init(debug: true, runsOnThisMac: true)) is NotConnectedRoutePlanningClient)
    }

    private let railway = URL(string: "https://atlas-api.up.railway.app")!
    private typealias C = RouteServiceConfiguration

    func testEveryBuildPicksItsEndpoint() {
        let mac = C.Build(debug: true, runsOnThisMac: true), phone = C.Build(debug: true, runsOnThisMac: false)
        let release = C.Build(debug: false, runsOnThisMac: false), releaseMac = C.Build(debug: false, runsOnThisMac: true)
        let loop = URL(string: "http://127.0.0.1:8765")!
        // Simulator and Mac keep the local service by default, even when a deployed URL exists.
        XCTAssertEqual(C.endpoint(environment: [:], deployed: railway, build: mac), .local(loop))
        // A debug build on a phone uses the deployed service: 127.0.0.1 there is the phone itself.
        XCTAssertEqual(C.endpoint(environment: [:], deployed: railway, build: phone), .deployed(railway))
        XCTAssertEqual(C.endpoint(environment: [:], deployed: nil, build: phone), .none(.noDeployedURL))
        // Release uses only the deployed service and ignores every debug override.
        XCTAssertEqual(C.endpoint(environment: [:], deployed: railway, build: release), .deployed(railway))
        XCTAssertEqual(C.endpoint(environment: [:], deployed: railway, build: releaseMac), .deployed(railway))
        XCTAssertEqual(C.endpoint(environment: [:], deployed: nil, build: release), .none(.noDeployedURL))
        XCTAssertEqual(C.endpoint(environment: ["PP_ROUTE_API": "http://127.0.0.1:8765", "PP_ROUTE_SAMPLE": "1"], deployed: railway, build: release), .deployed(railway))
    }

    func testExplicitOverridesAreHonouredOrRefusedNeverSwapped() {
        let mac = C.Build(debug: true, runsOnThisMac: true), phone = C.Build(debug: true, runsOnThisMac: false)
        XCTAssertEqual(C.endpoint(environment: ["PP_ROUTE_API": "http://localhost:9000"], deployed: railway, build: phone), .local(URL(string: "http://localhost:9000")!))
        XCTAssertEqual(C.endpoint(environment: ["PP_ROUTE_API": "https://staging.example.org"], deployed: railway, build: mac), .deployed(URL(string: "https://staging.example.org")!))
        XCTAssertEqual(C.endpoint(environment: ["PP_ROUTE_API": "off"], deployed: railway, build: phone), .none(.turnedOff))
        for bad in ["http://atlas-api.up.railway.app", "http://192.168.1.20:8765", "ftp://x.example.org", "railway", "https://"] {
            XCTAssertEqual(C.endpoint(environment: ["PP_ROUTE_API": bad], deployed: railway, build: mac), .none(.invalidOverride), bad)
        }
        XCTAssertEqual(C.endpoint(environment: ["PP_ROUTE_SAMPLE": "1"], deployed: railway, build: phone), .sample)
    }

    func testOnlyAPlainHTTPSBaseURLCountsAsDeployed() {
        XCTAssertEqual(C.deployedURL("https://atlas-api.up.railway.app"), railway)
        XCTAssertEqual(C.deployedURL(" https://Atlas-API.up.railway.app/ \n"), railway, "trimmed, lower-cased, trailing slash dropped")
        XCTAssertEqual(C.deployedURL("https://atlas.example.org:8443")?.absoluteString, "https://atlas.example.org:8443")
        for bad: String? in [nil, "", "$(MAPLY_ROUTE_API_URL)", "http://atlas-api.up.railway.app", "https://localhost", "https://127.0.0.1",
                             "https://user:pw@atlas.example.org", "https://atlas.example.org/v1", "https://atlas.example.org/?key=1",
                             "https://atlas.example.org/#x", "https://intranet", "atlas-api.up.railway.app"] {
            XCTAssertNil(C.deployedURL(bad), bad ?? "nil")
        }
    }

    func testTheDeployedURLKeyIsInTheBuiltInfoPlist() {
        // Present in this (Debug) build's plist, from MAPLY_ROUTE_API_URL. Empty until deployment.
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: C.infoKey) as? String)
    }

    func testRateLimitingAndGatewayPagesUseExistingStates() {
        XCTAssertEqual(RoutePreviewDecoding.failure(status: 429, data: Data("Too Many Requests".utf8)), .planning(.busy))
        let envelope = #"{"api_version":"maply-route-preview/1","error":{"code":"rate_limited","message":"x"}}"#
        XCTAssertEqual(RoutePreviewDecoding.failure(status: 429, data: Data(envelope.utf8)), .planning(.busy))
        for gateway in [502, 503, 504] {
            XCTAssertEqual(RoutePreviewDecoding.failure(status: gateway, data: Data("<html>Application failed to respond</html>".utf8)), .planning(.unavailable))
        }
        XCTAssertEqual(RoutePreviewDecoding.failure(status: 500, data: Data()), .planning(.serviceError))
        XCTAssertTrue(TripCopy.canRetry(.busy))
    }

    func testRequestsWaitLongEnoughForTheHostToWakeButNotForever() async throws {
        XCTAssertEqual(MaplyRouteService.requestTimeout, 120)
        let t = ScriptedTransport([{ (try example("coverage.json"), 200) }, { (try example("route-preview.json"), 200) }])
        let s = MaplyRouteService(baseURL: railway, transport: t)
        _ = try await s.coverage()
        _ = try await s.plan(RoutePlanRequest(origin: TripEndpoint(coordinate: quay, label: "A", source: .searchedPlace),
                                              destination: TripEndpoint(coordinate: townHall, label: "B", source: .searchedPlace)))
        XCTAssertEqual(t.sent.map(\.timeoutInterval), [120, 120], "both coverage and route requests")
        XCTAssertEqual(t.sent.count, 2, "one request each: no retry loop")
    }

    func testATimedOutRequestIsUnavailableNotRetried() async {
        let t = ScriptedTransport([{ throw URLError(.timedOut) }])
        do { _ = try await MaplyRouteService(baseURL: railway, transport: t).coverage(); XCTFail() }
        catch { XCTAssertEqual(error as? RoutePlanningError, .unavailable) }
        XCTAssertEqual(t.sent.count, 1)
    }

    func testARateLimitedCoverageRequestFailsSoTheCoreLimitsStillShow() async {
        let t = ScriptedTransport([{ (Data("slow down".utf8), 429) }])
        do { _ = try await MaplyRouteService(baseURL: railway, transport: t).coverage(); XCTFail() }
        catch { XCTAssertEqual(error as? RoutePlanningError, .busy) }
        XCTAssertEqual(t.sent.first?.url?.absoluteString, "https://atlas-api.up.railway.app/v1/coverage")
    }
}


// MARK: Fallbacks, help map and health

struct StubWalking: WalkingDirections {
    var route: WalkingRoute?
    func walkingRoute(from: GeoCoordinate, to: GeoCoordinate) async throws -> WalkingRoute {
        guard let route else { throw WalkingDirectionsError.noRoute }
        return route
    }
}

/// Replies with headers, in order.
final class HeaderTransport: HTTPTransport, @unchecked Sendable {
    var replies: [(Data, Int, [String: String])]
    var sent: [URLRequest] = []
    init(_ replies: [(Data, Int, [String: String])]) { self.replies = replies }
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        sent.append(request)
        let (d, s, h) = replies.removeFirst()
        return (d, HTTPURLResponse(url: request.url!, statusCode: s, httpVersion: nil, headerFields: h)!)
    }
}

@MainActor
final class TripFallbackTests: XCTestCase {
    private let destination = Place(name: "Town Hall", address: nil, coordinate: townHall)
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "TripFallbackTests-\(UUID().uuidString)")!
    }

    private func planner(_ client: RoutePlanningClient, walking: WalkingDirections) -> TripPlanner {
        TripPlanner(search: StubPlaceSearch(), client: client, walking: walking, helpMap: HelpMapList(defaults: defaults),
                    debounce: .milliseconds(10), now: { t0 })
    }
    private let s = TripLocationSnapshot(followingDevice: true, deviceFix: fix(), character: quay, characterSimulated: false)

    private func settle(_ p: TripPlanner) async { await waitUntil { p.phase != .planning } }

    func testANoRouteAnswerFallsBackToAppleWalkingWithTheReason() async {
        let client = RecordingClient()
        client.result = .failure(NoRouteAnswer(error: .tooFarFromNetwork(.destination, maxMetres: 250), straightLineMetres: 1234))
        let walk = WalkingRoute(coordinates: [quay, GeoCoordinate(latitude: -33.866, longitude: 151.208), townHall],
                                distanceMetres: 1600, expectedTravelTime: 1200)
        let p = planner(client, walking: StubWalking(route: walk))
        p.open(with: s); p.set(destination, for: .destination); p.plan(s)
        await settle(p)
        guard case .fallback(let f) = p.phase else { return XCTFail("\(p.phase)") }
        XCTAssertEqual(f.tier, .standardWalking)
        XCTAssertEqual(f.line, walk.coordinates)
        XCTAssertEqual(f.distanceMetres, 1600)
        XCTAssertEqual(f.straightLineMetres, 1234, "the service's straight line is used when sent")
        XCTAssertEqual(f.reason, .tooFarFromNetwork(.destination, maxMetres: 250))
        XCTAssertEqual(f.gap, townHall, "the end the service named is the gap")
        XCTAssertEqual(p.gameRoute?.line, [], "Apple's line is never painted in the game")
        XCTAssertTrue(TripCopy.fallbackDetail(f).contains("isn't checked for wheelchairs"))
    }

    func testWhenAppleMapsFailsTooTheStraightLineIsShown() async {
        let client = RecordingClient()
        client.result = .failure(RoutePlanningError.noRoute(.disconnected, originIsolated: false, destinationIsolated: false))
        let p = planner(client, walking: StubWalking(route: nil))
        p.open(with: s); p.set(destination, for: .destination); p.plan(s)
        await settle(p)
        guard case .fallback(let f) = p.phase else { return XCTFail("\(p.phase)") }
        XCTAssertEqual(f.tier, .straightLine)
        XCTAssertEqual(f.line, [quay, townHall])
        XCTAssertEqual(f.distanceMetres, quay.distance(to: townHall), accuracy: 0.5)
        XCTAssertNil(f.gapEnd, "both ends in the network: the midpoint is the gap")
        XCTAssertEqual(f.gap.latitude, (quay.latitude + townHall.latitude) / 2, accuracy: 1e-9)
        XCTAssertTrue(TripCopy.fallbackDetail(f).contains(TripCopy.distance(f.straightLineMetres)))
    }

    func testServiceTroubleKeepsItsRetryAndNeverFallsBack() async {
        for e: RoutePlanningError in [.unavailable, .busy, .serviceError, .timedOut, .loading] {
            let client = RecordingClient(); client.result = .failure(e)
            let p = planner(client, walking: StubWalking(route: WalkingRoute(coordinates: [quay, townHall], distanceMetres: 1, expectedTravelTime: nil)))
            p.open(with: s); p.set(destination, for: .destination); p.plan(s)
            await settle(p)
            XCTAssertEqual(p.phase, .failed(e))
            XCTAssertTrue(TripCopy.canRetry(e))
        }
    }

    func testTheServiceThrowsANoRouteAnswerWithTheStraightLine() async {
        let body = #"{"api_version":"maply-route-preview/1","error":{"code":"no_route","message":"x","details":{"reason":"disconnected","origin_in_main_network":true,"destination_in_main_network":false,"straight_line_m":812.5}}}"#
        let t = ScriptedTransport([{ (Data(body.utf8), 404) }])
        let r = RoutePlanRequest(origin: TripEndpoint(coordinate: quay, label: "A", source: .searchedPlace),
                                 destination: TripEndpoint(coordinate: townHall, label: "B", source: .searchedPlace))
        do { _ = try await MaplyRouteService(baseURL: URL(string: "http://127.0.0.1:8765")!, transport: t).plan(r); XCTFail() }
        catch {
            XCTAssertEqual(error as? NoRouteAnswer, NoRouteAnswer(error: .noRoute(.disconnected, originIsolated: false, destinationIsolated: true),
                                                                  straightLineMetres: 812.5))
        }
        XCTAssertNil(RoutePreviewDecoding.straightLineMetres(Data(#"{"error":{"code":"no_route","details":{}}}"#.utf8)), "older services omit it")
    }

    func testHelpMapGapsPersistDeduplicateAndOpenAsDestinations() async {
        let client = RecordingClient()
        client.result = .failure(NoRouteAnswer(error: .outsideCoverage(.destination), straightLineMetres: nil))
        let p = planner(client, walking: StubWalking(route: nil))
        p.open(with: s); p.set(destination, for: .destination); p.plan(s)
        await settle(p)
        XCTAssertFalse(p.gapSaved)
        p.saveGap(); p.saveGap()
        XCTAssertTrue(p.gapSaved)
        XCTAssertEqual(p.helpMap.gaps.count, 1, "saving twice keeps one")
        XCTAssertEqual(p.helpMap.gaps.first?.name, TripCopy.gapNearDestination, "the app's own label, never the Apple Maps name")
        let rounded = GeoCoordinate(latitude: HelpMapGap.rounded(townHall.latitude), longitude: HelpMapGap.rounded(townHall.longitude))
        XCTAssertEqual(p.helpMap.gaps.first?.coordinate, rounded, "kept to about 11 m")
        XCTAssertEqual(p.helpMap.gaps.first?.reason, TripCopy.gapReason(.outsideCoverage(.destination)))

        let reloaded = HelpMapList(defaults: defaults)
        XCTAssertEqual(reloaded.gaps, p.helpMap.gaps, "kept across launches")

        p.endTrip()
        p.openGap(reloaded.gaps[0], with: s)
        XCTAssertEqual(p.destination?.coordinate, rounded)
        XCTAssertTrue(p.isOpen)
        reloaded.remove(reloaded.gaps[0].id)
        XCTAssertTrue(HelpMapList(defaults: defaults).gaps.isEmpty)
    }

    func testHealthDecodesWithAndWithoutTheInstanceBlock() {
        let full = #"{"status":"ready","api_version":"maply-route-preview/1","release_id":3,"graph_version":"r3-abc","instance":{"started_at":"2026-11-27T01:00:00Z","uptime_s":42.5,"startup_s":31.2,"snapshot_source":"file","loaded_at":"2026-11-27T01:00:31Z"}}"#
        guard case .ready(let h) = RoutePreviewDecoding.health(status: 200, data: Data(full.utf8), retryAfter: nil) else { return XCTFail() }
        XCTAssertEqual(h.releaseId, 3); XCTAssertEqual(h.graphVersion, "r3-abc")
        XCTAssertEqual(h.instance, .init(startedAt: "2026-11-27T01:00:00Z", uptimeSeconds: 42.5, startupSeconds: 31.2,
                                         snapshotSource: "file", loadedAt: "2026-11-27T01:00:31Z"))
        let old = #"{"status":"ready","api_version":"maply-route-preview/1","release_id":1,"graph_version":"r1-x"}"#
        guard case .ready(let o) = RoutePreviewDecoding.health(status: 200, data: Data(old.utf8), retryAfter: nil) else { return XCTFail() }
        XCTAssertNil(o.instance)
        let loading = #"{"api_version":"maply-route-preview/1","error":{"code":"data_unavailable","message":"x","details":{"reason":"loading"}}}"#
        XCTAssertEqual(RoutePreviewDecoding.health(status: 503, data: Data(loading.utf8), retryAfter: "30"), .loading(retryAfter: 30))
        XCTAssertEqual(RoutePreviewDecoding.health(status: 503, data: Data("<html>".utf8), retryAfter: nil), .other(status: 503))
    }

    func testWakingPollsWhileLoadingThenCallsAColdStart() async {
        let loading = Data(#"{"api_version":"maply-route-preview/1","error":{"code":"data_unavailable","message":"x","details":{"reason":"loading"}}}"#.utf8)
        let ready = Data(#"{"status":"ready","release_id":1,"graph_version":"r1-x","instance":{"uptime_s":7,"startup_s":5,"snapshot_source":"database"}}"#.utf8)
        let t = HeaderTransport([(loading, 503, ["Retry-After": "30"]), (Data("<html>".utf8), 502, [:]), (ready, 200, [:])])
        var now = t0
        let waker = RouteServiceWaker(endpoint: .deployed(URL(string: "https://atlas.example.org")!), transport: t,
                                      clock: { now }, sleep: { _ in now = now.addingTimeInterval(2) })
        await waker.run()
        guard case .awake(let r) = waker.state else { return XCTFail("\(waker.state)") }
        XCTAssertEqual(r.attempts, 3)
        XCTAssertEqual(r.elapsed, 4, accuracy: 0.01)
        XCTAssertEqual(t.sent.map { $0.url!.path() }, ["/v1/health", "/v1/health", "/v1/health"])
        XCTAssertTrue(t.sent.allSatisfy { $0.timeoutInterval <= 120 })
        XCTAssertEqual(r.health.instance?.snapshotSource, "database")
        XCTAssertTrue(RouteServiceWaker.verdict(elapsed: r.elapsed, uptime: 7).hasPrefix("Cold start: the service started 7.0 s"))
        XCTAssertEqual(RouteServiceWaker.verdict(elapsed: 0.4, uptime: 600), "Already awake (up 10 min).")
    }

    func testWakingGivesUpAfter120Seconds() async {
        let loading = Data(#"{"api_version":"maply-route-preview/1","error":{"code":"data_unavailable","message":"x","details":{"reason":"loading"}}}"#.utf8)
        let t = HeaderTransport(Array(repeating: (loading, 503, [:]), count: 80))
        var now = t0
        let waker = RouteServiceWaker(endpoint: .local(URL(string: "http://127.0.0.1:8765")!), transport: t,
                                      clock: { now }, sleep: { _ in now = now.addingTimeInterval(2) })
        await waker.run()
        guard case .failed(.timedOut, let elapsed, .some(503)) = waker.state else { return XCTFail("\(waker.state)") }
        XCTAssertGreaterThanOrEqual(elapsed, 120)
        XCTAssertEqual(t.sent.count, 60, "every 2 s for 120 s")
    }

    func testSampleOrNoServiceHasNothingToWake() async {
        for e: RouteServiceConfiguration.Endpoint in [.sample, .none(.turnedOff), .none(.noDeployedURL)] {
            let w = RouteServiceWaker(endpoint: e, transport: HeaderTransport([]))
            XCTAssertNil(w.baseURL)
            await w.run()
            XCTAssertEqual(w.state, .idle)
            XCTAssertTrue(RouteServiceWaker.describe(e).detail?.contains("nothing to wake") == true
                          || RouteServiceWaker.describe(e).detail?.contains("no service to wake") == true)
        }
    }
}

final class RoutePreviewAdditionsTests: XCTestCase {
    private func withAdditions() throws -> Data {
        try tampered("route-preview.json") { o in
            o["plan_tier"] = "through_known_problems"
            var s = o["summary"] as! [String: Any]
            s["mapped_path_m"] = 40.0; s["known_problem_m"] = 25.0
            s["grade_m"] = ["gentle_m": 100.0, "moderate_m": 30.0, "steep_m": 10.0, "no_data_m": 30.0]
            s["grade_source"] = ["name": "NSW 5 m DEM", "approximate": true]
            o["summary"] = s
            var legs = o["legs"] as! [[String: Any]]
            legs[1]["known_problems"] = ["footpath_absent"]
            legs[1]["grade"] = ["max_pct": 9.4, "gentle_m": 40.0, "moderate_m": 20.0, "steep_m": 10.0, "no_data_m": 0.0]
            legs[2]["mapped"] = ["source": "openstreetmap", "osm_node_id": 99, "crossing": "traffic_signals", "kerb": "lowered",
                                 "tactile_paving": "yes", "signals": true]
            legs.insert(["index": 10, "kind": "mapped_path", "osm_way_ids": [123, 456], "highway": "footway", "name": "Park Walk",
                         "surface": "paving_stones", "width": NSNull(), "incline": NSNull(), "wheelchair": "no", "length_m": 40.0,
                         "evidence": "mapped", "grade": NSNull(), "known_problems": ["mapped_wheelchair_no"],
                         "geometry": ["type": "LineString", "coordinates": [[151.2014, -33.8998], [151.2018, -33.8997]]]], at: 4)
            o["legs"] = legs
            var w = o["warnings"] as! [[String: Any]]
            w.append(["code": "mapped_steps", "severity": "prominent", "leg": 10, "at": NSNull(), "observed_on": NSNull(), "message": "Steps are mapped here."])
            w.append(["code": "a_future_code", "severity": "info", "leg": NSNull(), "at": NSNull(), "observed_on": NSNull(), "message": "Something new."])
            o["warnings"] = w
            var l = o["limits"] as! [String]
            l += ["osm_paths_mapped_not_surveyed", "grade_from_elevation_model", "through_known_problems"]
            o["limits"] = l
        }
    }

    /// The server's own generated payloads for each new tier decode with nothing skipped.
    func testServerGeneratedTierExamplesDecode() throws {
        let mapped = try RoutePreviewDecoding.plan(example("route-preview-mapped.json"))
        XCTAssertEqual(mapped.tier, .mappedPaths)
        XCTAssertEqual(mapped.unreadItems, 0)
        XCTAssertGreaterThan(mapped.mappedPathMetres, 100)
        let path = try XCTUnwrap(mapped.legs.first { $0.kind == .mappedPath })
        XCTAssertEqual(path.mappedTags?.osmWayIds, [9001])
        XCTAssertEqual(path.mappedTags?.surface, "asphalt")
        XCTAssertEqual(mapped.grade?.steep, 100)
        XCTAssertEqual(mapped.gradeSource?.approximate, true)
        XCTAssertTrue(mapped.warnings.contains { $0.code == "steep_grade_mapped" })

        let crossing = try RoutePreviewDecoding.plan(example("route-preview-crossing.json"))
        XCTAssertEqual(crossing.unreadItems, 0)
        let c = try XCTUnwrap(crossing.legs.first { $0.kind == .crossing })
        XCTAssertEqual(c.mapped, MappedCrossing(osmNodeId: 12, crossing: "traffic_signals", kerb: "lowered", tactilePaving: nil, signals: true))

        let problems = try RoutePreviewDecoding.plan(example("route-preview-known-problems.json"))
        XCTAssertEqual(problems.tier, .throughKnownProblems)
        XCTAssertEqual(problems.unreadItems, 0)
        XCTAssertEqual(problems.knownProblemMetres, 40)
        XCTAssertTrue(problems.legs.contains { $0.knownProblems == ["footpath_absent"] })
    }

    func testTheAdditionsDecode() throws {
        let p = try RoutePreviewDecoding.plan(withAdditions())
        XCTAssertEqual(p.tier, .throughKnownProblems)
        XCTAssertEqual(p.mappedPathMetres, 40); XCTAssertEqual(p.knownProblemMetres, 25)
        XCTAssertEqual(p.grade, GradeMetres(gentle: 100, moderate: 30, steep: 10, noData: 30))
        XCTAssertEqual(p.gradeSource, GradeSource(name: "NSW 5 m DEM", approximate: true))
        XCTAssertEqual(p.legs[1].knownProblems, ["footpath_absent"])
        XCTAssertEqual(p.legs[1].grade?.maxPercent, 9.4)
        XCTAssertEqual(p.legs[2].mapped, MappedCrossing(osmNodeId: 99, crossing: "traffic_signals", kerb: "lowered", tactilePaving: "yes", signals: true))
        let m = try XCTUnwrap(p.legs.first { $0.kind == .mappedPath })
        XCTAssertEqual(m.mappedTags, MappedPathTags(osmWayIds: [123, 456], highway: "footway", name: "Park Walk", surface: "paving_stones",
                                                   width: nil, incline: nil, wheelchair: "no"))
        XCTAssertEqual(m.coordinates.count, 2)
        XCTAssertTrue(m.hasKnownProblem)
        XCTAssertEqual(TripCopy.legTitle(m), "Park Walk: mapped path (OpenStreetMap), not surveyed")
        XCTAssertEqual(TripCopy.mappedCrossing(p.legs[2].mapped!),
                       "Mapped in OpenStreetMap as a crossing with traffic signals, lowered kerb, tactile paving, not checked by Maply.")
        XCTAssertEqual(p.unreadItems, 0)

        let groups = RouteSummary.groups(for: p, origin: nil, destinationName: "X")
        XCTAssertEqual(groups.first { $0.code == "mapped_steps" }?.heading, "Steps mapped in OpenStreetMap")
        XCTAssertEqual(groups.first { $0.code == "a_future_code" }?.heading, "Survey note", "unknown codes show generically")
        XCTAssertEqual(RouteSummary.observedTitle(groups.filter { $0.tier == .observed }), TripCopy.observedOrMappedTitle)
        XCTAssertTrue(RouteSummary.headerLine(p, groups: groups).contains("in map data"))
        XCTAssertNotNil(TripCopy.tierTitle(p.tier))
        XCTAssertTrue(TripCopy.tierDetail(p.tier)!.contains("marked red"))
        for code in ["osm_paths_mapped_not_surveyed", "grade_from_elevation_model", "through_known_problems"] {
            XCTAssertNotEqual(TripCopy.fallbackLimit(code), TripCopy.fallbackLimit("new"), code)
        }
    }

    func testAnOlderResponseWithoutTheAdditionsStillDecodes() throws {
        let p = try RoutePreviewDecoding.plan(example("route-preview.json"))
        XCTAssertEqual(p.tier, .surveyed)
        XCTAssertNil(TripCopy.tierTitle(p.tier))
        XCTAssertEqual(p.mappedPathMetres, 0); XCTAssertEqual(p.knownProblemMetres, 0)
        XCTAssertNil(p.grade); XCTAssertNil(p.gradeSource)
        XCTAssertTrue(p.legs.allSatisfy { $0.knownProblems.isEmpty && $0.grade == nil && $0.mapped == nil })
    }

    func testUnknownLegKindsAndTiersAreToleratedAndSaidSo() throws {
        let data = try tampered("route-preview.json") { o in
            o["plan_tier"] = "teleport"
            var legs = o["legs"] as! [[String: Any]]
            legs.append(["index": 20, "kind": "ferry", "length_m": 300.0,
                         "geometry": ["type": "LineString", "coordinates": [[151.2, -33.9], [151.21, -33.9]]]])
            legs.append(["index": "not a number", "kind": 5])          // unreadable: skipped, not fatal
            o["legs"] = legs
            var s = o["summary"] as! [String: Any]
            s["grade_m"] = "garbled"                                    // a broken extra reads as absent
            o["summary"] = s
        }
        let p = try RoutePreviewDecoding.plan(data)
        XCTAssertEqual(p.tier, .other("teleport"))
        XCTAssertNotNil(TripCopy.tierTitle(p.tier))
        XCTAssertEqual(p.legs.last?.kind, .unrecognised)
        XCTAssertEqual(p.legs.last?.rawKind, "ferry")
        XCTAssertEqual(p.unreadItems, 1)
        XCTAssertNil(p.grade)
        XCTAssertEqual(RouteSummary.groups(for: p, origin: nil, destinationName: "X").first?.code, "unread_items")
    }

    @MainActor
    func testMappedAndProblemLegsArePaintedDifferentlyInTheGame() async throws {
        let p = try RoutePreviewDecoding.plan(withAdditions())
        let client = RecordingClient(); client.result = .success(p)
        let tp = TripPlanner(search: StubPlaceSearch(), client: client, now: { t0 })
        let s = TripLocationSnapshot(followingDevice: true, deviceFix: fix(), character: quay, characterSimulated: false)
        tp.open(with: s); tp.set(Place(name: "X", address: nil, coordinate: townHall), for: .destination)
        tp.plan(s)
        await waitUntil { if case .preview = tp.phase { true } else { false } }
        let route = try XCTUnwrap(tp.gameRoute)
        XCTAssertEqual(route.pieces.map(\.style), [.knownProblem, .knownProblem], "known problems outrank mapped")
        let mesh = RouteOverlay.mesh(route)
        XCTAssertTrue(mesh.vertices.contains { $0.kind == GroundKind.routeProblem })
        let mappedOnly = GameRoute(line: [quay, townHall], destination: townHall, name: "T",
                                   pieces: [.init(style: .mapped, points: [quay, townHall])])
        XCTAssertTrue(RouteOverlay.mesh(mappedOnly).vertices.contains { $0.kind == GroundKind.routeMapped })
    }
}

// MARK: Summary and wording

final class RouteSummaryTests: XCTestCase {
    func testServiceWarningsAreGroupedProminentFirstWithEveryInstanceKept() {
        let legs = [RouteLeg(id: 1, kind: .footpath, coordinates: [], streetName: "Pitt Street")]
        let p = plan(legs: legs, warnings: [
            warning(0, "endpoint_gap_not_assessed", .info),
            warning(1, "crossing_unverified", .prominent, leg: 2),
            warning(2, "steep_slope_observed", .prominent, leg: 1, on: "2021-03"),
            warning(3, "crossing_unverified", .prominent, leg: 4),
        ])
        let g = RouteSummary.groups(for: p, origin: nil, destinationName: "Town Hall")
        XCTAssertEqual(g.map(\.code), ["steep_slope_observed", "crossing_unverified", "endpoint_gap_not_assessed", "entrance_not_checked"])
        XCTAssertEqual(g[1].items.count, 2)
        XCTAssertEqual(g[1].summary, "2 crossings")
        XCTAssertEqual(g[0].items[0].context?.hasPrefix("Pitt Street · Photo from "), true)
        XCTAssertTrue(g[0].items[0].context?.hasSuffix("2021") == true)
    }

    func testMissingSlopeTagsAreInformationNeverSilence() {
        let p = plan(warnings: [warning(0, "crossing_unverified", .prominent), warning(1, "endpoint_gap_not_assessed", .info)],
                     observations: 9, slope: SlopeObservations(observationsWithoutSlope: 8))
        let g = RouteSummary.groups(for: p, origin: nil, destinationName: "X")
        let slope = g.first { $0.code == "slope_not_recorded" }
        XCTAssertEqual(slope?.severity, .info, "slopes never change the route, so this informs rather than warns")
        XCTAssertEqual(slope?.items.first?.message, "8 of 9 survey photos along this route have no slope tag. Slope there is unknown, not level.")
        XCTAssertEqual(g.map(\.code), ["crossing_unverified", "endpoint_gap_not_assessed", "slope_not_recorded", "entrance_not_checked"])
        let none = RouteSummary.groups(for: plan(observations: 0), origin: nil, destinationName: "X")
        XCTAssertNotNil(none.first { $0.code == "slope_not_recorded" })
        let tagged = RouteSummary.groups(for: plan(observations: 2, slope: SlopeObservations(observationsWithoutSlope: 0)), origin: nil, destinationName: "X")
        XCTAssertNil(tagged.first { $0.code == "slope_not_recorded" })
    }

    func testBlockagesRankFirstWhereverTheyAreOnTheRoute() {
        let p = plan(warnings: [
            warning(0, "footpath_unknown", .prominent, leg: 1),
            warning(1, "crossing_unverified", .prominent, leg: 2),
            warning(2, "connector_inferred", .prominent),
            warning(3, "steep_slope_observed", .prominent),
            warning(4, "temporary_obstruction_observed", .prominent),
            warning(5, "blocking_permanence_unknown", .prominent),     // last on the route
            warning(6, "something_new", .prominent),
        ])
        let codes = RouteSummary.groups(for: p, origin: TripEndpoint(coordinate: quay, label: "", source: .simulatedCharacter), destinationName: "X").map(\.code)
        XCTAssertEqual(Array(codes.prefix(8)), ["simulated_start", "blocking_permanence_unknown", "temporary_obstruction_observed", "steep_slope_observed",
                                                "something_new", "footpath_unknown", "connector_inferred", "crossing_unverified"])
    }

    func testTheLargestUnsurveyedStretchIsShownFirstWithTheTotal() {
        let legs = [RouteLeg(id: 1, kind: .footpath, coordinates: [], streetName: "Bent Street", evidence: EvidenceMetres(observed: 88, unknown: 1)),
                    RouteLeg(id: 3, kind: .footpath, coordinates: [], streetName: "Young Street", evidence: EvidenceMetres(observed: 99, unknown: 49))]
        let p = plan(legs: legs, warnings: [warning(0, "footpath_unknown", .prominent, leg: 1, "1 m of this footpath has no observation."),
                                            warning(1, "footpath_unknown", .prominent, leg: 3, "49 m of this footpath has no observation.")])
        let g = RouteSummary.groups(for: p, origin: nil, destinationName: "X").first { $0.code == "footpath_unknown" }!
        XCTAssertEqual(g.items.first?.message, "49 m of this footpath has no observation.")
        XCTAssertEqual(g.summary, "50 m in 2 places")
        XCTAssertEqual(TripCopy.groupHeading(g), "Footpath not surveyed · 50 m in 2 places")
    }

    func testATruncatedWarningListSaysSoFirst() {
        var p = plan(warnings: [warning(0, "blocking_permanence_unknown", .prominent)])
        p.warningsTruncated = true
        let g = RouteSummary.groups(for: p, origin: nil, destinationName: "X")
        XCTAssertEqual(g.first?.code, "warnings_truncated")
        XCTAssertEqual(g.first?.severity, .prominent)
    }

    func testGapWordingSaysStartNotOrigin() {
        let legs = [RouteLeg(id: 0, kind: .endpointGap, coordinates: [], lengthMetres: 5, gapEnd: .origin)]
        let p = plan(legs: legs, warnings: [warning(0, "endpoint_gap_not_assessed", .info, leg: 0, "The 5 m between the origin and the footpath is not assessed.")])
        let g = RouteSummary.groups(for: p, origin: nil, destinationName: "X").first { $0.code == "endpoint_gap_not_assessed" }!
        XCTAssertEqual(g.items.first?.message, "The 5 m between the start and the footpath isn't assessed.")
    }

    func testTheDestinationEndIsWhereTheRouteEndsNotStarts() {
        let server = "No usable footpath was found right beside the destination, so the route starts from the nearest one, 48 m away on Bathurst Street. The way there is not assessed."
        let legs = [RouteLeg(id: 7, kind: .endpointGap, coordinates: [], lengthMetres: 48, gapEnd: .destination)]
        let p = plan(legs: legs, warnings: [warning(0, "endpoint_extended_match", .prominent, leg: 7, server)])
        let g = RouteSummary.groups(for: p, origin: nil, destinationName: "X").first { $0.code == "endpoint_extended_match" }!
        XCTAssertEqual(g.items.first?.message,
                       "No usable footpath was found right beside the destination, so the route ends at the nearest one, 48 m away on Bathurst Street. The way from there to the destination isn't assessed.")
        XCTAssertEqual(g.items.first?.leg, 7, "kept so the map can show where")
        let start = TripCopy.extendedMatch("No usable footpath was found right beside the origin, so the route starts from the nearest one, 30 m away on George Street. The way there is not assessed.", end: .origin)
        XCTAssertEqual(start, "No usable footpath was found right beside the start, so the route starts from the nearest one, 30 m away on George Street. The way from the start to there isn't assessed.")
    }

    func testObservedProblemsAndUnknownsAreSeparateTiers() {
        XCTAssertEqual(RouteSummary.tier("steep_slope_observed"), .observed)
        XCTAssertEqual(RouteSummary.tier("blocking_permanence_unknown"), .observed, "a blockage a photo showed is observed")
        XCTAssertEqual(RouteSummary.tier("something_new"), .observed, "unfamiliar codes are never played down")
        XCTAssertEqual(RouteSummary.tier("crossing_unverified"), .unknown)
        XCTAssertEqual(RouteSummary.tier("footpath_unknown"), .unknown)
        XCTAssertEqual(RouteSummary.tier("simulated_start"), .notice)
    }

    func testTheHeaderCountsWhatTheListShowsAndNeverGivesAVerdict() {
        var p = plan(warnings: [warning(0, "crossing_unverified", .prominent), warning(1, "steep_slope_observed", .prominent),
                                warning(2, "steep_slope_observed", .prominent)])
        p.crossings = 3; p.sharedSurfaceTransitions = 1; p.evidence = EvidenceMetres(observed: 640, uncertain: 0.4, unknown: 200); p.endpointGapMetres = 69
        let line = RouteSummary.headerLine(p, groups: RouteSummary.groups(for: p, origin: nil, destinationName: "X"))
        XCTAssertEqual(line, "2 problems seen in survey photos · 4 crossings not checked · 200 m not surveyed · 69 m at the ends not assessed")
        var clean = plan(); clean.endpointGapMetres = 0; clean.evidence = EvidenceMetres(observed: 300)
        XCTAssertEqual(RouteSummary.headerLine(clean, groups: []), TripCopy.previewLine, "nothing to count is never called clear")
    }

    func testShortCheckSummarySeparatesReportedProblemsFromUnknowns() {
        var p = plan(warnings: [warning(0, "crossing_unverified", .prominent),
                                warning(1, "steep_slope_observed", .prominent)])
        p.crossings = 1
        p.sharedSurfaceTransitions = 1
        let groups = RouteSummary.groups(for: p, origin: nil, destinationName: "X")
        XCTAssertEqual(RouteSummary.checkSummary(p, groups: groups), "1 reported problem · 2 unchecked crossings")
        p.sharedSurfaceTransitions = 0
        XCTAssertEqual(RouteSummary.checkSummary(p, groups: []), "1 unchecked crossing")
        p.crossings = 0
        XCTAssertEqual(RouteSummary.checkSummary(p, groups: []), "What’s unchecked")
    }

    func testCrowdedCrossingMarkersMoveAsideEachADifferentWay() {
        let start = GeoCoordinate(latitude: -33.8688, longitude: 151.2093)
        let near = GeoCoordinate(latitude: -33.86885, longitude: 151.20935)       // about 7 m away
        let far = GeoCoordinate(latitude: -33.8720, longitude: 151.2093)
        let legs = [RouteLeg(id: 1, kind: .crossing, coordinates: [start]), RouteLeg(id: 2, kind: .crossing, coordinates: [near]),
                    RouteLeg(id: 3, kind: .crossing, coordinates: [far])]
        let o = RouteLines.markerOffsets(legs, avoiding: [start])
        XCTAssertNotNil(o[1], "moves off the start pin")
        XCTAssertNotNil(o[2])
        XCTAssertNotEqual(o[1], o[2], "and off each other")
        XCTAssertNil(o[3], "a marker on its own stays put")
    }

    func testMixedLegsAreMixedWithNoThreshold() {
        XCTAssertEqual(EvidenceMetres(observed: 99, unknown: 1).style, .mixed(leastKnown: .unknown))
        XCTAssertEqual(EvidenceMetres(observed: 1, unknown: 99).style, .mixed(leastKnown: .unknown), "1% observed is still partly observed")
        XCTAssertEqual(EvidenceMetres(observed: 40, uncertain: 2).style, .mixed(leastKnown: .uncertain))
        XCTAssertEqual(EvidenceMetres(observed: 40).style, .whole(.observed))
        XCTAssertEqual(EvidenceMetres(unknown: 5).style, .whole(.unknown))
        XCTAssertEqual(EvidenceMetres().style, .whole(.unknown), "nothing reported is never shown as observed")
    }

    func testCrossingsAreNumberedAndNeverInstructions() {
        let legs = [RouteLeg(id: 0, kind: .footpath, coordinates: [], designation: .pedestrian),
                    RouteLeg(id: 1, kind: .crossing, coordinates: [], streetName: "Hunter Street"),
                    RouteLeg(id: 2, kind: .footpath, coordinates: [], streetName: "Bent Street"),
                    RouteLeg(id: 3, kind: .sharedSurfaceTransition, coordinates: [], streetName: "Loftus Lane")]
        let p = plan(legs: legs)
        XCTAssertEqual(p.junctionNumbers, [1: 1, 3: 2])
        XCTAssertEqual(TripCopy.legTitle(legs[1], number: 1), "1. Crossing of Hunter Street")
        XCTAssertEqual(TripCopy.legTitle(legs[0]), "Pedestrian street")
        XCTAssertFalse(legs.map { TripCopy.legTitle($0) }.contains { $0.hasPrefix("Cross ") })
        XCTAssertFalse(TripCopy.legAccessibility(legs[1], number: 1).contains("·"))
    }

    func testAtAGlanceStatesTheThreeKindsOfEvidenceInMetres() {
        var p = plan(); p.evidence = EvidenceMetres(observed: 660, uncertain: 39, unknown: 96); p.crossings = 4; p.sharedSurfaceTransitions = 1
        let f = Dictionary(uniqueKeysWithValues: RouteSummary.facts(p).map { ($0.label, $0.value) })
        XCTAssertEqual(f[TripCopy.evidence(.observed)], "660 m")
        XCTAssertEqual(f[TripCopy.evidence(.uncertain)], "39 m")
        XCTAssertEqual(f[TripCopy.evidence(.unknown)], "96 m")
        XCTAssertEqual(f["Crossings not checked"], "5")
    }

    func testLimitsNeverVanishWhenCoverageIsMissing() throws {
        let p = plan(limits: ["preview_only", "connectors_inferred"])
        let none = RouteSummary.limitLines(p, coverage: nil)
        XCTAssertEqual(none.source, .fallback)
        XCTAssertEqual(none.lines.first, TripCopy.fallbackLimit("preview_only"))
        XCTAssertTrue(none.lines.contains(TripCopy.fallbackLimit("connectors_inferred")))
        XCTAssertGreaterThanOrEqual(none.lines.count, TripCopy.coreLimitCodes.count, "every core limit is always shown")
        let empty = RouteSummary.limitLines(plan(limits: []), coverage: nil)
        XCTAssertEqual(empty.lines.count, TripCopy.coreLimitCodes.count)
        let c = try RoutePreviewDecoding.coverage(example("coverage.json"))
        let loaded = RouteSummary.limitLines(p, coverage: c)
        XCTAssertEqual(loaded.source, .service)
        XCTAssertEqual(loaded.lines.first, c.limitMessages["preview_only"])
    }

    func testTheArrivalAnnouncementCountsKindsOfWarning() {
        let p = plan(warnings: [warning(0, "crossing_unverified", .prominent), warning(1, "crossing_unverified", .prominent)])
        let a = RouteSummary.announcement(for: p, groups: RouteSummary.groups(for: p, origin: nil, destinationName: "X"))
        XCTAssertTrue(a.hasSuffix("1 kind of warning to check."), a)
    }

    func testOneProminentInstanceMakesTheGroupProminent() {
        let g = RouteSummary.groups(for: plan(warnings: [warning(0, "flagged_observation", .info), warning(1, "flagged_observation", .prominent)]),
                                    origin: nil, destinationName: "X")
        XCTAssertEqual(g.first { $0.code == "flagged_observation" }?.severity, .prominent)
    }

    func testBlockagesAreDescribedOnlyAsTheSurveyRecordedThem() {
        XCTAssertEqual(TripCopy.warningHeading("blocking_permanence_unknown"), "Blockage in a survey photo, may be fixed or temporary")
        XCTAssertFalse(TripCopy.warningHeading("blocking_permanence_unknown").hasPrefix("Temporary"))
        XCTAssertTrue(TripCopy.warningHeading("temporary_obstruction_observed").hasPrefix("Temporary"))
        let flagged = TripCopy.exclusion(.fixedBarrierFlagged)
        XCTAssertTrue(flagged.contains("flagged for re-checking") && flagged.contains("stays left out"))
        XCTAssertFalse(TripCopy.exclusion(.fixedBarrier).contains("re-check"))
        XCTAssertTrue(TripCopy.planningFailure(.noEligibleFootpathNearby(.destination, reasons: [.fixedBarrierFlagged])).hasPrefix("The footpath next to the destination is left out"))
    }

    func testAnIsolatedPlazaIsExplainedNotJustRefused() {
        let t = TripCopy.planningFailure(.noRoute(.disconnected, originIsolated: false, destinationIsolated: true))
        XCTAssertTrue(t.hasPrefix("The destination is on a small stretch of surveyed footpath"), t)
        XCTAssertTrue(t.hasSuffix("That's a gap in the survey data, not a finding about the place itself."), t)
    }

    func testCrossingContextIsNeverAVerdict() {
        let t = TripCopy.nearby(NearbyCrossingObservations(kerbRampPresent: 2))!
        XCTAssertTrue(t.hasSuffix("They may not be at this crossing."))
        XCTAssertNil(TripCopy.nearby(NearbyCrossingObservations()))
    }

    func testDistancesAndMonths() {
        XCTAssertEqual(TripCopy.distance(0.4), "under 1 m")
        XCTAssertEqual(TripCopy.distance(0), "0 m", "nothing is not \"under 1 m\"")
        XCTAssertEqual(TripCopy.provenance(ReleaseInfo(id: 1, graphVersion: "r1-abc", asOfDate: "2026-11-24", policyVersion: "manual_chair_v1"))?
                        .hasPrefix("Survey data release 1, photo ages as of 24 "), true)
        XCTAssertEqual(TripCopy.distance(37.4), "37 m")
        XCTAssertEqual(TripCopy.distance(344), "340 m")
        XCTAssertEqual(TripCopy.distance(1420), String(format: "%.1f km", 1.42))
        XCTAssertTrue(TripCopy.month("2024-03")?.hasSuffix("2024") == true)
        XCTAssertEqual(TripCopy.month("2024"), "2024")
        XCTAssertNil(TripCopy.month("soon"))
    }

    /// Every sentence the app itself writes for the trip screens, across all cases.
    private var allCopy: [String] {
        let codes = ["crossing_unverified", "shared_surface_transition_unverified", "connector_inferred", "footpath_unknown",
                     "steep_slope_observed", "temporary_obstruction_observed", "blocking_permanence_unknown", "flagged_observation",
                     "narrowed_passage", "footpath_interrupted", "missing_surface_observed", "driveway_lip_or_channel",
                     "endpoint_side_ambiguous", "endpoint_gap_not_assessed", "hazard_observed", "surface_concern", "driveway_dips",
                     "driveway_tilts_sideways", "driveway_interrupted", "no_separate_footpath", "slope_not_recorded",
                     "simulated_start", "entrance_not_checked", "something_new"]
        var s = [TripCopy.title, TripCopy.previewNotice, TripCopy.characterDetail, TripCopy.sendsNote, TripCopy.sampleBanner,
                 TripCopy.previewLine, TripCopy.overviewHint, TripCopy.overviewOffset, TripCopy.slopeCaveat, TripCopy.simulatedStart,
                 TripCopy.widthNotMeasured, TripCopy.warningsTruncated, TripCopy.slopeUnreadFeatures, TripCopy.coverageApproximate,
                 TripCopy.legendInferred, TripCopy.legendCrossing, TripCopy.entranceNotChecked("Town Hall"),
                 TripCopy.outsideArea(.origin, area: nil), TripCopy.outsideArea(.destination, area: "City of Sydney"),
                 TripCopy.previewNoticeShort, TripCopy.legendMixed, TripCopy.mixedRule, TripCopy.startChanged, TripCopy.limitsUnavailable,
                 TripCopy.limitsNote, TripCopy.coverageEdge, TripCopy.gapNotAssessed(.origin, 5), TripCopy.gapNotAssessed(.destination, 2),
                 TripCopy.plannedFrom(TripEndpoint(coordinate: quay, label: "Central", source: .searchedPlace)),
                 TripCopy.plannedFrom(TripEndpoint(coordinate: quay, label: "", source: .device(accuracy: 5))),
                 TripCopy.plannedFrom(TripEndpoint(coordinate: quay, label: "", source: .simulatedCharacter)),
                 TripCopy.mappedPathLabel, TripCopy.legendMapped, TripCopy.legendKnownProblem, TripCopy.gradeCaveat(nil),
                 TripCopy.gradeCaveat(GradeSource(name: "DEM", approximate: true)), TripCopy.unreadItems(2), TripCopy.fallbackWhy,
                 TripCopy.fallbackMapNote, TripCopy.helpMapButton, TripCopy.helpMapSaved, TripCopy.helpMapNote, TripCopy.helpMapIntro,
                 TripCopy.outsideFallbackNote, TripCopy.observedOrMappedTitle, TripCopy.walkingTime(600),
                 TripCopy.mappedCrossing(MappedCrossing(crossing: "unmarked", kerb: "raised", tactilePaving: "no", signals: false))!]
        let tiers: [PlanTier] = [.surveyedExtended, .mappedPaths, .throughKnownProblems, .other("x")]
        s += tiers.flatMap { [TripCopy.tierTitle($0)!, TripCopy.tierDetail($0)!] }
        s += ["footpath_absent", "footpath_ends", "fixed_barrier", "fixed_barrier_flagged", "mapped_steps", "mapped_wheelchair_no", "x"].map(TripCopy.knownProblem)
        s += ["osm_paths_mapped_not_surveyed", "grade_from_elevation_model", "through_known_problems"].map(TripCopy.fallbackLimit)
        s += ["route_uses_excluded_footpath", "mapped_path_unsurveyed", "mapped_raised_kerb", "mapped_steps", "steep_grade_mapped",
              "footpath_absent_contradicted", "moderate_grade_mapped", "mapped_surface_unpaved", "unread_items"].map(TripCopy.warningHeading)
        s += TripCopy.gradeRows(GradeMetres(gentle: 1, moderate: 1, steep: 1, noData: 1)).map(\.0)
        let fb = FallbackPlan(tier: .standardWalking, reason: .outsideCoverage(.destination),
                              origin: TripEndpoint(coordinate: quay, label: "A", source: .searchedPlace),
                              destination: TripEndpoint(coordinate: townHall, label: "B", source: .searchedPlace),
                              line: [quay, townHall], distanceMetres: 2000, straightLineMetres: 1500, gap: townHall)
        var straight = fb; straight.tier = .straightLine
        s += [fb, straight].flatMap { [TripCopy.fallbackTitle($0.tier), TripCopy.fallbackDetail($0)] }
        s += [RoutePlanningError.outsideCoverage(nil), .tooFarFromNetwork(nil, maxMetres: nil), .noRoute(.other, originIsolated: false, destinationIsolated: false)].map(TripCopy.gapReason)
        s += [RouteLeg(id: 9, kind: .mappedPath, coordinates: [], lengthMetres: 40, knownProblems: ["mapped_steps"],
                       grade: LegGrade(maxPercent: 9, metres: GradeMetres()),
                       mappedTags: MappedPathTags(highway: "steps", surface: "paving_stones", wheelchair: "no")),
              RouteLeg(id: 10, kind: .unrecognised, coordinates: [])].flatMap { [TripCopy.legTitle($0), TripCopy.legDetail($0)] }
        s += (TripCopy.coreLimitCodes + ["connectors_inferred", "no_footway_network", "no_grade_separation", "approximate_boundary", "new"]).map(TripCopy.fallbackLimit)
        s += codes.map(TripCopy.warningHeading)
        s += Evidence.allCases.flatMap { [TripCopy.evidence($0), TripCopy.legend($0)] }
        s += [MyLocationStatus.off, .finding, .stale, .rough(accuracy: 90), .ready(fix())].map(TripCopy.myLocationDetail)
        s += [PlaceSearchError.busy, .offline, .notFound].map(TripCopy.searchFailure)
        let reasons: [ExclusionReason] = [.fixedBarrier, .fixedBarrierFlagged, .footpathAbsent, .footpathEnds, .other]
        s += reasons.map(TripCopy.exclusion)
        let errors: [RoutePlanningError] = [.notConnected, .outsideCoverage(nil), .outsideCoverage(.origin), .tooFarFromNetwork(.destination, maxMetres: 40),
                                            .noEligibleFootpathNearby(.origin, reasons: reasons), .sameLocation,
                                            .noRoute(.disconnected, originIsolated: true, destinationIsolated: true),
                                            .noRoute(.blockedByExclusions, originIsolated: false, destinationIsolated: false),
                                            .noRoute(.other, originIsolated: false, destinationIsolated: false),
                                            .busy, .loading, .timedOut, .unavailable, .serviceError, .invalidResponse, .startNotAvailable]
        s += errors.map(TripCopy.planningFailure)
        let legs: [RouteLeg] = [
            RouteLeg(id: 0, kind: .footpath, coordinates: [], lengthMetres: 50, streetName: "A St", facing: "east", designation: .shared,
                     evidence: EvidenceMetres(observed: 20, uncertain: 10, unknown: 20)),
            RouteLeg(id: 1, kind: .crossing, coordinates: [], streetName: "B St"),
            RouteLeg(id: 2, kind: .sharedSurfaceTransition, coordinates: []),
            RouteLeg(id: 3, kind: .connector, coordinates: [], lengthMetres: 12),
            RouteLeg(id: 4, kind: .endpointGap, coordinates: [], lengthMetres: 8, gapEnd: .destination),
        ]
        s += legs.flatMap { [TripCopy.legTitle($0), TripCopy.legDetail($0)] }
        s += TripCopy.designation(DesignationMetres(ordinary: 1, pedestrian: 2, shared: 3, ambiguous: 4))
        s.append(TripCopy.nearby(NearbyCrossingObservations(kerbRampPresent: 1, kerbRampAbsent: 1, kerbRampLipOrStep: 1,
                                                            crossingUnmodifiedKerb: 1, crossingSteps: 1, crossingLevelOrRamp: 1))!)
        var p = plan(); p.crossings = 2
        s += [TripCopy.measuredNote(p), TripCopy.slopeNotRecorded(SlopeObservations(observationsWithoutSlope: 3), observations: 4),
              TripCopy.slopeNotRecorded(SlopeObservations(), observations: 0), TripCopy.observations(9, flagged: 1),
              TripCopy.imageryRange(MonthRange(from: "2019-06", to: "2024-03")), TripCopy.imageryRange(nil)]
        s += SlopeObservations.Category.allCases.map { TripCopy.slopeEntry(.init(feature: .kerbRamp, axis: .cross, category: $0, count: 1)) }
        s.append(RouteSummary.announcement(for: p, groups: RouteSummary.groups(for: p, origin: nil, destinationName: "X")))
        s += [TripCopy.planningSlow, TripCopy.myLocationDenied, TripCopy.noSlopeTags, TripCopy.observedTitle, TripCopy.unknownTitle,
              TripCopy.aboutTitle, TripCopy.alwaysLightMap, TripCopy.alwaysLightMapDetail,
              RouteSummary.headerLine(p, groups: RouteSummary.groups(for: p, origin: nil, destinationName: "X")),
              TripCopy.extendedMatch("No usable footpath was found right beside the destination, so the route starts from the nearest one, 4 m away on A St. The way there is not assessed.", end: .destination)]
        return s
    }

    func testNoWordingClaimsARouteIsSafeOrChecked() {
        let banned = ["safe", "accessib", "step-free", "step free", "verif", "navigable", "friendly", "guarantee", "barrier-free", "no barriers", "clear route"]
        for text in allCopy {
            for word in banned { XCTAssertFalse(text.lowercased().contains(word), "“\(text)” contains “\(word)”") }
        }
    }

    func testSlopeWordingNeverGivesALengthGradientOrSlopeCount() {
        let texts = [TripCopy.slopeCaveat, TripCopy.slopeNotRecorded(SlopeObservations(observationsWithoutSlope: 3), observations: 4)]
            + SlopeObservations.Category.allCases.map { TripCopy.slopeEntry(.init(feature: .footpath, axis: .longitudinal, category: $0, count: 3)) }
        for text in texts {
            XCTAssertNil(text.range(of: #"\d+(\.\d+)?\s?(m|km|metres?)\b"#, options: .regularExpression), text)
            XCTAssertFalse(text.contains("%"), text)
            XCTAssertNil(text.range(of: #"\d+ (steep |moderate |gentle )?slopes?\b"#, options: .regularExpression), "counts slopes: \(text)")
        }
    }

    #if DEBUG
    func testSampleClientIsMarkedAsSample() async throws {
        let p = try await SampleRoutePlanningClient().plan(RoutePlanRequest(
            origin: TripEndpoint(coordinate: quay, label: "A", source: .searchedPlace),
            destination: TripEndpoint(coordinate: townHall, label: "B", source: .searchedPlace)))
        XCTAssertTrue(p.isSample)
        XCTAssertEqual(p.readiness, .planningPreview)
    }
    #endif
}
