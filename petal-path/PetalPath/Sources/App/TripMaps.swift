import SwiftUI
import MapKit
import UIKit

/// A colour with light, dark and Increase Contrast variants. Darker on light backgrounds and
/// lighter on dark ones, and further apart again when the person asks for more contrast.
func adaptiveColour(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat),
                    lightHigh: (CGFloat, CGFloat, CGFloat)? = nil, darkHigh: (CGFloat, CGFloat, CGFloat)? = nil) -> UIColor {
    UIColor { t in
        let high = t.accessibilityContrast == .high
        let c = t.userInterfaceStyle == .dark ? (high ? darkHigh ?? dark : dark) : (high ? lightHigh ?? light : light)
        return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    }
}

/// How the trip map is drawn: its appearance can differ from the sheet's ("Always light trip map").
struct MapLook: Equatable {
    var dark = false
    var highContrast = false
    var traits: UITraitCollection {
        UITraitCollection(mutations: {
            $0.userInterfaceStyle = dark ? .dark : .light
            $0.accessibilityContrast = highContrast ? .high : .normal
        })
    }
    func colour(_ c: UIColor) -> Color { Color(uiColor: c.resolvedColor(with: traits)) }
    /// Under the route, so it stands out from the map: white on a light map, near-black on a dark one.
    var casing: Color { dark ? Color(white: 0.06) : .white }
}

/// How each kind of evidence is drawn. Colour is never the only cue: each has its own line pattern,
/// and the legend and the written sections say the same in words.
extension Evidence {
    var uiColour: UIColor {
        switch self {
        case .observed: adaptiveColour(light: (0.13, 0.42, 0.27), dark: (0.38, 0.82, 0.55), lightHigh: (0.04, 0.30, 0.17), darkHigh: (0.55, 0.95, 0.68))
        case .uncertain: adaptiveColour(light: (0.72, 0.42, 0.00), dark: (1.00, 0.72, 0.25), lightHigh: (0.55, 0.30, 0.00), darkHigh: (1.00, 0.83, 0.48))
        case .unknown: adaptiveColour(light: (0.42, 0.36, 0.56), dark: (0.74, 0.66, 0.98), lightHigh: (0.30, 0.23, 0.45), darkHigh: (0.86, 0.81, 1.00))
        }
    }
    var colour: Color { Color(uiColor: uiColour) }
    var dash: [CGFloat] {
        switch self {
        case .observed: []
        case .uncertain: [10, 6]
        case .unknown: [2, 6]
        }
    }
}

let inferredUIColour = adaptiveColour(light: (0.35, 0.35, 0.38), dark: (0.72, 0.72, 0.76), lightHigh: (0.22, 0.22, 0.25), darkHigh: (0.86, 0.86, 0.90))
let inferredColour = Color(uiColor: inferredUIColour)
let inferredDash: [CGFloat] = [4, 4]
/// OpenStreetMap paths Maply never surveyed: blue, dashed, unlike any survey evidence colour.
let mappedUIColour = adaptiveColour(light: (0.12, 0.40, 0.80), dark: (0.45, 0.70, 1.00), lightHigh: (0.05, 0.28, 0.62), darkHigh: (0.65, 0.82, 1.00))
let mappedColour = Color(uiColor: mappedUIColour)
let mappedDash: [CGFloat] = [9, 5]
/// Footpath the survey excluded that the route goes through anyway: the warning red.
let problemUIColour = adaptiveColour(light: (0.78, 0.10, 0.12), dark: (1.00, 0.42, 0.40), lightHigh: (0.60, 0.04, 0.06), darkHigh: (1.00, 0.60, 0.58))
let problemColour = Color(uiColor: problemUIColour)
/// Amber for problems a survey photo showed, readable on both backgrounds.
let warningAmber = Color(uiColor: adaptiveColour(light: (0.62, 0.36, 0.00), dark: (1.00, 0.70, 0.22), lightHigh: (0.48, 0.27, 0.00), darkHigh: (1.00, 0.80, 0.40)))
/// Routine unchecked crossings: dark and neutral, not alarm red, and unlike the destination pin.
/// The label colour, so it flips with the appearance; the number is drawn in the background colour.
let crossingColour = Color(uiColor: .label)
let crossingNumberColour = Color(uiColor: .systemBackground)

