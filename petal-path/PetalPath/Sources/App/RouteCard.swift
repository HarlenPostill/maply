import SwiftUI

/// The planned route, as the design's route card: estimated time and distance, the slope along it,
/// the steepest stretch, how much was surveyed, what needs checking, and Go.
/// The service returns one route, so there is one card.
struct RouteCard: View {
    let plan: RoutePlan
    let pace: Double
    let slopeLimit: Double
    let issues: String
    var go: () -> Void
    var steps: () -> Void

    private var stats: RouteStats { RouteStats(plan) }

    var body: some View {
        let s = stats
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(s.minutes(pace: pace)) min").font(.largeTitle.bold()).monospacedDigit()
                Text(TripCopy.distance(s.metres)).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    .monospacedDigit().lineLimit(1)
                Spacer(minLength: 4)
                tierTag
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("routeTime")

            GradeStrip(grade: s.grade)

            HStack(spacing: 14) {
                stat(icon: "triangle.bottomhalf.filled", colour: RouteColour.grade(s.maxGrade),
                     text: s.maxGrade.map { "Max \(RouteStats.percent($0))" } ?? "Slope unknown")
                if let o = s.observedShare {
                    stat(icon: "camera.fill", colour: RouteColour.observed, text: "\(Int((o * 100).rounded()))% surveyed")
                }
                if s.crossings > 0 {
                    stat(icon: "figure.walk.diamond.fill", colour: .secondary, text: "\(s.crossings) crossing\(s.crossings == 1 ? "" : "s")")
                }
            }
            .font(.subheadline.weight(.medium))

            if let m = s.maxGrade, m > slopeLimit {
                Label("Steeper than your \(RouteStats.percent(slopeLimit)) limit", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(RouteColour.steep)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("overSlopeLimit")
            }
            Text(issues)
                .font(.subheadline).foregroundStyle(s.prominent > 0 ? RouteColour.uncertain : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("routeHeaderLine")

            HStack(spacing: 10) {
                Button(action: go) {
                    Label("Walk it in Play", systemImage: "gamecontroller.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(RouteColour.route)
                .accessibilityHint(TripCopy.walkHint)
                .accessibilityIdentifier("walkRoute")
                Button(action: steps) {
                    Label(TripCopy.stepsButton, systemImage: "list.bullet")
                        .font(.body.weight(.semibold)).frame(minHeight: 50).padding(.horizontal, 4)
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .accessibilityHint("Shows each street and crossing along the route.")
                .accessibilityIdentifier("stepsButton")
            }
            Text("Time estimated at \(String(format: "%.1f", pace)) km/h. The service sends no times.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(RouteColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(RouteColour.route, lineWidth: 2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("routeCard")
    }

    private var tierTag: some View {
        let (text, colour): (String, Color) = switch plan.tier {
        case .surveyed: ("Surveyed", RouteColour.observed)
        case .surveyedExtended: ("Ends joined", RouteColour.observed)
        case .mappedPaths: ("Part unsurveyed", RouteColour.uncertain)
        case .throughKnownProblems: ("Known problems", RouteColour.steep)
        case .other: ("Unrated", RouteColour.unknown)
        }
        return Text(text).font(.caption.weight(.bold)).foregroundStyle(colour)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(colour.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    private func stat(icon: String, colour: Color, text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(colour) }
            .lineLimit(1).minimumScaleFactor(0.8)
    }
}

/// The route detail's breakdown: metres in each slope band and how much the survey saw.
struct RouteBreakdown: View {
    let plan: RoutePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let g = plan.grade, g.total > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Text(TripCopy.gradeTitle).font(.headline).accessibilityAddTraits(.isHeader)
                    band("Gentle, under 5%", g.gentle, g.total, RouteColour.gentle)
                    band("Moderate, 5 to 8.3%", g.moderate, g.total, RouteColour.moderate)
                    band("Steep, over 8.3%", g.steep, g.total, RouteColour.steep)
                    if g.noData > 0 { band("No slope data", g.noData, g.total, RouteColour.noData) }
                }
            }
            let e = plan.evidence
            if e.total > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Text(TripCopy.evidenceTitle).font(.headline).accessibilityAddTraits(.isHeader)
                    GeometryReader { geo in
                        HStack(spacing: 2) {
                            ForEach([(e.observed, RouteColour.observed), (e.uncertain, RouteColour.uncertain),
                                     (e.unknown, RouteColour.unknown)].filter { $0.0 > 0 }, id: \.0) { m, c in
                                Capsule().fill(c).frame(width: max(3, (geo.size.width - 4) * m / e.total))
                            }
                        }
                    }
                    .frame(height: 10).accessibilityHidden(true)
                    HStack(spacing: 12) {
                        key("Seen", e.observed, e.total, RouteColour.observed)
                        key("Unsure", e.uncertain, e.total, RouteColour.uncertain)
                        key("Not seen", e.unknown, e.total, RouteColour.unknown)
                    }
                    .font(.caption.weight(.medium))
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RouteColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("routeBreakdown")
    }

    private func band(_ title: String, _ m: Double, _ total: Double, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(TripCopy.distance(m)).font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.fill.tertiary)
                    Capsule().fill(c).frame(width: geo.size.width * m / max(total, 1))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
    }

    private func key(_ t: String, _ m: Double, _ total: Double, _ c: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(c).frame(width: 8, height: 8)
            Text("\(t) \(Int((m / total * 100).rounded()))%")
        }
    }
}
