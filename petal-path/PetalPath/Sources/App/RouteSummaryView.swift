import SwiftUI

/// A label and a value side by side, stacked instead at accessibility text sizes so neither is
/// broken mid-word.
struct AdaptiveRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    var alignment: VerticalAlignment = .center
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) { leading; trailing }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment) { leading; Spacer(minLength: 8); trailing }
        }
    }
}

/// Where on the route something is, for the map to show.
struct RouteFocus: Equatable {
    var legs: Set<Int>
    var points: [GeoCoordinate]
    /// New for every tap, so tapping the same row again frames it again.
    var id = UUID()

    init?(legs: Set<Int>, plan: RoutePlan, extra: [GeoCoordinate] = []) {
        let pts = plan.legs.filter { legs.contains($0.id) }.flatMap(\.coordinates) + extra
        guard !pts.isEmpty else { return nil }
        self.legs = legs; points = pts
    }

    init?(items: [WarningGroup.Item], plan: RoutePlan) {
        self.init(legs: Set(items.compactMap(\.leg)), plan: plan,
                  extra: items.filter { $0.leg == nil }.compactMap(\.at))
    }
}

/// The route preview below the pinned header: problems first, in two tiers (seen in survey photos,
/// then not checked or not known), the steps, then everything else about the data in one closed
/// section. Every fact the old long page showed is still here, once.
struct RouteSummaryView: View {
    let plan: RoutePlan
    let origin: TripEndpoint?
    let destination: Place
    let coverage: RouteCoverage?
    let coverageState: TripPlanner.CoverageState
    let startChanged: Bool
    let planAgain: () -> Void
    let retryCoverage: () -> Void
    /// Shows a leg or warning on the map. Nil where there is no map to point at.
    var focus: ((RouteFocus) -> Void)? = nil
    /// The leg a map marker asked to show in the list.
    var highlightedLeg: Int? = nil
    /// Off when the route is already drawn on a full-screen map behind the sheet.
    var showsOverviewMap = true
    @State private var mapOpen = false
    @State private var aboutOpen = false
    @ScaledMetric(relativeTo: .caption2) private var crossingSize: CGFloat = 22

    private var groups: [WarningGroup] {
        RouteSummary.groups(for: plan, origin: origin, destinationName: destination.name)
    }

