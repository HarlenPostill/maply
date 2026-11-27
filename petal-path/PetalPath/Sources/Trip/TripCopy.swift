import Foundation

/// Every safety-relevant sentence the app writes for the trip screens, in one place so tests can
/// check it. Rules: never call a route safe, accessible, step-free, verified or navigable. Unknown
/// stays unknown. Slope counts are tags in survey photos, never slopes, lengths or gradients. The
/// route service's own warning messages are shown as details under these headings.
enum TripCopy {
    static let title = "Plan a trip"
    static let previewNotice = "Planning preview only. Petal Path doesn't check routes for wheelchair travel and gives no turn-by-turn guidance. Check conditions yourself before you go."
    /// The same meaning in one line, at the top of the sheet. Tapping it shows the full notice.
    static let previewNoticeShort = "Preview only. Not checked for wheelchair travel."
    static let myLocation = "My location"
    static let characterPosition = "Character's position"
    static let characterDetail = "Simulated. This isn't where you are."
    static let searchForStart = "Search for a start"
    static let appleMapsCredit = "Places from Apple Maps"
    static let noResults = "No places found. Try another name or address."
    static let sendsNote = "Planning sends the start and destination to Maply's route service. The service doesn't store them, and nothing is saved on this device unless you choose “Help map this”."
    static let planButton = "Plan route preview"
    static let planning = "Planning a route preview…"
    /// After a few seconds of waiting. The free-plan service sleeps when idle.
    static let planningSlow = "The route service may be waking up. This can take up to a minute."
    static let cancelPlanning = "Cancel"
    static let close = "Close"
    static let closeTrip = "Close trip planning"
    /// Clears the destination and its preview from the sheet and the game map.
    static let endTrip = "End trip"
    /// Minimises the sheet so the preview painted on the game map is in view. Not guidance.
    static let walkButton = "Play"
    static let walkHint = "Minimises the sheet. The route preview stays painted on the game map. There is no turn-by-turn guidance."
    /// The game HUD's pointer towards the destination, straight-line, never along the route.
    static func towards(_ name: String, metres: Double) -> String { "\(name), \(distance(metres)) away in a straight line" }
    static let nearDestination = "Near your destination"
    static let chooseStart = "Choose where to start."
    static let searchHint = "Type at least two letters."

    static func searchPrompt(_ f: TripPlanner.Field) -> String {
        f == .destination ? "Search for a place or address" : "Search for a start"
    }

    static func myLocationDetail(_ s: MyLocationStatus) -> String {
        switch s {
        case .off: "Tap to start from where you are. The game keeps its own walk."
        case .finding: "Finding you…"
        case .rough(let a): "Only accurate to about \(distance(a)). Waiting for a closer fix."
        case .stale: "Your last location is over 30 seconds old. Waiting for a new one."
        case .ready(let f): "Accurate to about \(distance(f.horizontalAccuracy))."
        }
    }

    static func matchedFor(_ title: String) -> String { "Apple Maps' match for “\(title)”" }
    static let myLocationDenied = "Location is off for Petal Path. Tap to open Settings."

    static func searchFailure(_ e: PlaceSearchError) -> String {
        switch e {
        case .busy: "Search is busy. Try again in a moment."
        case .offline: "Search needs an internet connection."
        case .notFound: "Couldn't find that place."
        }
    }

    // MARK: Coverage

    static let coverageEdge = "Shaded: outside the surveyed area."
    static func outsideArea(_ which: EndpointEnd, area: String?) -> String {
        let place = which == .origin ? "The start" : "The destination"
        return "\(place) is outside the surveyed area\(area.map { " (\($0))" } ?? ""), so no route can be planned to it."
    }
    static let outsideFallbackNote = "Planning shows Apple Maps' standard walking route instead, not checked for wheelchairs."
    static let coverageApproximate = "The surveyed area is approximate: roughly the City of Sydney council area."

    // MARK: Planning failures

    private static func end(_ w: EndpointEnd?, start: String = "the start", destination: String = "the destination", either: String = "one end of the trip") -> String {
        switch w { case .origin: start; case .destination: destination; case nil: either }
    }

