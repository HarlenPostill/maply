import Foundation
import MapKit

/// One search suggestion: text only, with no coordinate until it is resolved.
struct PlaceSuggestion: Identifiable, Equatable {
    var id: String { title + "\n" + subtitle }
    var title: String
    var subtitle: String
    /// The MapKit completion behind it. Nil in tests.
    var completion: MKLocalSearchCompletion?

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

enum PlaceSearchError: Error, Equatable {
    case busy
    case offline
    case notFound
}

/// Destination search. MapKit in the app, a stub in tests.
@MainActor
protocol PlaceSearching: AnyObject {
    func suggestions(for query: String, near region: MKCoordinateRegion) async throws -> [PlaceSuggestion]
    func resolve(_ suggestion: PlaceSuggestion) async throws -> Place
}

/// Apple Maps search through MapKit: free, no key. Apple's terms (Attachment 6 of the developer
/// agreement) require these results to be shown with an Apple map, and allow keeping them only
/// temporarily, so the sheet shows them beside a MapKit map and the app never saves them.
@MainActor
final class AppleMapsPlaceSearch: NSObject, PlaceSearching, MKLocalSearchCompleterDelegate {
    private let completer = MKLocalSearchCompleter()
    private var pending: CheckedContinuation<[PlaceSuggestion], Error>?
    /// The area the last suggestions were biased to, for a follow-up lookup.
    private var region: MKCoordinateRegion?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func suggestions(for query: String, near region: MKCoordinateRegion) async throws -> [PlaceSuggestion] {
        pending?.resume(throwing: CancellationError()); pending = nil
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                pending = c
                self.region = region
                completer.region = region
                completer.queryFragment = query
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.pending?.resume(throwing: CancellationError()); self?.pending = nil
            }
        }
    }

    func resolve(_ suggestion: PlaceSuggestion) async throws -> Place {
        guard let completion = suggestion.completion else { throw PlaceSearchError.notFound }
        let response: MKLocalSearch.Response
        do { response = try await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start() }
        catch { throw Self.map(error) }
        var places = response.mapItems.map { Self.place($0, suggestion) }
        // No answer carries the tapped name: ask once more by the full text, near the same area.
        if let best = Self.bestMatch(for: suggestion, in: places), Self.matchScore(suggestion, best) < 3 {
            let request = MKLocalSearch.Request()
            request.resultTypes = .pointOfInterest
            request.naturalLanguageQuery = [suggestion.title, suggestion.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
            if let region { request.region = region }
            if let more = try? await MKLocalSearch(request: request).start() {
                places += more.mapItems.map { Self.place($0, suggestion) }
            }
        }
        guard var place = Self.bestMatch(for: suggestion, in: places) else { throw PlaceSearchError.notFound }
        // Say so when Apple's answer has another name, so a mismatch can be noticed, never hidden.
        if Self.matchScore(suggestion, place) < 3 { place.searchedFor = suggestion.title }
        return place
    }

    private static func place(_ item: MKMapItem, _ suggestion: PlaceSuggestion) -> Place {
        Place(name: item.name ?? suggestion.title,
              address: item.address?.shortAddress ?? (suggestion.subtitle.isEmpty ? nil : suggestion.subtitle),
              coordinate: GeoCoordinate(item.location.coordinate))
    }

    /// The place the person tapped, not just the first answer. A lookup can return several places,
    /// such as a building and the light rail stop named after it. The name closest to the tapped
    /// title wins, ties keeping Apple's order. The winner keeps its own name and coordinate, so a
    /// different place is never shown under the tapped title.
    nonisolated static func bestMatch(for suggestion: PlaceSuggestion, in places: [Place]) -> Place? {
        places.enumerated().max { a, b in
            let sa = matchScore(suggestion, a.element), sb = matchScore(suggestion, b.element)
            return sa != sb ? sa < sb : a.offset > b.offset
        }?.element
    }

    /// 3 the same name, 2 the tapped name at the end ("Sydney Town Hall" for "Town Hall"),
    /// 1 the name contained ("Town Hall Stop"), 0 something else.
    nonisolated static func matchScore(_ suggestion: PlaceSuggestion, _ place: Place) -> Int {
        func norm(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let title = norm(suggestion.title), n = norm(place.name)
        if n == title { return 3 }
        if n.hasSuffix(" " + title) || title.hasSuffix(" " + n) { return 2 }
        if n.contains(title) || title.contains(n) { return 1 }
        return 0
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results.map { PlaceSuggestion(title: $0.title, subtitle: $0.subtitle, completion: $0) }
        MainActor.assumeIsolated {
            pending?.resume(returning: results); pending = nil
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        let mapped = Self.map(error)
        MainActor.assumeIsolated {
            if mapped == .notFound { pending?.resume(returning: []) } else { pending?.resume(throwing: mapped) }
            pending = nil
        }
    }

    nonisolated static func map(_ error: Error) -> PlaceSearchError {
        if let mk = error as? MKError {
            switch mk.code {
            case .loadingThrottled: return .busy
            case .placemarkNotFound, .directionsNotFound: return .notFound
            default: return .offline
            }
        }
        return .offline
    }
}
