import Foundation
import MapKit
import Observation
import os
import TaktCore

private let log = Logger(subsystem: "dev.takt.app", category: "travel")

/// Public-transit travel time between two points. nil = no transit route.
public protocol TravelProvider: Sendable {
    func transitMinutes(_ a: GeoPoint, _ b: GeoPoint) async throws -> Double?
}

/// Thrown by a provider that keeps being rate-limited; the queue pauses before going on.
public struct TravelThrottled: Error {}

/// Offline / deterministic (tests, previews, `-demo`): never finds a route, so every leg stays the
/// straight-line estimate (marked estimated, as it is).
public struct StraightLineTravelProvider: TravelProvider {
    public init() {}
    public func transitMinutes(_ a: GeoPoint, _ b: GeoPoint) async throws -> Double? { nil }
}

/// Apple Maps transit ETA (`MKDirections.calculateETA`, no departure time).
public struct MapKitTravelProvider: TravelProvider {
    public init() {}

    public func transitMinutes(_ a: GeoPoint, _ b: GeoPoint) async throws -> Double? {
        let request = MKDirections.Request()
        request.source = Self.item(a)
        request.destination = Self.item(b)
        request.transportType = .transit
        var delay: Duration = .seconds(2)
        for attempt in 0..<4 {
            do {
                let eta = try await MKDirections(request: request).calculateETA()
                return eta.expectedTravelTime / 60
            } catch let e as MKError where e.code == .loadingThrottled {
                // MapKit allows ~50 requests a minute per app; back off and retry, then let the
                // queue pause (TravelThrottled below).
                guard attempt < 3 else { break }
                try await Task.sleep(for: delay)
                delay *= 2
            } catch let e as MKError where e.code == .directionsNotFound {
                return nil
            }
        }
        throw TravelThrottled()
    }

    private static func item(_ p: GeoPoint) -> MKMapItem {
        if #available(iOS 26, macOS 26, *) {
            return MKMapItem(location: CLLocation(latitude: p.lat, longitude: p.lng), address: nil)
        }
        return MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)))
    }
}

/// Transit minutes between places, shared by every project. Cached per unordered pair (A→B ≈ B→A
/// halves the MapKit requests). Until a pair arrives, `minutes` gives a straight-line estimate and
/// queues the real one; `version` bumps when results land so schedules recompute.
@MainActor
@Observable
public final class TravelTimes {
    struct Key: Hashable {
        var a: String
        var b: String

        init(_ p: GeoPoint, _ q: GeoPoint) {
            let x = Self.tag(p), y = Self.tag(q)
            (a, b) = x < y ? (x, y) : (y, x)
        }

        init?(_ s: String) {
            let parts = s.split(separator: "|").map(String.init)
            guard parts.count == 2 else { return nil }
            (a, b) = (parts[0], parts[1])
        }

        var string: String { "\(a)|\(b)" }

        private static func tag(_ p: GeoPoint) -> String { String(format: "%.5f,%.5f", p.lat, p.lng) }
    }

    /// Average transit speed for the estimate (km/h).
    public nonisolated static let estimateSpeed = 30.0
    /// Pauses for one pair before it is given up for this launch.
    nonisolated static let maxPauses = 3

    public nonisolated static func estimate(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        Geo.haversineKm(a, b) / estimateSpeed * 60
    }

    public nonisolated static var defaultCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("travel-times.json")
    }

    /// Bumped each time a real result lands.
    public private(set) var version = 0

    // Not observed: `minutes` touches these while SwiftUI evaluates a body.
    @ObservationIgnored private let provider: any TravelProvider
    @ObservationIgnored private let cacheURL: URL?
    /// Real results only.
    @ObservationIgnored private var known: [Key: Double] = [:]
    /// No transit route, or the request failed: estimate for the rest of this launch.
    @ObservationIgnored private var unavailable: Set<Key> = []
    @ObservationIgnored private var queued: [(Key, GeoPoint, GeoPoint)] = []
    @ObservationIgnored private var inFlight: Set<Key> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// How long the queue waits after the provider gives up on rate limiting.
    @ObservationIgnored private let throttlePause: Duration
    @ObservationIgnored private var pauses: [Key: Int] = [:]

    public init(provider: any TravelProvider, cacheURL: URL?, throttlePause: Duration = .seconds(60)) {
        self.provider = provider
        self.cacheURL = cacheURL
        self.throttlePause = throttlePause
        if let cacheURL, let data = try? Data(contentsOf: cacheURL),
           let saved = try? JSONDecoder().decode([String: Double].self, from: data) {
            for (k, v) in saved { if let key = Key(k) { known[key] = v } }
        }
    }

    /// The real transit time when known; otherwise the straight-line estimate (and a fetch is queued).
    public func minutes(_ a: GeoPoint, _ b: GeoPoint) -> Travel {
        if a == b { return Travel(minutes: 0, estimated: false) }
        let key = Key(a, b)
        if let m = known[key] { return Travel(minutes: m, estimated: false) }
        if !unavailable.contains(key), !inFlight.contains(key) {
            inFlight.insert(key)
            queued.append((key, a, b))
            if worker == nil { worker = Task { await drain() } }
        }
        return Travel(minutes: Self.estimate(a, b), estimated: true)
    }

    /// One request at a time, so a burst of new pairs doesn't trip MapKit's rate limit.
    private func drain() async {
        while !queued.isEmpty {
            let (key, a, b) = queued.removeFirst()
            do {
                if let m = try await provider.transitMinutes(a, b) {
                    known[key] = m
                    inFlight.remove(key)
                    version += 1
                } else {
                    // No route (e.g. 大阪→北海道 by transit): the estimate stands.
                    unavailable.insert(key)
                    inFlight.remove(key)
                }
            } catch is TravelThrottled {
                let n = pauses[key, default: 0] + 1
                pauses[key] = n
                if n > Self.maxPauses {
                    log.info("travel throttled \(key.string, privacy: .public); giving up for this launch")
                    unavailable.insert(key)
                    inFlight.remove(key)
                } else {
                    log.info("travel throttled; pausing")
                    queued.insert((key, a, b), at: 0)
                    try? await Task.sleep(for: throttlePause)
                }
            } catch {
                log.info("travel unavailable \(key.string, privacy: .public): \(String(describing: error), privacy: .public)")
                unavailable.insert(key)
                inFlight.remove(key)
            }
        }
        worker = nil
        save()
    }

    private func save() {
        // Estimates are never written, so they are retried next launch.
        guard let cacheURL else { return }
        let out = Dictionary(uniqueKeysWithValues: known.map { ($0.key.string, $0.value) })
        guard let data = try? JSONEncoder().encode(out) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }
}