    static func planningFailure(_ e: RoutePlanningError) -> String {
        switch e {
        case .notConnected:
            "Route planning isn't connected in this version of Petal Path yet."
        case .outsideCoverage(let w):
            "\(end(w, start: "The start", destination: "The destination", either: "Part of this trip")) is outside the surveyed area. The survey covers roughly the City of Sydney council area only."
        case .tooFarFromNetwork(let w, let max):
            "There's no surveyed street within \(distance(max ?? 40)) of \(end(w)). Try a place closer to a street."
        case .noEligibleFootpathNearby(let w, let reasons):
            "The footpath next to \(end(w)) is left out of route planning." + (reasons.isEmpty ? "" : " " + reasons.map(exclusion).joined(separator: " "))
        case .sameLocation:
            "The start and destination are the same place."
        case .noRoute(let reason, let o, let d):
            switch reason {
            case .blockedByExclusions:
                "The survey has no connected route between these places once streets with a known missing footpath, fixed barriers or steps are left out."
            case .disconnected where o || d:
                "\(o && d ? "Both places are" : o ? "The start is" : "The destination is") on a small stretch of surveyed footpath, such as an isolated plaza, that doesn't join the rest of the survey's network. That's a gap in the survey data, not a finding about the place itself."
            default:
                "The survey has no connected route between these places."
            }
        case .busy: "The route service is busy. Try again in a moment."
        case .loading: "The route service is still loading its data. Try again in about 30 seconds."
        case .timedOut: "Planning took too long. Try two places closer together."
        case .unavailable: "Couldn't reach the route service. Check your connection and try again."
        case .serviceError: "The route service couldn't plan this trip."
        case .invalidResponse: "The route service sent a reply Petal Path couldn't use, so nothing is shown."
        case .startNotAvailable: "Your start isn't available any more. Choose a start again."
        }
    }

    static func exclusion(_ r: ExclusionReason) -> String {
        switch r {
        case .fixedBarrier: "A survey photo showed a fixed barrier or steps there."
        case .fixedBarrierFlagged: "A survey photo showed a fixed barrier or steps there. That photo is flagged for re-checking and may be wrong, but the footpath stays left out until it's re-checked."
        case .footpathAbsent: "A survey photo showed no footpath there."
        case .footpathEnds: "A survey photo showed the footpath ending there."
        case .other: "The service gave a reason this version can't show."
        }
    }

    /// Whether a failure is worth trying again as it stands.
    static func canRetry(_ e: RoutePlanningError) -> Bool {
        switch e { case .busy, .loading, .timedOut, .unavailable, .serviceError: true; default: false }
    }

    // MARK: Summary

    static let sampleBanner = "Sample layout data for testing. This is not a route."
    static let previewLine = "Not checked for wheelchair travel. Navigation is off for this route."
    static func headline(_ metres: Double) -> String { "Route preview · \(distance(metres))" }

    static func measuredNote(_ p: RoutePlan) -> String {
        var unmeasured: [String] = []
        if p.endpointGapMetres > 0 { unmeasured.append("the \(distance(p.endpointGapMetres)) at the ends") }
        let junctions = p.crossings + p.sharedSurfaceTransitions
        if junctions > 0 { unmeasured.append(count(junctions, "crossing")) }
        return unmeasured.isEmpty ? "Measured along the footpath and any inferred links."
            : "Measured along the footpath and any inferred links. It leaves out \(unmeasured.joined(separator: " and ")), which aren't measured or assessed."
    }

    static let warningsTitle = "What needs checking"
    static let observedTitle = "Seen in survey photos"
    static let observedOrMappedTitle = "Seen in survey photos or map data"
    static let unknownTitle = "Not checked or not known"
    static let aboutTitle = "About this data"
    static let stepsButton = "Steps"
    static let showRoute = "Show route"
    static let showOnMap = "Show on map"
    static let alwaysLightMap = "Always light trip map"
    static let alwaysLightMapDetail = "Keeps the trip map light in dark mode, for glare outdoors."
    static let glanceTitle = "At a glance"
    static let overviewTitle = "Overview"
    static let overviewHint = "The sections below describe the whole route in words."
    static let overviewOffset = "Footpaths are drawn a few metres to their side of the street to show which side. That isn't where the footpath was surveyed."
    static let evidenceTitle = "What the survey saw"
    static let slopeTitle = "Slope tags in survey photos"
    static let slopeCaveat = "These count slope tags on features in survey photos, not slopes. One slope can be tagged in several photos, and no tag gives a gradient or a length."
    static let imageryTitle = "Imagery age"
    static let stepsTitle = "Along the way"
    static let limitsTitle = "What this data can't tell you"
    static let widthNotMeasured = "Footpath width isn't in the data."

