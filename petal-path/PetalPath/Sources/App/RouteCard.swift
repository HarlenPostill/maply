import SwiftUI

/// The planned route, as the design's route card: estimated time and distance, the slope along it,
/// the steepest stretch, how much was surveyed, what needs checking, and Go.
/// The service returns one route, so there is one card.
struct RouteCard: View {
    let plan: RoutePlan
    let pace: Double
    let slopeLimit: Double
    let groups: [WarningGroup]
    @Environment(\.dynamicTypeSize) private var size
    var go: () -> Void
    var steps: () -> Void

    private var stats: RouteStats { RouteStats(plan) }

    var body: some View {
        let s = stats
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow(alignment: .firstTextBaseline) {
                Text("≈ \(s.minutes(pace: pace)) min").font(.title.bold()).monospacedDigit()
                    .accessibilityLabel("Estimated time: \(TripCopy.count(s.minutes(pace: pace), "minute"))")
            } trailing: {
                Text(TripCopy.distance(s.metres)).font(.title3.weight(.semibold)).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("routeTime")

            if plan.isSample {
                Label(TripCopy.sampleBanner, systemImage: "hammer.fill")
                    .font(.subheadline.bold()).accessibilityIdentifier("sampleBanner")
            } else if plan.tier != .surveyed {
                tierTag
            }
            GradeStrip(grade: s.grade)

            let row = size.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 12))
            row {
                stat(icon: "triangle.bottomhalf.filled", colour: RouteColour.grade(s.maxGrade),
                     text: s.maxGrade.map { "Max \(RouteStats.percent($0))" } ?? "Slope unknown")
                if let o = s.observedShare {
                    stat(icon: "camera.fill", colour: RouteColour.observed, text: "\(Int((o * 100).rounded()))% surveyed")
                }
            }
            .font(.subheadline.weight(.medium))

            if let m = s.maxGrade, m > slopeLimit {
                Label("Steeper than your \(RouteStats.percent(slopeLimit)) limit", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(RouteColour.steep)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("overSlopeLimit")
            }
            DisclosureGroup {
                Text(RouteSummary.headerLine(plan, groups: groups))
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(RouteSummary.checkSummary(plan, groups: groups),
                      systemImage: groups.contains { $0.tier == .observed } ? "exclamationmark.triangle" : "questionmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .tint(.primary)
            .accessibilityIdentifier("routeHeaderLine")

            row {
                Button(action: go) {
                    Label("View in Play", systemImage: "gamecontroller.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(RouteColour.route)
                .accessibilityHint(TripCopy.walkHint)
                .accessibilityIdentifier("walkRoute")
                Button(action: steps) {
                    Label(TripCopy.stepsButton, systemImage: "list.bullet")
                        .font(.body.weight(.semibold)).frame(minHeight: 44).padding(.horizontal, 4)
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .accessibilityHint("Shows each street and crossing along the route.")
                .accessibilityIdentifier("stepsButton")
            }
        }
        .padding(14)
        .background(RouteColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stat(icon: String, colour: Color, text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(colour) }
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The route detail's breakdown: metres in each slope band and how much the survey saw.
struct RouteBreakdown: View {
    @Environment(\.dynamicTypeSize) private var typeSize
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
                    let keys = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
                    keys {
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
