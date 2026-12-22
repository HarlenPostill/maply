import SwiftUI
import simd

let cream = Color(red: 0.98, green: 0.95, blue: 0.89)
let ink = Color(red: 0.29, green: 0.20, blue: 0.14)
let olive = Color(red: 0.42, green: 0.42, blue: 0.22)

/// Points from the character towards the trip's destination, turning with the camera, the way a
/// game marks an objective off screen. Straight-line distance only: it is not a route or guidance.
struct DestinationPointer: View {
    @ObservedObject var state: GameState
    var route: GameRoute
    var action: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let here = state.characterCoordinate
            let metres = here.distance(to: route.destination)
            let a = Mercator.project(here), b = Mercator.project(route.destination)
            let bearing = atan2(b.x - a.x, a.y - b.y)            // clockwise from north; Mercator y runs south
            let near = metres < 40
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: near ? "sparkles" : "location.north.fill")
                        .font(.body.weight(.bold)).foregroundStyle(cream)
                        .rotationEffect(near ? .zero : .radians(bearing + Double(state.cameraYaw)))
                        .frame(width: 32, height: 32)
                        .background(Color(red: 0.70, green: 0.29, blue: 0.42), in: Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(route.name).font(.system(.caption, design: .rounded, weight: .bold)).lineLimit(1)
                        Text(near ? TripCopy.nearDestination : TripCopy.distance(metres))
                            .font(.system(.caption2, design: .rounded, weight: .semibold)).monospacedDigit()
                            .opacity(0.8)
                    }
                    .foregroundStyle(ink)
                }
                .padding(.leading, 5).padding(.trailing, 12).padding(.vertical, 5)
                .frame(maxWidth: 200, minHeight: 44, alignment: .leading)
                .background(cream.opacity(0.94), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(near ? "\(route.name). \(TripCopy.nearDestination)" : TripCopy.towards(route.name, metres: metres))
            .accessibilityHint("Shows the trip.")
            .accessibilityIdentifier("destinationPointer")
        }
    }
}

struct HUDButton: View {
    let title: String; let icon: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 11)
                .frame(minHeight: 44)
                .foregroundStyle(ink).background(cream.opacity(0.92), in: Capsule())
        }
    }
}

struct Pill: View {
    let text: String; let weight: Font.Weight
    var body: some View {
        Text(text).font(.system(.caption, design: .rounded, weight: weight)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(cream.opacity(0.9), in: Capsule()).foregroundStyle(ink)
    }
}

/// Debug movement control. Writes `state.stick` directly, the scene reads it every frame.
struct Joystick: View {
    @ObservedObject var state: GameState
    @State private var knob = CGSize.zero
    private let radius: CGFloat = 58

    var body: some View {
        ZStack {
            Circle().fill(cream.opacity(0.5)).overlay(Circle().stroke(cream.opacity(0.9), lineWidth: 3))
            Circle().fill(cream).frame(width: 58, height: 58)
                .overlay(Circle().fill(olive.opacity(0.35)).frame(width: 26, height: 26))
                .shadow(color: ink.opacity(0.25), radius: 4, y: 2)
                .offset(knob)
        }
        .frame(width: radius * 2, height: radius * 2)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            var v = SIMD2(Float(g.location.x - radius), Float(g.location.y - radius))
            let l = simd_length(v), r = Float(radius)
            if l > r { v *= r / l }
            knob = CGSize(width: CGFloat(v.x), height: CGFloat(v.y))
            state.stick = SIMD2(v.x, -v.y) / r
        }.onEnded { _ in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { knob = .zero }
            state.stick = .zero
        })
        .accessibilityLabel("Joystick").accessibilityIdentifier("joystick")
    }
}