    static func evidence(_ e: Evidence) -> String {
        switch e {
        case .observed: "Observed in survey"
        case .uncertain: "Flagged for re-checking"
        case .unknown: "Not surveyed"
        }
    }

    /// Map legend: a whole leg is drawn as its least-known part.
    static func legend(_ e: Evidence) -> String {
        switch e {
        case .observed: "Observed along the whole stretch"
        case .uncertain: "Partly flagged for re-checking"
        case .unknown: "Partly or wholly not surveyed"
        }
    }
    static let legendMixed = "Mixed: partly not surveyed or flagged. Where along the stretch isn't known."
    static let legendInferred = "Inferred link or unassessed gap"
    static let legendCrossing = "Crossing not checked, numbered as in “Along the way”"
    static let mixedRule = "The service reports how much of each stretch was observed, not where. A stretch with any unsurveyed or flagged part is drawn as mixed along its whole length."
    static let enlargeMap = "Open larger map"
    static let mapTitle = "Route map"

    static func inferredLinks(_ m: Double, _ n: Int) -> String { "Inferred \(n == 1 ? "link" : "links") between streets: \(distance(m))" }

    static func designation(_ d: DesignationMetres) -> [String] {
        var s: [String] = []
        if d.pedestrian > 0 { s.append("On a pedestrian street: \(distance(d.pedestrian))") }
        if d.shared > 0 { s.append("In a shared zone, where people and vehicles share the street: \(distance(d.shared))") }
        if d.ambiguous > 0 { s.append("Street type unclear in map data: \(distance(d.ambiguous))") }
        return s
    }

    static func observations(_ n: Int, flagged: Int) -> String {
        "\(count(n, "survey photo")) along the route" + (flagged > 0 ? ", \(flagged) flagged for re-checking." : ".")
    }

    // MARK: Warnings

    /// A plain heading for each warning code. The service's message follows as the detail.
    static func warningHeading(_ code: String) -> String {
        switch code {
        case "crossing_unverified": "Crossing not checked"
        case "shared_surface_transition_unverified": "Crossing a shared street, not checked"
        case "connector_inferred": "Inferred link between streets"
        case "footpath_unknown": "Footpath not surveyed"
        case "steep_slope_observed": "Steep slope in a survey photo"
        case "temporary_obstruction_observed": "Temporary obstruction in a survey photo"
        case "blocking_permanence_unknown": "Blockage in a survey photo, may be fixed or temporary"
        case "flagged_observation": "Survey photo flagged for re-checking"
        case "narrowed_passage": "Narrowed footpath in a survey photo"
        case "footpath_interrupted": "Footpath interrupted in a survey photo"
        case "missing_surface_observed": "Missing footpath surface in a survey photo"
        case "driveway_lip_or_channel": "Driveway lip or channel in a survey photo"
        case "endpoint_side_ambiguous": "Not clear which side of the street"
        case "endpoint_gap_not_assessed": "Gap to the footpath not assessed"
        case "endpoint_extended_match": "Nearest usable footpath is further away"
        case "hazard_observed": "Hazard in a survey photo"
        case "surface_concern": "Surface concern in a survey photo"
        case "driveway_dips": "Driveway dips across the footpath"
        case "driveway_tilts_sideways": "Driveway tilts the footpath sideways"
        case "driveway_interrupted": "Driveway interrupts the footpath"
        case "no_separate_footpath": "No separate footpath"
        case "slope_not_recorded": "Slope not recorded in survey photos"
        case "simulated_start": "Simulated start"
        case "entrance_not_checked": "Entrance not checked"
        case "route_uses_excluded_footpath": "Goes through footpath survey photos showed as a problem"
        case "mapped_path_unsurveyed": "Mapped path, not surveyed by Maply"
        case "mapped_raised_kerb": "Raised kerb mapped in OpenStreetMap"
        case "mapped_steps": "Steps mapped in OpenStreetMap"
        case "steep_grade_mapped": "Steep slope in elevation data"
        case "footpath_absent_contradicted": "Survey and map disagree about a footpath"
        case "moderate_grade_mapped": "Moderate slope in elevation data"
        case "mapped_surface_unpaved": "Unpaved surface mapped in OpenStreetMap"
        case "unread_items": "Parts of this preview couldn't be read"
        default: "Survey note"
        }
    }