    var body: some View {
        let groups = self.groups
        let notices = groups.filter { $0.tier == .notice }
        let observed = groups.filter { $0.tier == .observed }
        let unknown = groups.filter { $0.tier == .unknown }
        VStack(alignment: .leading, spacing: 16) {
            if let title = TripCopy.tierTitle(plan.tier) {
                let problem = plan.tier == .throughKnownProblems
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: problem ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(problem ? problemColour : warningAmber)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = TripCopy.tierDetail(plan.tier) {
                        Text(detail).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }
                    if plan.knownProblemMetres >= 1 {
                        Text(TripCopy.knownProblemMetres(plan.knownProblemMetres)).font(.footnote.weight(.semibold))
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background((problem ? problemColour : warningAmber).opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("planTier")
            }

            if startChanged {
                VStack(alignment: .leading, spacing: 6) {
                    Label(TripCopy.startChanged, systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TripCopy.planAgain, action: planAgain)
                        .buttonStyle(.borderedProminent).frame(minHeight: 44)
                        .accessibilityIdentifier("planAgain")
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(warningAmber.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
            }

            if !notices.isEmpty || !observed.isEmpty {
                section(observed.isEmpty ? TripCopy.warningsTitle : RouteSummary.observedTitle(observed)) {
                    ForEach(notices + observed) { g in WarningGroupView(group: g, plan: plan, focus: focus) }
                }
                .accessibilityIdentifier("observedWarnings")
            }

            section(TripCopy.unknownTitle) {
                ForEach(unknown) { g in WarningGroupView(group: g, plan: plan, focus: focus) }
            }
            .accessibilityIdentifier("routeWarnings")

            section(TripCopy.stepsTitle) {
                let numbers = plan.junctionNumbers
                ForEach(plan.legs) { l in legRow(l, number: numbers[l.id]).id("leg-\(l.id)") }
            }
            .id("steps")
            .accessibilityIdentifier("alongTheWay")

            aboutSection
        }
        .sheet(isPresented: $mapOpen) {
            RouteMapSheet(plan: plan, origin: origin, destination: destination)
                .presentationDetents([.large])
        }
    }

    // MARK: About this data

    /// Survey coverage, slope tags, photo age, the map key, the limits and where the data came
    /// from, folded into one place. Closed by default; one tap opens it.
    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup(isExpanded: $aboutOpen) {
                VStack(alignment: .leading, spacing: 18) {
                    Text(TripCopy.measuredNote(plan)).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    evidenceBlock
                    if plan.grade != nil { gradeBlock }
                    slopeBlock
                    imageryBlock
                    mapKeyBlock
                    limitsBlock
                    if let p = TripCopy.provenance(plan.release) {
                        Text(p).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 10)
            } label: {
                Text(TripCopy.aboutTitle).font(.headline).foregroundStyle(.primary)
                    .frame(minHeight: 44, alignment: .leading)
            }
            .accessibilityIdentifier("aboutThisData")
        }
        .padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 16))
    }

    private var evidenceBlock: some View {
        block(TripCopy.evidenceTitle) {
            evidenceBar
            ForEach(Evidence.allCases, id: \.self) { e in
                valueRow(swatch: LineSwatch(evidence: e), TripCopy.evidence(e), TripCopy.distance(plan.evidence[e]))
            }
            if plan.connectorMetres > 0 {
                valueRow(swatch: LineSwatch(colour: inferredColour, dash: inferredDash, width: 3),
                         TripCopy.inferredLinks(plan.connectorMetres, plan.connectors), nil)
            }
            if plan.mappedPathMetres > 0 {
                valueRow(swatch: LineSwatch(colour: mappedColour, dash: mappedDash), TripCopy.mappedPathMetres(plan.mappedPathMetres), nil)
            }
            if plan.knownProblemMetres > 0 {
                valueRow(swatch: LineSwatch(colour: problemColour, dash: []), TripCopy.knownProblemMetres(plan.knownProblemMetres), nil)
            }
            ForEach(TripCopy.designation(plan.designation), id: \.self) { line in
                Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text(TripCopy.observations(plan.observations, flagged: plan.flaggedObservations))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var slopeBlock: some View {
        block(TripCopy.slopeTitle) {
            if plan.slope.entries.isEmpty {
                Text(TripCopy.noSlopeTags).font(.callout)       // why is in "Not checked or not known"
            }
            ForEach(plan.slope.entries) { e in
                AdaptiveRow {
                    Text(TripCopy.slopeEntry(e)).fontWeight(e.category == .steep ? .bold : .regular)
                } trailing: {
                    Text(TripCopy.tagCount(e.count)).monospacedDigit()
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            if plan.slope.hasUnreadFeatures {
                Text(TripCopy.slopeUnreadFeatures).font(.footnote.weight(.semibold))
            }
            Text(TripCopy.slopeCaveat).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("slopeSection")
    }

    private var gradeBlock: some View {
        block(TripCopy.gradeTitle) {
            ForEach(TripCopy.gradeRows(plan.grade ?? GradeMetres()), id: \.0) { row in
                valueRow(swatch: nil as LineSwatch?, row.0, TripCopy.distance(row.1))
            }
            Text(TripCopy.gradeCaveat(plan.gradeSource)).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("gradeSection")
    }

    private var imageryBlock: some View {
        block(TripCopy.imageryTitle) {
            Text(TripCopy.imageryRange(plan.imageryMonths)).font(.callout)
            ForEach(TripCopy.imageryRows(plan.imagery), id: \.0) { row in
                valueRow(swatch: nil as LineSwatch?, row.0, TripCopy.distance(row.1))
            }
        }
    }

    private var mapKeyBlock: some View {
        block(showsOverviewMap ? TripCopy.overviewTitle : TripCopy.mapKeyTitle) {
            if showsOverviewMap {
                // No tap target over the map: Apple's Legal link inside it must stay usable.
                RouteOverviewMap(plan: plan, origin: origin, destination: destination)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Route overview map")
                    .accessibilityHint(TripCopy.overviewHint)
                Button { mapOpen = true } label: {
                    Label(TripCopy.enlargeMap, systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                .accessibilityHint("A map you can move and zoom, with the same key.")
                .accessibilityIdentifier("openRouteMap")
            }
            RouteLegend(plan: plan)
            Text(TripCopy.mixedRule + " " + TripCopy.overviewOffset)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var limitsBlock: some View {
        let limits = RouteSummary.limitLines(plan, coverage: coverage)
        return block(TripCopy.limitsTitle) {
            if limits.source == .fallback {
                Text(coverageState == .loading ? TripCopy.limitsLoading : TripCopy.limitsUnavailable)
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if coverageState != .loading {
                    Button(TripCopy.tryAgain, action: retryCoverage).font(.footnote.weight(.semibold))
                        .frame(minHeight: 44).accessibilityLabel("Try loading the data limits again")
                }
            }
            ForEach(limits.lines, id: \.self) { line in
                Label {
                    Text(line).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "minus").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .font(.footnote)
            }
            Text(TripCopy.limitsNote).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("dataLimits")
    }

    // MARK: Pieces

    /// Opaque, so map colours never show through long text, and adaptive in both appearances.
    private var cardBackground: Color { Color(uiColor: .secondarySystemGroupedBackground) }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 16))
    }

    private func block<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func valueRow<S: View>(swatch: S?, _ label: String, _ value: String?) -> some View {
        AdaptiveRow {
            HStack(spacing: 8) { if let swatch { swatch }; Text(label).fixedSize(horizontal: false, vertical: true) }
        } trailing: {
            if let value { Text(value).monospacedDigit() }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    /// Proportional, with the gaps between pieces taken out first so it never overflows.
    private var evidenceBar: some View {
        GeometryReader { g in
            let parts = Evidence.allCases.filter { plan.evidence[$0] > 0 }
            let gap: CGFloat = 2, usable = max(0, g.size.width - gap * CGFloat(max(parts.count - 1, 0)))
            HStack(spacing: gap) {
                ForEach(parts, id: \.self) { e in
                    Rectangle().fill(e.colour.opacity(e == .observed ? 1 : 0.75))
                        .overlay(e == .observed ? nil : stripes)
                        .frame(width: usable * plan.evidence[e] / max(plan.evidence.total, 1))
                }
            }
        }
        .frame(height: 14).clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private var stripes: some View {
        Canvas { ctx, size in
            var p = Path()
            stride(from: -size.height, to: size.width, by: 7).forEach { x in
                p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            ctx.stroke(p, with: .color(.white.opacity(0.55)), lineWidth: 2)
        }
    }

    @ViewBuilder private func legIcon(_ l: RouteLeg, number: Int?) -> some View {
        switch l.kind {
        case .footpath, .mappedPath:
            LineSwatch(LegStroke(l)).rotationEffect(.degrees(90)).frame(width: 14, height: 34)
        case .unrecognised:
            Image(systemName: "questionmark").font(.caption.weight(.bold)).foregroundStyle(inferredColour)
        case .crossing, .sharedSurfaceTransition:
            Text(number.map(String.init) ?? "!").font(.caption2.weight(.heavy)).minimumScaleFactor(0.5).lineLimit(1)
                .foregroundStyle(crossingNumberColour).frame(width: min(crossingSize, 40), height: min(crossingSize, 40))
                .background(crossingColour, in: Circle())
        case .connector:
            Image(systemName: "link").font(.caption.weight(.bold)).foregroundStyle(inferredColour)
        case .endpointGap:
            Image(systemName: "arrow.left.and.right").font(.caption.weight(.bold)).foregroundStyle(inferredColour)
        }
    }

    @ViewBuilder private func legRow(_ l: RouteLeg, number: Int?) -> some View {
        let row = HStack(alignment: .top, spacing: 10) {
            legIcon(l, number: number).fixedSize().frame(minWidth: 24).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                AdaptiveRow(alignment: .firstTextBaseline) {
                    Text(TripCopy.legTitle(l, number: number)).font(.callout.weight(.semibold))
                } trailing: {
                    if let m = l.lengthMetres { Text(TripCopy.distance(m)).font(.callout).monospacedDigit() }
                }
                Text(TripCopy.legDetail(l)).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let n = l.nearby.flatMap(TripCopy.nearby) {
                    Text(n).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let m = l.mapped.flatMap(TripCopy.mappedCrossing) {
                    Text(m).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(l.knownProblems, id: \.self) { code in
                    Label(TripCopy.knownProblem(code), systemImage: "exclamationmark.octagon.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(problemColour)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(highlightedLeg == l.id ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        if let focus, let f = RouteFocus(legs: [l.id], plan: plan) {
            Button { focus(f) } label: {
                row.accessibilityElement(children: .ignore)
                    .accessibilityLabel(TripCopy.legAccessibility(l, number: number))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows it on the map.")
        } else {
            row
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(TripCopy.legAccessibility(l, number: number))
        }
    }
}

/// One kind of warning. Shows the most important instance and folds the rest away, so routine
/// items never bury a blockage, while every instance stays one tap away. Problems a survey photo
/// showed get the amber warning sign; things simply not known get a neutral question mark.
struct WarningGroupView: View {
    let group: WarningGroup
    var plan: RoutePlan? = nil
    var focus: ((RouteFocus) -> Void)? = nil
    @State private var expanded = false
    @ScaledMetric(relativeTo: .callout) private var iconWidth: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var typeSize

    private var observed: Bool { group.tier != .unknown }
    /// Details sit under the heading's text, or use the full width at accessibility sizes.
    private var indent: CGFloat { typeSize.isAccessibilitySize ? 0 : iconWidth + 8 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let heading = Label {
                Text(TripCopy.groupHeading(group))
                    .font(.callout.weight(observed ? .bold : .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: observed ? "exclamationmark.triangle.fill" : "questionmark.circle")
                    .foregroundStyle(observed ? warningAmber : Color.secondary)
                    .frame(minWidth: iconWidth)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((observed ? "Warning: " : "Not known: ") + TripCopy.groupHeading(group))
            .accessibilityAddTraits(.isHeader)

            if group.tier == .unknown && group.severity != .prominent {
                DisclosureGroup {
                    ForEach(group.items) { item in itemRow(item) }
                } label: {
                    heading.frame(minHeight: 44)
                }
                .tint(.primary)
            } else {
                heading
                instances
            }
        }
        .padding(.vertical, 2)
    }

    private var instances: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(expanded ? group.items : Array(group.items.prefix(1))) { item in itemRow(item) }
            if group.items.count > 1 {
                let title = expanded ? "Show fewer" : "Show all \(group.items.count)"
                Button(title) { expanded.toggle() }
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44).padding(.leading, indent)
                    .accessibilityLabel("\(group.heading): all \(group.items.count)")
                    .accessibilityInputLabels([title, "Show all", "\(group.heading) all"])
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityHint(expanded ? "Shows only the first." : "Shows every one along the route.")
            }
        }
    }

    @ViewBuilder private func itemRow(_ item: WarningGroup.Item) -> some View {
        let text = VStack(alignment: .leading, spacing: 1) {
            Text(item.message).font(.footnote)
            if let c = item.context { Text(c).font(.caption).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        if let focus, let plan, let f = RouteFocus(items: [item], plan: plan) {
            Button { focus(f) } label: {
                HStack(alignment: .top, spacing: 6) {
                    text
                    Image(systemName: "mappin.and.ellipse").font(.footnote).foregroundStyle(.tint).accessibilityHidden(true)
                }
                .frame(minHeight: 44, alignment: .topLeading).contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .padding(.leading, indent)
            .accessibilityHint("Shows it on the map.")
        } else {
            text.padding(.leading, indent).accessibilityElement(children: .combine)
        }
    }
}