/// One drawn stroke of a leg: a base line plus, for a mixed leg, a sparse overlay of its
/// least-known pattern. The overlay is spread along the whole leg because where the gap lies is
/// not known; the legend and the text say so.
struct LegStroke {
    var uiColour: UIColor, dash: [CGFloat], width: CGFloat
    var overlay: (colour: UIColor, dash: [CGFloat])?
    var colour: Color { Color(uiColor: uiColour) }

    init(_ l: RouteLeg) {
        if l.hasKnownProblem && l.coordinates.count != 1 {
            // A known problem outranks everything else about the leg, and is drawn solid and wide.
            uiColour = problemUIColour; dash = []; width = 7; overlay = nil; return
        }
        switch l.kind {
        case .mappedPath:
            uiColour = mappedUIColour; dash = mappedDash; width = 5; overlay = nil
        case .footpath:
            switch (l.evidence ?? EvidenceMetres(unknown: 1)).style {
            case .whole(let e): uiColour = e.uiColour; dash = e.dash; width = 6; overlay = nil
            case .mixed(let least):
                // Mostly a line, with a few small marks of the least-known kind spread along it.
                uiColour = Evidence.observed.uiColour; dash = []; width = 6
                overlay = (least.uiColour, least == .unknown ? [1, 14] : [5, 14])
            }
        default:
            uiColour = inferredUIColour; dash = inferredDash; width = 3.5; overlay = nil
        }
    }
}

/// Frames points with room around them. Pins draw upwards, so the top margin is larger, and the
/// bottom keeps markers off Apple's logo and Legal link, which the terms say must stay clear.
func mapFraming(_ points: [GeoCoordinate], minimumMetres: Double = 400) -> MapCameraPosition {
    guard let first = points.first else { return .automatic }
    var rect = MKMapRect(origin: MKMapPoint(first.clCoordinate), size: MKMapSize(width: 0, height: 0))
    for c in points.dropFirst() {
        rect = rect.union(MKMapRect(origin: MKMapPoint(c.clCoordinate), size: MKMapSize(width: 0, height: 0)))
    }
    let minimum = minimumMetres * MKMapPointsPerMeterAtLatitude(first.latitude)
    let w = max(rect.width, minimum), h = max(rect.height, minimum)
    let x = rect.midX - w / 2, y = rect.midY - h / 2
    return .rect(MKMapRect(x: x - w * 0.2, y: y - h * 0.35, width: w * 1.4, height: h * 1.75))
}

/// Shades everything outside the surveyed area, so its edge never looks like a route.
struct CoverageShade: MapContent {
    var coverage: RouteCoverage?
    var look = MapLook()
    var body: some MapContent {
        if let coverage, let polygon = Self.outside(coverage) {
            let tone = look.dark ? Color.white : Color.black
            MapPolygon(polygon).foregroundStyle(tone.opacity(look.dark ? 0.14 : 0.16)).stroke(tone.opacity(0.4), lineWidth: 1)
        }
    }

    static func outside(_ c: RouteCoverage) -> MKPolygon? {
        let rings = c.polygons.compactMap(\.first).filter { $0.count > 2 }
        let all = rings.flatMap { $0 }
        guard let minLat = all.map(\.latitude).min(), let maxLat = all.map(\.latitude).max(),
              let minLon = all.map(\.longitude).min(), let maxLon = all.map(\.longitude).max() else { return nil }
        let pad = 0.5
        var frame = [CLLocationCoordinate2D(latitude: minLat - pad, longitude: minLon - pad), CLLocationCoordinate2D(latitude: minLat - pad, longitude: maxLon + pad),
                     CLLocationCoordinate2D(latitude: maxLat + pad, longitude: maxLon + pad), CLLocationCoordinate2D(latitude: maxLat + pad, longitude: minLon - pad)]
        let holes = rings.map { r -> MKPolygon in var cs = r.map(\.clCoordinate); return MKPolygon(coordinates: &cs, count: cs.count) }
        return MKPolygon(coordinates: &frame, count: frame.count, interiorPolygons: holes)
    }
}