    static let simulatedStart = "This preview starts from the character's simulated position, not your real location."
    static func entranceNotChecked(_ place: String) -> String { "Entrance access at \(place) isn't checked. Entrances aren't in the data." }
    static let warningsTruncated = "The service sent the first 300 warnings only. There are more along this route."

    static func slopeNotRecorded(_ s: SlopeObservations, observations: Int) -> String {
        observations == 0 ? "No survey photo along this route, so slope is unknown."
            : "\(s.observationsWithoutSlope) of \(count(observations, "survey photo")) along this route have no slope tag. Slope there is unknown, not level."
    }

    static func photoDate(_ yyyymm: String?) -> String? {
        guard let yyyymm, let m = month(yyyymm) else { return nil }
        return "Photo from \(m)"
    }

    // MARK: Slope

    static func slopeEntry(_ e: SlopeObservations.Entry) -> String {
        let feature = switch e.feature {
        case .footpath: "Footpath"
        case .driveway: "Driveway"
        case .kerbRamp: "Kerb ramp"
        case .crossing: "Crossing"
        }
        let axis = switch e.axis {
        case .slope: ""
        case .longitudinal: ", along the way"
        case .cross: ", side to side"
        }
        return "\(category(e.category)): \(feature.lowercased())\(axis)"
    }

    static func category(_ c: SlopeObservations.Category) -> String {
        switch c {
        case .apparentlyLevel: "Looked level"
        case .gentle: "Gentle"
        case .moderate: "Moderate"
        case .steep: "Steep"
        }
    }

    static func tagCount(_ n: Int) -> String { count(n, "tag") }
    static let noSlopeTags = "No slope tags on this route. Slope is unknown, not level."
    static let slopeUnreadFeatures = "The service sent slope tags this version can't show."

    // MARK: Imagery

    static func imageryRange(_ r: MonthRange?) -> String {
        guard let r, let from = month(r.from), let to = month(r.to) else { return "No dated survey photos along this route." }
        return from == to ? "Survey photos from \(from)." : "Survey photos from \(from) to \(to)."
    }

    static func imageryRows(_ i: ImageryAgeMetres) -> [(String, Double)] {
        [("Photo under 3 years old", i.withinThreeYears), ("Photo over 3 years old", i.olderThanThreeYears),
         ("Photo has no date", i.undated), ("No photo", i.noObservation)].filter { $0.1 > 0 }
    }

    // MARK: Legs

    static func legTitle(_ l: RouteLeg) -> String {
        switch l.kind {
        case .footpath: legPlace(l) ?? "Unnamed street"
        case .mappedPath: l.mappedTags?.name.map { "\($0): \(mappedPathLabel.lowercasedFirst)" } ?? mappedPathLabel
        case .unrecognised: "Part of the route this version can't describe"
        case .crossing: "Crossing of \(l.streetName ?? "a street")"
        case .sharedSurfaceTransition: "Crossing of \(l.streetName ?? "a shared street")"
        case .connector: "Inferred link"
        case .endpointGap: l.gapEnd == .origin ? "From the start to the footpath" : "From the footpath to the destination"
        }
    }

