import SwiftUI

/// The sheet when nothing else is open. Minimised it is just the search row, like Apple Maps and
/// Grab keep "Where to?" at the bottom. Raised, it lists what the player can do from here, in
/// sections the game can add to.
struct HomeSheet: View {
    @ObservedObject var state: GameState
    /// Places saved with "Help map this" when Maply had no survey route.
    @ObservedObject var helpMap: HelpMapList
    var search: () -> Void
    var wardrobe: () -> Void
    var openGap: (HelpMapGap) -> Void

    var body: some View {
        VStack(spacing: 0) {
            searchRow
                .padding(.horizontal, 16).padding(.bottom, 12)
                .sheetDraggable()
            // Always built, even minimised: it sits below the screen edge then, and building it on
            // every resize would cost a layout mid-glide.
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        // Game sections go here, above the player's own settings: quests, finds,
                        // nearby events. Each is a `HomeSection` so they all share one look.
                        HomeSection(title: "Where you are") { whereYouAre }
                        if !helpMap.gaps.isEmpty {
                            HomeSection(title: TripCopy.helpMapTitle) { helpMapList }
                        }
                        HomeSection(title: "You") { youTiles }
                    }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var searchRow: some View {
        HStack(spacing: 10) {
            Button(action: search) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(TripCopy.searchPrompt(.destination)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(SheetColour.card, in: Capsule())
                .overlay(Capsule().stroke(.primary.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(TripCopy.title)
            .accessibilityIdentifier("planTrip")

            Button(action: wardrobe) {
                Image(systemName: "tshirt.fill").font(.title3).foregroundStyle(cream)
                    .frame(width: 48, height: 48).background(olive, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Wardrobe and settings").accessibilityIdentifier("settings")
        }
    }

    private var whereYouAre: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: state.useMyLocation ? "location.fill" : "figure.walk")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(cream)
                    .frame(width: 32, height: 32).background(olive, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.street ?? "Somewhere quiet").font(.body.weight(.semibold))
                    Text(state.useMyLocation ? (state.wandering ? "Wandering from where you are" : "Following your device")
                                             : "Exploring Sydney with the joystick")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Button {
                    state.useMyLocation.toggle()
                } label: {
                    Label(state.useMyLocation ? "Back to Sydney" : "Use my location",
                          systemImage: state.useMyLocation ? "building.2.fill" : "location.fill")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(olive)
                .accessibilityIdentifier("locationMode")
                if state.useMyLocation && state.wandering {
                    Button { state.returnToFix = true } label: {
                        Label("Back to me", systemImage: "scope")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(olive)
                    .accessibilityIdentifier("backToMeSheet")
                }
            }
        }
        .padding(14)
        .background(SheetColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var helpMapList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(TripCopy.helpMapIntro).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(helpMap.gaps.enumerated()), id: \.element.id) { i, g in
                    if i > 0 { Divider().padding(.leading, 56) }
                    Button { openGap(g) } label: {
                        PanelRow(icon: "mappin.and.ellipse", colour: olive, title: g.name, detail: g.reason, chevron: true)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { helpMap.remove(g.id) } label: { Label("Remove", systemImage: "trash") }
                    }
                    .accessibilityAction(named: "Remove") { helpMap.remove(g.id) }
                    .accessibilityIdentifier("helpMapGap")
                }
            }
            .background(SheetColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var youTiles: some View {
        Button(action: wardrobe) {
            PanelRow(icon: "tshirt.fill", colour: olive, title: "Wardrobe", detail: "Hair, outfit and shoes", chevron: true)
        }
        .buttonStyle(.plain)
        .background(SheetColour.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// One titled block in a sheet page.
struct HomeSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(.subheadline, design: .rounded, weight: .bold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}
