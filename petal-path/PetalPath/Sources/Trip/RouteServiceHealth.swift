import Foundation

/// `GET /v1/health` when the service is ready. Every field is optional: an older service sends no
/// `instance` block, and the debug screen shows what it has.
struct RouteServiceHealth: Equatable {
    struct Instance: Equatable {
        var startedAt: String?
        var uptimeSeconds: Double?
        var startupSeconds: Double?
        /// "file" or "database": where this instance loaded its snapshot from.
        var snapshotSource: String?
        var loadedAt: String?
    }
    var status: String?
    var apiVersion: String?
    var releaseId: Int?
    var graphVersion: String?
    var instance: Instance?
}

enum RouteServiceHealthReply: Equatable {
    case ready(RouteServiceHealth)
    /// 503 `data_unavailable` while the snapshot loads, with the service's Retry-After.
    case loading(retryAfter: Double?)
    case other(status: Int)
}

/// One health request. Separate from route planning: it is only used by the debug "Wake route
/// service" button, and never sends a trip.
struct RouteServiceHealthCheck: Sendable {
    let baseURL: URL
    let transport: HTTPTransport

    func check(timeout: TimeInterval) async throws -> (status: Int, reply: RouteServiceHealthReply) {
        var r = URLRequest(url: baseURL.appending(path: "v1/health"))
        r.timeoutInterval = timeout
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await transport.send(r)
        guard let http = response as? HTTPURLResponse else { throw RoutePlanningError.invalidResponse }
        return (http.statusCode, RoutePreviewDecoding.health(status: http.statusCode, data: data,
                                                             retryAfter: http.value(forHTTPHeaderField: "Retry-After")))
    }
}

/// Wakes the route service on purpose and reports whether it was a cold start. The free-plan host
/// sleeps when idle, so this lets a developer see how long waking takes before planning a trip.
/// Polls every 2 s while the service answers "still loading", for at most 120 s in all.
@MainActor
final class RouteServiceWaker: ObservableObject {
    enum Failure: Equatable { case timedOut, unreachable, unexpected(status: Int) }
    struct Result: Equatable {
        var elapsed: TimeInterval
        var status: Int
        var health: RouteServiceHealth
        var attempts: Int
    }
    enum State: Equatable {
        case idle
        case waiting(since: Date, attempts: Int, lastStatus: Int?)
        case awake(Result)
        case failed(Failure, elapsed: TimeInterval, lastStatus: Int?)
    }

    static let totalLimit: TimeInterval = 120
    static let pollInterval: Duration = .seconds(2)

    let endpoint: RouteServiceConfiguration.Endpoint
    @Published private(set) var state = State.idle
    private let transport: HTTPTransport
    private let clock: () -> Date
    private let sleep: (Duration) async throws -> Void
    private var task: Task<Void, Never>?

    init(endpoint: RouteServiceConfiguration.Endpoint = RouteServiceConfiguration.currentEndpoint(),
         transport: HTTPTransport = URLSession.shared,
         clock: @escaping () -> Date = Date.init,
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.endpoint = endpoint; self.transport = transport; self.clock = clock; self.sleep = sleep
    }

    /// The service to wake, or nil for sample data or no service.
    var baseURL: URL? {
        switch endpoint {
        case .local(let u), .deployed(let u): u
        case .sample, .none: nil
        }
    }

    var isWaiting: Bool { if case .waiting = state { true } else { false } }

    func wake() {
        task?.cancel()
        task = Task { [weak self] in await self?.run() }
    }

    func cancel() {
        task?.cancel(); task = nil
        state = .idle
    }

    /// The whole wake, awaited. `wake()` runs it in a task; tests await it directly.
    func run() async {
        guard let baseURL else { state = .idle; return }
        let check = RouteServiceHealthCheck(baseURL: baseURL, transport: transport)
        let start = clock()
        var attempts = 0, last: Int?, reachedOnce = false
        while !Task.isCancelled {
            let elapsed = clock().timeIntervalSince(start)
            guard elapsed < Self.totalLimit else {
                state = .failed(reachedOnce ? .timedOut : .unreachable, elapsed: elapsed, lastStatus: last); return
            }
            attempts += 1
            state = .waiting(since: start, attempts: attempts, lastStatus: last)
            do {
                let (status, reply) = try await check.check(timeout: max(1, Self.totalLimit - elapsed))
                reachedOnce = true; last = status
                switch reply {
                case .ready(let h):
                    state = .awake(Result(elapsed: clock().timeIntervalSince(start), status: status, health: h, attempts: attempts))
                    return
                case .loading:
                    break
                case .other(let s) where [502, 503, 504].contains(s):
                    break       // the host in front is still starting the service
                case .other(let s):
                    state = .failed(.unexpected(status: s), elapsed: clock().timeIntervalSince(start), lastStatus: s)
                    return
                }
            } catch let e as URLError where e.code == .cancelled {
                return
            } catch is CancellationError {
                return
            } catch {
                // Unreachable or timed out: keep trying within the overall limit.
            }
            if Task.isCancelled { return }
            try? await sleep(Self.pollInterval)
        }
    }

    // MARK: Wording

    /// Cold when the service has been up for less time than the wait (plus 5 s of slack).
    static func verdict(elapsed: TimeInterval, uptime: Double?) -> String {
        guard let uptime else { return "The service didn't report its uptime, so a cold start can't be told apart." }
        if uptime < elapsed + 5 { return "Cold start: the service started \(seconds(uptime)) before answering." }
        return "Already awake (up \(Int((uptime / 60).rounded())) min)."
    }

    static func seconds(_ s: TimeInterval) -> String { s < 10 ? String(format: "%.1f s", s) : "\(Int(s.rounded())) s" }

    static func describe(_ e: RouteServiceConfiguration.Endpoint) -> (title: String, detail: String?) {
        switch e {
        case .sample: ("Sample data", "PP_ROUTE_SAMPLE is on, so routes are built-in sample layout data. There's no service to wake.")
        case .local(let u): ("Local service", u.absoluteString)
        case .deployed(let u): ("Deployed service", u.absoluteString)
        case .none(.turnedOff): ("No service", "PP_ROUTE_API=off, so there's nothing to wake.")
        case .none(.invalidOverride): ("No service", "PP_ROUTE_API isn't a loopback http:// or https:// URL, so there's nothing to wake.")
        case .none(.noDeployedURL): ("No service", "This build has no deployed route service URL, so there's nothing to wake.")
        }
    }

    static func failure(_ f: Failure) -> String {
        switch f {
        case .timedOut: "Still not ready after 120 s."
        case .unreachable: "Couldn't reach the service in 120 s."
        case .unexpected(let s): "The service answered HTTP \(s), not ready or loading."
        }
    }
}