    static func legDetail(_ l: RouteLeg) -> String {
        var parts: [String] = []
        switch l.kind {
        case .footpath:
            if let f = l.facing { parts.append("\(f) side") }
            switch l.designation {
            case .pedestrian: parts.append("pedestrian street")
            case .shared: parts.append("shared zone")
            case .ambiguous: parts.append("street type unclear")
            default: break
            }
            if let e = l.evidence {
                parts += Evidence.allCases.filter { e[$0] > 0 }.map { "\(evidence($0).lowercased()) \(distance(e[$0]))" }
            }
        case .mappedPath:
            parts.append("not surveyed")
            if let t = l.mappedTags { parts += mappedTags(t) }
        case .unrecognised:
            parts.append("not checked")
        case .crossing, .sharedSurfaceTransition:
            parts.append(l.mapped == nil ? "not checked: crossing point, kerb ramps and kerb heights aren't known"
                                         : "not checked by Maply")
        case .connector:
            parts.append("joins streets that stop short of each other; not surveyed")
        case .endpointGap:
            parts.append("straight line, not assessed")
        }
        if !l.knownProblems.isEmpty { parts.append("goes through a known problem") }
        if let g = l.grade, let m = g.maxPercent { parts.append("steepest about \(percent(m)), estimated") }
        return parts.joined(separator: " · ").capitalisingFirst
    }

    // MARK: Mapped data, known problems and slopes

    static let mappedPathLabel = "Mapped path (OpenStreetMap), not surveyed"
    static let legendMapped = "Mapped path (OpenStreetMap), not surveyed by Maply"
    static let legendKnownProblem = "Goes through footpath survey photos or map data showed as a problem"

    /// OpenStreetMap's tags in plain words, each saying where it came from.
    static func mappedTags(_ t: MappedPathTags) -> [String] {
        var s: [String] = []
        if let h = t.highway { s.append("mapped as \(plain(h))") }
        if let v = t.surface { s.append("surface \(plain(v))") }
        if let v = t.width { s.append("width \(v) in map data") }
        if let v = t.incline { s.append("incline \(plain(v)) in map data") }
        if let v = t.wheelchair { s.append("wheelchair=\(v) in map data") }
        return s
    }

    /// OpenStreetMap's description of a crossing. Never a verdict: Maply hasn't checked it.
    static func mappedCrossing(_ m: MappedCrossing) -> String? {
        var parts: [String] = []
        switch m.crossing {
        case "traffic_signals"?: parts.append("a crossing with traffic signals")
        case "marked"?: parts.append("a marked crossing")
        case "zebra"?: parts.append("a zebra crossing")
        case "uncontrolled"?: parts.append("an uncontrolled crossing")
        case "unmarked"?: parts.append("an unmarked crossing")
        case let v?: parts.append("crossing=\(v)")
        case nil: if m.signals == true { parts.append("a crossing with signals") }
        }
        if m.signals == true, m.crossing != nil, m.crossing != "traffic_signals" { parts.append("signals") }
        if let k = m.kerb { parts.append("\(plain(k)) kerb") }
        switch m.tactilePaving {
        case "yes"?: parts.append("tactile paving")
        case "no"?: parts.append("no tactile paving")
        case let v?: parts.append("tactile paving \(plain(v))")
        case nil: break
        }
        guard !parts.isEmpty else { return nil }
        return "Mapped in OpenStreetMap as \(parts.joined(separator: ", ")), not checked by Maply."
    }

    static func knownProblem(_ code: String) -> String {
        switch code {
        case "footpath_absent": "Survey photos showed no footpath here."
        case "footpath_ends": "Survey photos showed the footpath ending here."
        case "fixed_barrier": "A survey photo showed a fixed barrier or steps here."
        case "fixed_barrier_flagged": "A survey photo showed a fixed barrier or steps here. That photo is flagged for re-checking."
        case "mapped_steps": "Mapped in OpenStreetMap as steps."
        case "mapped_wheelchair_no": "Mapped in OpenStreetMap as wheelchair=no."
        default: "A known problem this version can't describe."
        }
    }

