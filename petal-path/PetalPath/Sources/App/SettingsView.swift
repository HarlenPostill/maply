import SwiftUI

struct Chip: View {
    let title: String; let on: Bool; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(.subheadline, design: .rounded, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(on ? cream : ink)
                .background(on ? olive : Color.white.opacity(0.7), in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Round colour swatch for shoe colours.
struct Swatch: View {
    let colour: Color; let on: Bool; let label: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Circle().fill(colour).frame(width: 36, height: 36)
                .overlay(Circle().stroke(on ? olive : Color.white.opacity(0.7), lineWidth: on ? 3 : 1.5).padding(on ? -4 : 0))
                .frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct SlotRow<Content: View>: View {
    let title: String; @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(.caption, design: .rounded, weight: .bold)).foregroundStyle(.secondary).frame(width: 50, alignment: .leading)
            content
        }
    }
}

/// The wardrobe page of the game sheet. It opens at half height, so she stays in view above it
/// while you dress her. Everything saves as you tap.
struct SettingsView: View {
    @ObservedObject var state: GameState
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Wardrobe") {
                Button("Done", action: close).font(.system(.body, design: .rounded, weight: .semibold)).tint(olive)
                    .frame(minHeight: 44).accessibilityIdentifier("wardrobeDone")
            }
            .padding(.horizontal, 18).padding(.bottom, 8)
            .sheetDraggable()
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SlotRow(title: "Hair") { ForEach(HairStyle.allCases) { o in Chip(title: o.rawValue, on: state.outfit.hair == o) { state.outfit.hair = o } } }
                SlotRow(title: "Top") { ForEach(TopDesign.allCases) { o in Chip(title: o.rawValue, on: state.outfit.bottoms != .dress && state.outfit.top == o) { state.outfit.wear(top: o) } } }
                SlotRow(title: "Bottom") { ForEach(Bottoms.allCases) { o in Chip(title: o.rawValue, on: state.outfit.bottoms == o) { state.outfit.bottoms = o } } }
                SlotRow(title: "Shoes") { ForEach(ShoeStyle.allCases) { o in Chip(title: o.rawValue, on: state.outfit.shoeStyle == o) { state.outfit.shoeStyle = o } } }
                SlotRow(title: "Colour") { ForEach(ShoeColour.allCases) { o in Swatch(colour: o.swatch, on: state.outfit.shoes == o, label: o.rawValue) { state.outfit.shoes = o } } }

                Divider().padding(.vertical, 6)
                Toggle(isOn: $state.alwaysLightTripMap) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TripCopy.alwaysLightMap).font(.system(.subheadline, design: .rounded)).foregroundStyle(.primary)
                        Text(TripCopy.alwaysLightMapDetail).font(.system(.footnote, design: .rounded)).foregroundStyle(.secondary)
                    }
                }.tint(olive).accessibilityIdentifier("alwaysLightTripMap")

                Divider().padding(.vertical, 6)
                Text("Debug").font(.system(.subheadline, design: .rounded, weight: .bold)).foregroundStyle(.primary)
                Toggle(isOn: $state.fastWalk) {
                    Text("Fast walk (5×, feet will slide)").font(.system(.subheadline, design: .rounded)).foregroundStyle(.primary)
                }.tint(olive)

                #if DEBUG
                Divider().padding(.vertical, 6)
                RouteServiceDebugSection()
                #endif

                Divider().padding(.vertical, 6)
                Text("Map data").font(.system(.subheadline, design: .rounded, weight: .bold)).foregroundStyle(.primary)
                Text("Tiles from OpenFreeMap, in the OpenMapTiles schema. Map data © OpenStreetMap contributors, available under the Open Database License.")
                    .font(.system(.footnote, design: .rounded)).foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Link("OpenStreetMap", destination: MapAttribution.copyright)
                    Link("OpenFreeMap", destination: MapAttribution.openFreeMap)
                    Link("OpenMapTiles", destination: MapAttribution.openMapTiles)
                }
                .font(.system(.footnote, design: .rounded, weight: .semibold)).tint(olive)
            }
            .padding(.horizontal, 18).padding(.bottom, 24)
        }
        }
    }
}

#if DEBUG
/// Developer tool: wakes the route service with `GET /v1/health` and says whether it was a cold start.
/// Sends no trip. Debug builds only.
struct RouteServiceDebugSection: View {
    @StateObject private var waker = RouteServiceWaker()

    var body: some View {
        let endpoint = RouteServiceWaker.describe(waker.endpoint)
        VStack(alignment: .leading, spacing: 8) {
            Text("Route service").font(.system(.subheadline, design: .rounded, weight: .bold)).foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 2) {
                Text(endpoint.title).font(.system(.subheadline, design: .rounded, weight: .semibold))
                if let d = endpoint.detail {
                    Text(d).font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
            if waker.baseURL != nil {
                HStack(spacing: 10) {
                    Button { waker.wake() } label: {
                        Label("Wake route service", systemImage: "bolt.horizontal.circle")
                            .font(.system(.subheadline, design: .rounded, weight: .semibold)).frame(minHeight: 40)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(olive)
                    .disabled(waker.isWaiting)
                    .accessibilityIdentifier("wakeRouteService")
                    if waker.isWaiting {
                        Button("Cancel") { waker.cancel() }.font(.system(.subheadline, design: .rounded))
                    }
                }
                status
            }
        }
        .accessibilityIdentifier("routeServiceDebug")
    }

    @ViewBuilder private var status: some View {
        switch waker.state {
        case .idle:
            EmptyView()
        case .waiting(let since, let attempts, let last):
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let elapsed = ctx.date.timeIntervalSince(since)
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Waiting \(Int(elapsed)) s of \(Int(RouteServiceWaker.totalLimit)) s · attempt \(attempts)"
                         + (last.map { " · last HTTP \($0)" } ?? ""))
                        .font(.system(.footnote, design: .rounded)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        case .awake(let r):
            VStack(alignment: .leading, spacing: 3) {
                Text(RouteServiceWaker.verdict(elapsed: r.elapsed, uptime: r.health.instance?.uptimeSeconds))
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .accessibilityIdentifier("wakeVerdict")
                row("Elapsed", RouteServiceWaker.seconds(r.elapsed) + (r.attempts > 1 ? " (\(r.attempts) requests)" : ""))
                row("HTTP status", "\(r.status)")
                row("Release", r.health.releaseId.map(String.init) ?? "–")
                row("Graph version", r.health.graphVersion ?? "–")
                if let i = r.health.instance {
                    row("Snapshot source", i.snapshotSource ?? "–")
                    row("Uptime", i.uptimeSeconds.map(RouteServiceWaker.seconds) ?? "–")
                    row("Startup", i.startupSeconds.map(RouteServiceWaker.seconds) ?? "–")
                } else {
                    Text("This service sends no instance details.").font(.system(.footnote, design: .rounded)).foregroundStyle(.secondary)
                }
            }
        case .failed(let f, let elapsed, let last):
            Text(RouteServiceWaker.failure(f) + " Waited \(RouteServiceWaker.seconds(elapsed))" + (last.map { ", last HTTP \($0)." } ?? "."))
                .font(.system(.footnote, design: .rounded, weight: .semibold)).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(v).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(.footnote, design: .rounded))
        .accessibilityElement(children: .combine)
    }
}
#endif
