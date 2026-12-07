import Metal
import simd

/// A trip as the game draws it: the preview's line, if planned yet, and where it ends.
struct GameRoute: Equatable {
    var line: [GeoCoordinate]
    var destination: GeoCoordinate
    var name: String
    /// Stretches drawn differently over the line: mapped paths Maply never surveyed (dashed blue) and
    /// footpath the survey excluded that the route goes through anyway (red stripes).
    var pieces: [Piece] = []

    struct Piece: Equatable {
        enum Style: Equatable { case mapped, knownProblem }
        var style: Style
        var points: [GeoCoordinate]
    }
}

/// The trip painted on the game's ground: a rose kerb, a petal-pink path with light flowing towards
/// the destination, and a pulsing ring where it ends. Ground meshes sit on top of the roads and under
/// the painted building shadows, so it reads as part of the town rather than a sticker on the screen.
final class RouteOverlay {
    /// Real metres. Wider than life, like the roads, so it reads from the game camera.
    static let edgeHalfWidth: Double = 6.5
    static let fillHalfWidth: Double = 4.2
    static let markerRadius: Double = 26
    private static let maxEdge: Float = 40       // the bent world needs short ground edges

    private let device: MTLDevice
    private var shown: GameRoute?
    /// Mercator anchor that vertex positions are relative to.
    private(set) var origin = SIMD2<Double>(0, 0)
    private(set) var vertices: MTLBuffer?, indices: MTLBuffer?
    private(set) var indexCount = 0
    private var added: [MTLBuffer] = [], removed: [MTLBuffer] = []

    init(device: MTLDevice) { self.device = device }

    /// Rebuilds the mesh when the trip changes. Cheap enough for the main thread: a few thousand vertices.
    func sync(_ route: GameRoute?) {
        guard route != shown else { return }
        shown = route
        if let v = vertices, let i = indices { removed += [v, i] }
        vertices = nil; indices = nil; indexCount = 0
        guard let route else { return }
        let mesh = Self.mesh(route)
        origin = mesh.origin
        guard !mesh.indices.isEmpty,
              let v = device.makeBuffer(bytes: mesh.vertices, length: MemoryLayout<GroundVertex>.stride * mesh.vertices.count, options: .storageModeShared),
              let i = device.makeBuffer(bytes: mesh.indices, length: 4 * mesh.indices.count, options: .storageModeShared) else { return }
        vertices = v; indices = i; indexCount = mesh.indices.count
        added += [v, i]
    }

    func takeResidencyChanges() -> (added: [MTLBuffer], removed: [MTLBuffer]) {
        defer { added = []; removed = [] }
        return (added, removed)
    }

    // MARK: Mesh

    struct Mesh { var origin: SIMD2<Double>; var vertices: [GroundVertex]; var indices: [UInt32] }

    /// Edge, then fill, then the marker, in one buffer: drawn in that order with the depth test off.
    /// The fill's `u` is distance along the route in real metres, for the flowing light.
    static func mesh(_ route: GameRoute) -> Mesh {
        let origin = Mercator.project(route.destination)
        let g = Mercator.groundScale(latitude: route.destination.latitude)
        var pts: [SIMD2<Float>] = []
        for c in route.line {
            let p = SIMD2<Float>(Mercator.project(c) - origin)
            if let last = pts.last, simd_distance(last, p) < 0.05 { continue }
            pts.append(p)
        }
        var b = Builder()
        if pts.count > 1 {
            b.ribbon(pts, halfWidth: Float(edgeHalfWidth / g), kind: GroundKind.routeEdge, along: nil, groundScale: Float(g))
            b.ribbon(pts, halfWidth: Float(fillHalfWidth / g), kind: GroundKind.route, along: 0, groundScale: Float(g))
        }
        // Painted over the fill, so the kerb stays continuous and these read as part of the same trip.
        for piece in route.pieces {
            var p: [SIMD2<Float>] = []
            for c in piece.points {
                let q = SIMD2<Float>(Mercator.project(c) - origin)
                if let last = p.last, simd_distance(last, q) < 0.05 { continue }
                p.append(q)
            }
            guard p.count > 1 else { continue }
            let kind = piece.style == .mapped ? GroundKind.routeMapped : GroundKind.routeProblem
            b.ribbon(p, halfWidth: Float(fillHalfWidth / g), kind: kind, along: 0, groundScale: Float(g))
        }
        b.disc(.zero, radius: Float(markerRadius / g), kind: GroundKind.destination)
        return Mesh(origin: origin, vertices: b.v, indices: b.i)
    }

    private struct Builder {
        var v: [GroundVertex] = [], i: [UInt32] = []

        /// `along` nil gives the usual -1...1 across the ribbon; a start value gives distance along it.
        mutating func ribbon(_ raw: [SIMD2<Float>], halfWidth hw: Float, kind: Float, along start: Float?, groundScale g: Float) {
            var pts: [SIMD2<Float>] = []
            for p in raw {
                if let last = pts.last {
                    let n = Int(simd_distance(last, p) / RouteOverlay.maxEdge)
                    if n > 0 { for s in 1...n { pts.append(last + (p - last) * Float(s) / Float(n + 1)) } }
                }
                pts.append(p)
            }
            var dist: [Float] = [start ?? 0]
            for s in 1..<pts.count { dist.append(dist[s - 1] + simd_distance(pts[s], pts[s - 1]) * g) }
            func u(_ s: Int, _ side: Float) -> Float { start == nil ? side : dist[s] }

            for s in 1..<pts.count {
                let a = pts[s - 1], b = pts[s], d = simd_normalize(b - a), n = SIMD2(-d.y, d.x) * hw
                let base = UInt32(v.count)
                v.append(GroundVertex(x: a.x + n.x, z: a.y + n.y, kind: kind, u: u(s - 1, 1)))
                v.append(GroundVertex(x: a.x - n.x, z: a.y - n.y, kind: kind, u: u(s - 1, -1)))
                v.append(GroundVertex(x: b.x + n.x, z: b.y + n.y, kind: kind, u: u(s, 1)))
                v.append(GroundVertex(x: b.x - n.x, z: b.y - n.y, kind: kind, u: u(s, -1)))
                i += [base, base + 1, base + 2, base + 2, base + 1, base + 3]
            }
            // Round every joint and both ends with a full disc: simple, and overdraw on flat ground is free.
            for s in pts.indices { round(pts[s], hw, kind: kind, centreU: u(s, 0), rimU: u(s, 1)) }
        }

        mutating func disc(_ c: SIMD2<Float>, radius r: Float, kind: Float) { round(c, r, kind: kind, centreU: 0, rimU: 1, steps: 32) }

        private mutating func round(_ c: SIMD2<Float>, _ r: Float, kind: Float, centreU: Float, rimU: Float, steps: Int = 10) {
            let base = UInt32(v.count)
            v.append(GroundVertex(x: c.x, z: c.y, kind: kind, u: centreU))
            for s in 0...steps {
                let a = Float(s) / Float(steps) * 2 * .pi
                v.append(GroundVertex(x: c.x + cos(a) * r, z: c.y + sin(a) * r, kind: kind, u: rimU))
                if s > 0 { i += [base, base + UInt32(s), base + UInt32(s) + 1] }
            }
        }
    }
}