    static let gradeTitle = "Estimated slope"
    static func gradeCaveat(_ s: GradeSource?) -> String {
        "Estimated from \(s?.name ?? "an elevation model")\(s?.approximate == false ? "" : ", approximate"). Not measured on the ground, and a short ramp or kerb won't show."
    }
    static func gradeRows(_ g: GradeMetres) -> [(String, Double)] {
        [("Gentle, under 5 %", g.gentle), ("Moderate, 5 to 8.33 %", g.moderate),
         ("Steep, over 8.33 % (steeper than a 1:12 ramp)", g.steep), ("No slope data", g.noData)].filter { $0.1 > 0 }
    }
    static func mappedPathMetres(_ m: Double) -> String { "Mapped paths, not surveyed: \(distance(m))" }
    static func knownProblemMetres(_ m: Double) -> String { "Through known problems: \(distance(m))" }
    static func unreadItems(_ n: Int) -> String {
        "The service sent \(count(n, "part")) of this preview that this version can't read, so \(n == 1 ? "it is" : "they are") left out. Update Petal Path to see everything."
    }

    static func percent(_ p: Double) -> String { p < 10 ? String(format: "%.1f %%", p) : "\(Int(p.rounded())) %" }

    /// OpenStreetMap values such as "paving_stones" read as words.
    private static func plain(_ v: String) -> String { v.replacingOccurrences(of: "_", with: " ") }

    // MARK: Plan tier

    /// Nil for an ordinary surveyed preview, which needs no extra note.
    static func tierTitle(_ t: PlanTier) -> String? {
        switch t {
        case .surveyed: nil
        case .surveyedExtended: "Ends joined to footpath further away"
        case .mappedPaths: "Uses paths Maply never surveyed"
        case .throughKnownProblems: "Goes through known problems"
        case .other: "Planned in an unfamiliar way"
        }
    }

    static func tierDetail(_ t: PlanTier) -> String? {
        switch t {
        case .surveyed: nil
        case .surveyedExtended: "An end had no usable surveyed footpath right beside it, so the route joins the nearest one, up to 250 m away. The way to it isn't assessed and may cross a street."
        case .mappedPaths: "Part of this preview uses paths mapped in OpenStreetMap that Maply never surveyed. Those parts are drawn dashed blue."
        case .throughKnownProblems: "No route avoids footpath that survey photos showed as a problem. This preview goes through it; those parts are marked red."
        case .other: "The route service planned this preview in a way this version of Petal Path can't describe. Take extra care."
        }
    }

    // MARK: Fallbacks

    static func fallbackTitle(_ t: FallbackPlan.Tier) -> String {
        switch t {
        case .standardWalking: "Apple Maps walking route"
        case .straightLine: "Straight line only"
        }
    }

    static func fallbackDetail(_ f: FallbackPlan) -> String {
        switch f.tier {
        case .standardWalking:
            "No Maply survey data for this trip. This is Apple Maps' standard walking route. It isn't checked for wheelchairs and may include steps, kerbs or steep slopes."
        case .straightLine:
            "No Maply survey data for this trip, and Apple Maps couldn't find a walking route. This is only the straight line between the two places, \(distance(f.straightLineMetres)) apart. It isn't a path."
        }
    }

    static let fallbackWhy = "Why Maply couldn't plan it"
    static func straightLine(_ m: Double) -> String { "\(distance(m)) in a straight line" }
    static func walkingTime(_ t: TimeInterval) -> String { "About \(max(1, Int((t / 60).rounded()))) min at Apple Maps' walking pace" }
    static let fallbackMapNote = "The line comes from Apple Maps and is shown on Apple maps only, not painted in the game."
    static let helpMapButton = "Help map this"
    static let helpMapSaved = "Saved to Help map"
    static let helpMapNote = "Saves this place on this device only, so you can come back to it. Nothing is sent."
    static let helpMapTitle = "Help map"
    static let helpMapIntro = "Places where Maply has no survey data yet. Tap one to plan a trip there."
    static let gapNearStart = "Near your start"
    static let gapNearDestination = "Near your destination"
    static let gapBetweenEnds = "Between your start and destination"

    static func gapReason(_ e: RoutePlanningError) -> String {
        switch e {
        case .outsideCoverage: "Outside the surveyed area"
        case .tooFarFromNetwork: "No surveyed street nearby"
        case .noEligibleFootpathNearby: "Footpath nearby left out of planning"
        case .noRoute: "No connected survey route"
        default: "No survey route"
        }
    }

