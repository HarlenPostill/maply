import SwiftUI

/// Colours from the design system (`design/maply.fig`, Foundations). Slope uses the grade bands the
/// route service reports; evidence uses how much of the route the survey saw.
enum RouteColour {
    static let route = Color(red: 0.04, green: 0.48, blue: 1.0)
    static let gentle = Color(red: 0.18, green: 0.62, blue: 0.36)
    static let moderate = Color(red: 0.88, green: 0.56, blue: 0.04)
    static let steep = Color(red: 0.84, green: 0.23, blue: 0.23)
    static let noData = Color(red: 0.60, green: 0.60, blue: 0.63)
    static let observed = Color(red: 0.12, green: 0.42, blue: 0.27)
    static let uncertain = Color(red: 0.72, green: 0.42, blue: 0.0)
    static let unknown = Color(red: 0.42, green: 0.36, blue: 0.56)
    static let rose = Color(red: 0.76, green: 0.29, blue: 0.43)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)

    static func grade(_ percent: Double?) -> Color {
        guard let p = percent else { return noData }
        return p < 5 ? gentle : p <= 8.33 ? moderate : steep
    }
}

/// Who the person is travelling as. Stored on this device only. Routing doesn't use it yet: the route
/// service always plans for a manual wheelchair, and the sheet says so.
enum MobilityMode: String, CaseIterable, Identifiable {
    case manualChair, poweredChair, walkingAid, pram
    var id: String { rawValue }
    var title: String {
        switch self {
        case .manualChair: "Manual wheelchair"
        case .poweredChair: "Powered wheelchair"
        case .walkingAid: "Walking aid"
        case .pram: "Pram or trolley"
        }
    }
    var icon: String {
        switch self {
        case .manualChair: "figure.roll"
        case .poweredChair: "figure.roll.runningpace"
        case .walkingAid: "figure.walk.motion"
        case .pram: "stroller.fill"
        }
    }
    /// A typical pace, for time estimates only.
    var defaultPace: Double {
        switch self {
        case .manualChair: 3.6
        case .poweredChair: 5.0
        case .walkingAid: 3.0
        case .pram: 4.2
        }
    }
}

enum MobilityKey {
    static let mode = "mobilityMode"
    static let slopeLimit = "mobilitySlopeLimit"
    static let pace = "mobilityPace"
}

/// The numbers a route card shows, all read from the plan. Time is an estimate from the person's pace:
/// the service sends no times.
struct RouteStats {
    var metres: Double
    var maxGrade: Double?
    var observedShare: Double?
    var grade: GradeMetres?
    var crossings: Int
    var prominent: Int

    init(_ p: RoutePlan) {
        metres = p.routeMetres
        maxGrade = p.legs.compactMap { $0.grade?.maxPercent }.max()
        observedShare = p.evidence.total > 0 ? p.evidence.observed / p.evidence.total : nil
        grade = p.grade
        crossings = p.crossings
        prominent = p.warnings.filter { $0.severity == .prominent }.count
    }

    func minutes(pace kmh: Double) -> Int { max(1, Int((metres / 1000 / max(kmh, 0.5) * 60).rounded())) }

    static func percent(_ p: Double) -> String { String(format: p < 10 ? "%.1f%%" : "%.0f%%", p) }
}

/// The route's slope as one bar, each band as long as its share of the route.
struct GradeStrip: View {
    var grade: GradeMetres?
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                if let g = grade, g.total > 0 {
                    ForEach(bands(g), id: \.0) { _, metres, colour in
                        Capsule().fill(colour).frame(width: max(3, (geo.size.width - 6) * metres / g.total))
                    }
                } else {
                    Capsule().fill(RouteColour.noData.opacity(0.5))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private func bands(_ g: GradeMetres) -> [(Int, Double, Color)] {
        [(0, g.gentle, RouteColour.gentle), (1, g.moderate, RouteColour.moderate),
         (2, g.steep, RouteColour.steep), (3, g.noData, RouteColour.noData)].filter { $0.1 > 0 }
    }
}
