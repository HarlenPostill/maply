import Foundation
import MapKit

// When Maply's route service answers that it has no surveyed route, the trip still shows something:
// Apple Maps' standard walking route, or failing that, the straight line. Both are labelled plainly
// as not checked for wheelchairs, and both offer to remember the gap so it can be mapped later.

/// A walking route from Apple Maps. Shown only on Apple maps and never saved.
struct WalkingRoute: Equatable {
    var coordinates: [GeoCoordinate]
    var distanceMetres: Double
    var expectedTravelTime: TimeInterval?
}

/// Asks for a standard walking route. MapKit in the app, a stub in tests.
protocol WalkingDirections: Sendable {
    func walkingRoute(from: GeoCoordinate, to: GeoCoordinate) async throws -> WalkingRoute
}

/// Apple Maps' walking directions (`MKDirections`, `.walking`).
struct AppleWalkingDirections: WalkingDirections {
    func walkingRoute(from: GeoCoordinate, to: GeoCoordinate) async throws -> WalkingRoute {
        let r = MKDirections.Request()
        r.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
        r.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        r.transportType = .walking
        r.requestsAlternateRoutes = false
        let answer = try await MKDirections(request: r).calculate()
        guard let route = answer.routes.first else { throw WalkingDirectionsError.noRoute }
        let line = route.polyline
        let coords = UnsafeBufferPointer(start: line.points(), count: line.pointCount).map { GeoCoordinate($0.coordinate) }
        return WalkingRoute(coordinates: coords, distanceMetres: route.distance, expectedTravelTime: route.expectedTravelTime)
    }
}

/// Used where no directions service is wanted: always fails, so the straight line is shown.
struct NoWalkingDirections: WalkingDirections {
    func walkingRoute(from: GeoCoordinate, to: GeoCoordinate) async throws -> WalkingRoute { throw WalkingDirectionsError.noRoute }
}

enum WalkingDirectionsError: Error, Equatable { case noRoute }

/// What the trip shows when Maply has no surveyed route.
struct FallbackPlan: Equatable {
    enum Tier: Equatable {
        /// Apple Maps' standard walking route.
        case standardWalking
        /// Only the straight line between the ends: Apple Maps had no walking route either.
        case straightLine
    }
    var tier: Tier
    /// Why Maply couldn't plan it: the service's answer.
    var reason: RoutePlanningError
    var origin: TripEndpoint
    var destination: TripEndpoint
    /// Apple's walking line, or the two ends for a straight line.
    var line: [GeoCoordinate]
    var distanceMetres: Double
    var straightLineMetres: Double
    var expectedTravelTime: TimeInterval?
    /// Where survey data is missing: the end the service named, or the midpoint.
    var gap: GeoCoordinate
    var gapEnd: EndpointEnd?

    static func gapPoint(_ reason: RoutePlanningError, origin: GeoCoordinate, destination: GeoCoordinate) -> (GeoCoordinate, EndpointEnd?) {
        switch reason.failedEnd {
        case .origin: (origin, .origin)
        case .destination: (destination, .destination)
        case nil: (GeoCoordinate(latitude: (origin.latitude + destination.latitude) / 2,
                                 longitude: (origin.longitude + destination.longitude) / 2), nil)
        }
    }
}

// MARK: Help map this

/// A place the person asked to have mapped. Kept on this device only; nothing is sent anywhere.
struct HelpMapGap: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    /// Why it was saved, in the app's words.
    var reason: String
    var savedAt: Date
    var coordinate: GeoCoordinate { GeoCoordinate(latitude: latitude, longitude: longitude) }

    /// Four decimal places: about 11 m, enough to find the gap again without keeping an exact place.
    static func rounded(_ degrees: Double) -> Double { (degrees * 10_000).rounded() / 10_000 }
}

/// The saved gaps, newest first, in UserDefaults.
@MainActor
final class HelpMapList: ObservableObject {
    static let key = "helpMapGaps"
    static let maximum = 50
    @Published private(set) var gaps: [HelpMapGap] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([HelpMapGap].self, from: data) {
            gaps = saved
        }
    }

    /// Saves a gap. One within 25 m of a saved one replaces it, so tapping twice doesn't duplicate.
    func add(_ g: HelpMapGap) {
        gaps.removeAll { $0.coordinate.distance(to: g.coordinate) < 25 }
        gaps.insert(g, at: 0)
        if gaps.count > Self.maximum { gaps.removeLast(gaps.count - Self.maximum) }
        save()
    }

    func remove(_ id: HelpMapGap.ID) { gaps.removeAll { $0.id == id }; save() }

    func contains(near c: GeoCoordinate) -> Bool { gaps.contains { $0.coordinate.distance(to: c) < 25 } }

    private func save() {
        if let data = try? JSONEncoder().encode(gaps) { defaults.set(data, forKey: Self.key) }
    }
}