    /// Context near a crossing, never a verdict on it.
    static func nearby(_ n: NearbyCrossingObservations) -> String? {
        guard n.total > 0 else { return nil }
        var seen: [String] = []
        if n.kerbRampPresent > 0 { seen.append("a kerb ramp (\(n.kerbRampPresent))") }
        if n.kerbRampAbsent > 0 { seen.append("no kerb ramp (\(n.kerbRampAbsent))") }
        if n.kerbRampLipOrStep > 0 { seen.append("a ramp with a lip or step (\(n.kerbRampLipOrStep))") }
        if n.crossingUnmodifiedKerb > 0 { seen.append("an unmodified kerb (\(n.crossingUnmodifiedKerb))") }
        if n.crossingSteps > 0 { seen.append("steps (\(n.crossingSteps))") }
        if n.crossingLevelOrRamp > 0 { seen.append("a level or ramped crossing (\(n.crossingLevelOrRamp))") }
        return "Nearby survey photos showed \(seen.joined(separator: ", ")). They may not be at this crossing."
    }

    /// The numbered title used in the list and on the map, such as "2. Crossing of Hunter Street".
    static func legTitle(_ l: RouteLeg, number: Int?) -> String { number.map { "\($0). \(legTitle(l))" } ?? legTitle(l) }

    /// A leg's street, or a plain name for an unnamed designated street.
    static func legPlace(_ l: RouteLeg) -> String? {
        if let s = l.streetName { return s }
        guard l.kind == .footpath else { return nil }
        switch l.designation { case .pedestrian: return "Pedestrian street"; case .shared: return "Shared zone"; default: return nil }
    }