/// A small Apple map that shows search results and the chosen ends. Apple's terms require search
/// results to appear with an Apple map, so this sits beside them, with its legal label left clear.
struct PlaceMap: View {
    var region: MKCoordinateRegion
    var start: TripEndpoint?
    var destination: Place?
    var coverage: RouteCoverage?
    var height: CGFloat = 190

    /// Refit when an end moves by more than about 10 m, not on every GPS jitter.
    private var fitKey: String {
        func r(_ c: GeoCoordinate?) -> String { c.map { String(format: "%.4f,%.4f", $0.latitude, $0.longitude) } ?? "-" }
        return "\(r(start?.coordinate))|\(r(destination?.coordinate))|\(coverage == nil)"
    }

    var body: some View {
        // Not draggable: it sits in a scrolling sheet, where a draggable map steals the scroll.
        let ends = [start?.coordinate, destination?.coordinate].compactMap { $0 }
        Map(initialPosition: ends.isEmpty ? .region(region) : mapFraming(ends), interactionModes: []) {
            CoverageShade(coverage: coverage)
            if let start {
                Marker(start.label, systemImage: "figure.roll", coordinate: start.coordinate.clCoordinate).tint(.blue)
            }
            if let destination {
                Marker(destination.name, coordinate: destination.coordinate.clCoordinate).tint(.red)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .id(fitKey)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

/// The route's lines and numbered crossing markers, for any Apple map. Markers can be tapped when
/// `onSelect` is given; a focused leg is outlined in the tint colour.
struct RouteLines: MapContent {
    var plan: RoutePlan
    var look = MapLook()
    var focused: Set<Int> = []
    /// Ends already drawn on the map, so crossing markers move aside instead of hiding under them.
    var ends: [GeoCoordinate] = []
    var onSelect: ((Int) -> Void)? = nil

    private var lines: [RouteLeg] { plan.legs.filter { $0.coordinates.count > 1 } }
    private var junctions: [RouteLeg] {
        plan.legs.filter { ($0.kind == .crossing || $0.kind == .sharedSurfaceTransition) && !$0.coordinates.isEmpty }
    }

    var body: some MapContent {
        let numbers = plan.junctionNumbers
        let offsets = Self.markerOffsets(junctions, avoiding: ends)
        ForEach(lines.filter { focused.contains($0.id) }) { l in
            MapPolyline(coordinates: l.coordinates.map(\.clCoordinate))
                .stroke(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: LegStroke(l).width + 14, lineCap: .round, lineJoin: .round))
        }
        ForEach(lines) { l in
            MapPolyline(coordinates: l.coordinates.map(\.clCoordinate))
                .stroke(look.casing, style: StrokeStyle(lineWidth: LegStroke(l).width + 4, lineCap: .round, lineJoin: .round))
        }
        ForEach(lines) { l in
            let s = LegStroke(l)
            MapPolyline(coordinates: l.coordinates.map(\.clCoordinate))
                .stroke(look.colour(s.uiColour), style: StrokeStyle(lineWidth: s.width, lineCap: .round, lineJoin: .round, dash: s.dash))
        }
        ForEach(lines.filter { LegStroke($0).overlay != nil }) { l in
            let o = LegStroke(l).overlay!
            MapPolyline(coordinates: l.coordinates.map(\.clCoordinate))
                .stroke(look.colour(o.colour), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: o.dash))
        }
        ForEach(junctions) { l in
            let o = offsets[l.id] ?? .zero
            // The anchor moves the marker aside by its offset; the 44 pt frame is what is anchored.
            Annotation(TripCopy.legTitle(l, number: numbers[l.id]), coordinate: l.coordinates[0].clCoordinate,
                       anchor: UnitPoint(x: 0.5 - o.width / 44, y: 0.5 - o.height / 44)) {
                CrossingMarker(number: numbers[l.id], title: TripCopy.legTitle(l, number: numbers[l.id]),
                               focused: focused.contains(l.id),
                               action: onSelect.map { select in { select(l.id) } })
            }
            .annotationTitles(.hidden)
        }
    }

    /// Markers within 40 m of each other, or of an end, are pushed apart along the line between
    /// them, so none hides another at the usual trip zoom. Offsets are in points, x right, y down.
    static func markerOffsets(_ junctions: [RouteLeg], avoiding ends: [GeoCoordinate], spacing: CGFloat = 36) -> [Int: CGSize] {
        let pts = junctions.compactMap { l in l.coordinates.first.map { (l.id, $0) } }
        var out: [Int: CGSize] = [:]
        func away(_ from: GeoCoordinate, _ to: GeoCoordinate) -> CGSize {
            let x = (to.longitude - from.longitude) * cos(from.latitude * .pi / 180), y = -(to.latitude - from.latitude)
            let len = (x * x + y * y).squareRoot()
            return len < 1e-6 ? CGSize(width: 1, height: 0) : CGSize(width: x / len, height: y / len)
        }
        func push(_ id: Int, _ v: CGSize, _ amount: CGFloat) {
            let o = out[id] ?? .zero
            out[id] = CGSize(width: o.width + v.width * amount, height: o.height + v.height * amount)
        }
        for (i, a) in pts.enumerated() {
            for e in ends where e.distance(to: a.1) < 40 { push(a.0, away(e, a.1), spacing / 2) }
            for b in pts.dropFirst(i + 1) where a.1.distance(to: b.1) < 40 {
                let v = away(a.1, b.1)
                push(a.0, v, -spacing / 2); push(b.0, v, spacing / 2)
            }
        }
        return out
    }
}

/// A numbered crossing on the map: 30 pt to see, 44 pt to tap.
struct CrossingMarker: View {
    var number: Int?
    var title: String
    var focused: Bool
    var action: (() -> Void)?
    @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 30

    var body: some View {
        let face = Text(number.map(String.init) ?? "!")
            .font(.footnote.weight(.heavy)).monospacedDigit()
            .foregroundStyle(crossingNumberColour)
            .frame(width: min(size, 44), height: min(size, 44))
            .background(crossingColour, in: Circle())
            .overlay(Circle().stroke(focused ? Color.accentColor : Color(uiColor: .systemBackground), lineWidth: focused ? 4 : 2))
            .scaleEffect(focused ? 1.2 : 1)
            .frame(width: 44, height: 44).contentShape(Circle())
        if let action {
            Button(action: action) { face }.buttonStyle(.plain)
                .accessibilityLabel(title).accessibilityHint("Shows it in the list.")
        } else {
            face.accessibilityLabel(title)
        }
    }
}

/// The whole route on an Apple map. Small and still inside the sheet, or large and interactive in
/// its own sheet. The written sections carry every fact it shows.
struct RouteOverviewMap: View {
    var plan: RoutePlan
    var origin: TripEndpoint?
    var destination: Place?
    var interactive = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let points = plan.legs.flatMap(\.coordinates) + [origin?.coordinate, destination?.coordinate].compactMap { $0 }
        Map(initialPosition: mapFraming(points), interactionModes: interactive ? .all : []) {
            RouteLines(plan: plan, look: MapLook(dark: colorScheme == .dark, highContrast: contrast == .increased))
            if let origin {
                Marker(origin.label, systemImage: "figure.roll", coordinate: origin.coordinate.clCoordinate).tint(.blue)
            }
            if let destination {
                Marker(destination.name, coordinate: destination.coordinate.clCoordinate).tint(.red)
            }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls {
            MapScaleView()
            if interactive { MapCompass(); MapPitchToggle() }
        }
    }
}

/// A short line drawn in a leg's pattern, for the legend and the list.
struct LineSwatch: View {
    var colour: Color
    var dash: [CGFloat]
    var width: CGFloat = 5
    var overlay: (colour: Color, dash: [CGFloat])? = nil
    var body: some View {
        Canvas { ctx, size in
            var p = Path(); p.move(to: CGPoint(x: 3, y: size.height / 2)); p.addLine(to: CGPoint(x: size.width - 3, y: size.height / 2))
            ctx.stroke(p, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
            if let overlay { ctx.stroke(p, with: .color(overlay.colour), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: overlay.dash)) }
        }
        .frame(width: 34, height: 14)
        .accessibilityHidden(true)
    }
}

extension LineSwatch {
    init(evidence: Evidence) { self.init(colour: evidence.colour, dash: evidence.dash) }
    init(_ s: LegStroke) { self.init(colour: s.colour, dash: s.dash, width: min(s.width, 5), overlay: s.overlay.map { (Color(uiColor: $0.colour), $0.dash) }) }
    static var mixed: LineSwatch {
        LineSwatch(colour: Evidence.observed.colour, dash: [], overlay: (Evidence.unknown.colour, [1, 10]))
    }
}

/// The legend, shared by the small and the large map.
struct RouteLegend: View {
    var showsCrossings: Bool
    var showsMapped = false
    var showsKnownProblems = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsKnownProblems { row(LineSwatch(colour: problemColour, dash: []), TripCopy.legendKnownProblem) }
            if showsMapped { row(LineSwatch(colour: mappedColour, dash: mappedDash), TripCopy.legendMapped) }
            row(LineSwatch(evidence: .observed), TripCopy.evidence(.observed))
            row(LineSwatch(evidence: .uncertain), TripCopy.evidence(.uncertain))
            row(LineSwatch(evidence: .unknown), TripCopy.evidence(.unknown))
            row(.mixed, TripCopy.legendMixed)
            row(LineSwatch(colour: inferredColour, dash: inferredDash, width: 3), TripCopy.legendInferred)
            if showsCrossings {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("1").font(.caption2.weight(.heavy)).foregroundStyle(crossingNumberColour)
                        .frame(width: 18, height: 18).background(crossingColour, in: Circle()).frame(width: 34)
                        .accessibilityHidden(true)
                    Text(TripCopy.legendCrossing).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.footnote).foregroundStyle(.primary)
        // Swatches are hidden; the words are read, so the key is never an empty heading.
    }

    private func row(_ s: LineSwatch, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { s; Text(t).fixedSize(horizontal: false, vertical: true) }
    }
}

extension RouteLegend {
    init(plan: RoutePlan) {
        self.init(showsCrossings: plan.crossings + plan.sharedSurfaceTransitions > 0,
                  showsMapped: plan.legs.contains { $0.kind == .mappedPath },
                  showsKnownProblems: plan.legs.contains(where: \.hasKnownProblem))
    }
}

/// Apple Maps' walking route, or the straight line, on an Apple map. Never drawn in the game.
struct FallbackMap: View {
    var fallback: FallbackPlan
    var height: CGFloat = 220
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let straight = fallback.tier == .straightLine
        Map(initialPosition: mapFraming(fallback.line + [fallback.gap]), interactionModes: []) {
            MapPolyline(coordinates: fallback.line.map(\.clCoordinate))
                .stroke(colorScheme == .dark ? Color(white: 0.06) : .white, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: fallback.line.map(\.clCoordinate))
                .stroke(straight ? inferredColour : Color.gray, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round,
                                                                                   dash: straight ? [2, 8] : [7, 5]))
            Marker(fallback.origin.label, systemImage: "figure.roll", coordinate: fallback.origin.coordinate.clCoordinate).tint(.blue)
            Marker(fallback.destination.label, coordinate: fallback.destination.coordinate.clCoordinate).tint(.red)
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .id("\(fallback.line.count)-\(fallback.distanceMetres)")
    }
}

/// The overview, large and interactive. Apple's logo and Legal link stay in their own corner.
struct RouteMapSheet: View {
    var plan: RoutePlan
    var origin: TripEndpoint?
    var destination: Place?
    @Environment(\.dismiss) private var dismiss
    @State private var legendShown = true

    var body: some View {
        VStack(spacing: 0) {
            AdaptiveRow {
                Text(TripCopy.mapTitle).font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
            } trailing: {
                Button("Done") { dismiss() }.font(.body.weight(.semibold)).frame(minHeight: 44)
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            RouteOverviewMap(plan: plan, origin: origin, destination: destination, interactive: true)
                .accessibilityLabel("Interactive route map")
                .accessibilityHint(TripCopy.overviewHint)
            DisclosureGroup(isExpanded: $legendShown) {
                VStack(alignment: .leading, spacing: 6) {
                    RouteLegend(plan: plan)
                    Text(TripCopy.mixedRule).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
            } label: {
                Text("Key").font(.subheadline.bold())
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemBackground))
    }
}