    /// For VoiceOver: the same facts as the leg row, with commas instead of separators.
    static func legAccessibility(_ l: RouteLeg, number: Int?) -> String {
        ([legTitle(l, number: number), l.lengthMetres.map(distance), legDetail(l).replacingOccurrences(of: " · ", with: ", "),
          l.nearby.flatMap(nearby), l.mapped.flatMap(mappedCrossing)] + l.knownProblems.map(knownProblem))
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// The service says "starts from" for both ends. At the destination the route ends there, and
    /// the app says "start", not "origin".
    static func extendedMatch(_ message: String, end: EndpointEnd) -> String {
        var m = message.replacingOccurrences(of: "right beside the origin", with: "right beside the start")
        if end == .destination {
            m = m.replacingOccurrences(of: "so the route starts from the nearest one", with: "so the route ends at the nearest one")
                .replacingOccurrences(of: "The way there is not assessed.", with: "The way from there to the destination isn't assessed.")
        } else {
            m = m.replacingOccurrences(of: "The way there is not assessed.", with: "The way from the start to there isn't assessed.")
        }
        return m
    }

    static func gapNotAssessed(_ end: EndpointEnd, _ m: Double) -> String {
        end == .origin ? "The \(distance(m)) between the start and the footpath isn't assessed."
            : "The \(distance(m)) between the footpath and the destination isn't assessed."
    }

    static func imageryShortRange(_ r: MonthRange?) -> String {
        guard let r, let from = month(r.from), let to = month(r.to) else { return "no dated photos" }
        return from == to ? from : "\(from) to \(to)"
    }

    // MARK: Start and result state

    static func plannedFrom(_ e: TripEndpoint) -> String {
        switch e.source {
        case .device(let a): "Planned from your location (accurate to about \(distance(a)))"
        case .simulatedCharacter: "Planned from the character's simulated position"
        case .searchedPlace: "Planned from \(e.label)"
        }
    }
    static let startChanged = "The start has changed since this preview was planned."
    static let planAgain = "Plan again"
    static let turnOnLocation = "Use my location"
    static let changeDestination = "Change destination"
    static let changeStart = "Change start"
    static let mapKeyTitle = "Map key"
    static let tryAgain = "Try again"
    static let showMore = "More"
    static let showLess = "Less"
    static func groupHeading(_ g: WarningGroup) -> String { g.summary.map { "\(g.heading) · \($0)" } ?? g.heading }

    // MARK: Limits

    static let limitsUnavailable = "The service's full list of data limits couldn't load. These are the main ones."
    static let limitsLoading = "Loading the service's list of data limits…"
    static let limitsNote = "These apply to the whole survey, not only this route."
    static let coreLimitCodes = ["preview_only", "crossings_inferred_at_junctions", "camera_position_not_feature_position",
                                 "width_not_measured", "slope_categorical_only", "imagery_age", "endpoint_gap_not_assessed"]

    /// The app's own words for a limit when the service's haven't loaded.
    static func fallbackLimit(_ code: String) -> String {
        switch code {
        case "preview_only": "Nothing in this route is checked. It's a planning preview, with navigation off."
        case "crossings_inferred_at_junctions": "Crossings are placed at street junctions. Where people actually cross, signals, kerb heights and widths aren't known."
        case "camera_position_not_feature_position": "Survey photos are placed where the camera stood, not at the footpath, ramp or kerb they show."
        case "width_not_measured": "Footpath width isn't in the data."
        case "slope_categorical_only": "Slopes are rough categories from a few photos. There are no gradients."
        case "imagery_age": "Some survey photos are old, and many have no date."
        case "endpoint_gap_not_assessed": "The stretch between each end and the footpath isn't assessed, and entrances aren't in the data."
        case "connectors_inferred": "Some links join streets that stop short of each other. They're inferred, not surveyed."
        case "no_footway_network": "Park, plaza and laneway paths, service roads and steps aren't mapped."
        case "no_grade_separation": "Bridges and tunnels aren't known, so streets that cross on the map are treated as meeting."
        case "approximate_boundary": "The edge of the surveyed area is approximate."
        case "endpoint_extended_match": "An end had no usable footpath right beside it, so the nearest one was used. The way to it isn't assessed and may cross a street."
        case "osm_paths_mapped_not_surveyed": "Some paths come from OpenStreetMap and were never surveyed by Maply. What they're like isn't known beyond their map tags."
        case "grade_from_elevation_model": "Slopes are estimated from an elevation model. They're approximate and not measured on the ground."
        case "through_known_problems": "No route avoided footpath that survey photos showed as a problem, so this one goes through it. Those parts are marked."
        default: "A further data limit applies that this version can't describe."
        }
    }

    /// Plain words first; the service's version codes after, for anyone reporting a problem.
    static func provenance(_ r: ReleaseInfo) -> String? {
        var s: [String] = []
        if let id = r.id { s.append("Survey data release \(id)") }
        if let a = r.asOfDate { s.append("photo ages as of \(day(a) ?? a)") }
        let codes = [r.policyVersion, r.graphVersion].compactMap { $0 }
        guard !s.isEmpty || !codes.isEmpty else { return nil }
        let plain = s.isEmpty ? "" : s.joined(separator: ", ") + "."
        return codes.isEmpty ? plain : (plain.isEmpty ? "" : plain + " ") + "Version " + codes.joined(separator: " · ") + "."
    }

    /// "2026-11-24" → "24 Nov 2026".
    static func day(_ yyyymmdd: String) -> String? {
        let p = yyyymmdd.split(separator: "-")
        guard p.count == 3, let d = Int(p[2]), let m = month("\(p[0])-\(p[1])") else { return nil }
        return "\(d) \(m)"
    }

    // MARK: Formatting

    static func distance(_ m: Double) -> String {
        if m <= 0 { return "0 m" }
        if m < 1 { return "under 1 m" }
        if m < 100 { return "\(Int(m.rounded())) m" }
        if m < 950 { return "\(Int((m / 10).rounded()) * 10) m" }
        return String(format: "%.1f km", m / 1000)
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    /// "2024-03" → "Mar 2024".
    static func month(_ yyyymm: String) -> String? {
        let p = yyyymm.split(separator: "-")
        guard let y = p.first.flatMap({ Int($0) }) else { return nil }
        guard p.count > 1, let m = Int(p[1]), (1...12).contains(m) else { return "\(y)" }
        let f = DateFormatter(); f.locale = .current
        return "\(f.shortMonthSymbols[m - 1]) \(y)"
    }
}

private extension String {
    var capitalisingFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
