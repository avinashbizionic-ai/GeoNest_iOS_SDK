//
//  GeofenceManager.swift
//  GeoNestiOSSDK
//
//  Created by Syeda Ummatul Haseeb on 11/12/26.
//

import Foundation
import CoreLocation

@MainActor
final class GeofenceManager: NSObject {
    var api: APIClient?
    private let manager = CLLocationManager()
    private var allFences: [Geofence] = []

    /// Fence id → time the device was first seen inside. Persisted so a background
    /// relaunch still knows how long the user has been inside (needed for dwell).
    private var insideSince: [String: Date] = [:]
    /// Fence id → time an event was last sent, used to honour `cooldown_minutes`.
    private var lastSent: [String: Date] = [:]
    /// Fences whose dwell event was already sent for the current visit.
    private var dwellSent: Set<String> = []
    /// Fences with a dwell POST in progress, so location updates don't send it twice.
    private var dwellInFlight: Set<String> = []
    /// Fence id → earliest time to retry a dwell whose POST failed.
    private var dwellRetryAfter: [String: Date] = [:]
    /// Pending in-app dwell timers, cancelled on exit.
    private var dwellTasks: [String: Task<Void, Never>] = [:]
    private var isTrackingForDwell = false

    private static let cacheKey = "GeoNest.cachedGeofences"
    private static let insideKey = "GeoNest.insideSince"
    private static let lastSentKey = "GeoNest.lastSent"
    private static let dwellSentKey = "GeoNest.dwellSent"
    /// iOS monitors at most 20 regions per app.
    private static let maxRegions = 20
    /// A visit older than this is treated as a new one. Covers exits iOS never
    /// reported (app suspended), so yesterday's visit can't block today's dwell.
    static let maxVisitAge: TimeInterval = 12 * 60 * 60
    /// Wait between retries of a failed dwell POST.
    private static let dwellRetryDelay: TimeInterval = 60

    override init() {
        super.init()
        manager.delegate = self
        loadState()
    }

    func startMonitoring(_ fences: [Geofence]) {
        allFences = fences.filter(\.isMonitorable)
        log("monitoring \(allFences.count)/\(fences.count) fences: \(allFences.map(\.displayName))")
        saveCache()
        manager.requestAlwaysAuthorization()
        manager.startMonitoringSignificantLocationChanges()
        // Force a fresh state check: the user may already be inside a fence, and iOS
        // only reports crossings, never "you were already inside" on its own.
        refreshMonitoredRegions(near: manager.location, forceStateCheck: true)
    }

    /// Reloads cached fences after iOS relaunches the app in the background for a region event.
    func resumeIfNeeded() {
        guard allFences.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let fences = try? JSONDecoder().decode([Geofence].self, from: data),
              !fences.isEmpty
        else { return }
        allFences = fences
        manager.startMonitoringSignificantLocationChanges()
        // A dwell may have come due while the app was suspended or terminated.
        for id in insideSince.keys {
            guard let fence = fence(for: id), fence.event == .dwell else { continue }
            checkDwell(fence)
            scheduleDwellCheck(fence)
        }
        updateDwellTracking()
    }

    func stopAll() {
        manager.monitoredRegions.forEach { manager.stopMonitoring(for: $0) }
        manager.stopMonitoringSignificantLocationChanges()
        dwellTasks.values.forEach { $0.cancel() }
        dwellTasks = [:]
        allFences = []
        insideSince = [:]
        lastSent = [:]
        dwellSent = []
        dwellInFlight = []
        dwellRetryAfter = [:]
        updateDwellTracking()
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
        saveState()
    }

    // MARK: - Region bookkeeping

    /// Monitors only the 20 nearest fences. Regions that stay in the set are left alone,
    /// because restarting a region resets iOS's inside/outside state for it.
    private func refreshMonitoredRegions(near location: CLLocation?, forceStateCheck: Bool = false) {
        let sorted = location.map { loc in
            allFences.sorted { $0.location.distance(from: loc) < $1.location.distance(from: loc) }
        } ?? allFences
        let wanted = Array(sorted.prefix(Self.maxRegions))
        let wantedIds = Set(wanted.map(\.identifier))

        for region in manager.monitoredRegions where !wantedIds.contains(region.identifier) {
            manager.stopMonitoring(for: region)
        }
        let monitoredIds = Set(manager.monitoredRegions.map(\.identifier))
        for fence in wanted {
            let region = fence.region
            if !monitoredIds.contains(fence.identifier) {
                manager.startMonitoring(for: region)
                manager.requestState(for: region)
            } else if forceStateCheck {
                manager.requestState(for: region)
            }
        }
    }

    private func fence(for identifier: String) -> Geofence? {
        allFences.first { $0.identifier == identifier }
    }

    // MARK: - Enter / exit / dwell

    fileprivate func handleInside(_ identifier: String) {
        guard let fence = fence(for: identifier) else { return }
        expireStaleVisits()
        let firstSeen = insideSince[identifier] == nil
        if firstSeen {
            insideSince[identifier] = Date()
            dwellSent.remove(identifier)
            saveState()
            log("inside \(fence.displayName)")
        } else if fence.event == .dwell, dwellSent.contains(identifier) {
            log("still inside \(fence.displayName); dwell already sent for this visit")
        }

        switch fence.event {
        case .enter:
            if firstSeen { send(.enter, for: fence) }
        case .dwell:
            checkDwell(fence)
            scheduleDwellCheck(fence)
        case .exit:
            break
        }
        updateDwellTracking()
    }

    fileprivate func handleOutside(_ identifier: String) {
        guard insideSince.removeValue(forKey: identifier) != nil else { return }
        dwellSent.remove(identifier)
        dwellRetryAfter[identifier] = nil
        dwellTasks.removeValue(forKey: identifier)?.cancel()
        saveState()
        if let fence = fence(for: identifier) {
            log("outside \(fence.displayName)")
            if fence.event == .exit { send(.exit, for: fence) }
        }
        updateDwellTracking()
    }

    /// Sends the dwell event once the user has been inside for `dwell_minutes`.
    /// The visit is only marked as sent after the POST succeeds, so a failed
    /// request (e.g. the app was suspended mid-request) is retried.
    private func checkDwell(_ fence: Geofence) {
        let id = fence.identifier
        guard fence.event == .dwell,
              !dwellSent.contains(id),
              !dwellInFlight.contains(id),
              let since = insideSince[id] else { return }
        if let retryAfter = dwellRetryAfter[id], Date() < retryAfter { return }
        let required = TimeInterval(max(fence.dwellMinutes ?? 0, 0) * 60)
        guard Date().timeIntervalSince(since) >= required else { return }
        dwellInFlight.insert(id)
        dwellTasks.removeValue(forKey: id)?.cancel()
        send(.dwell, for: fence) { [weak self] outcome in
            guard let self else { return }
            self.dwellInFlight.remove(id)
            // The user left while the request was in flight; that visit is over.
            guard self.insideSince[id] == since else { return }
            switch outcome {
            case .sent, .skipped:
                self.dwellSent.insert(id)
                self.dwellRetryAfter[id] = nil
                self.saveState()
            case .failed:
                // Retried on the next location update or region event.
                self.dwellRetryAfter[id] = Date().addingTimeInterval(Self.dwellRetryDelay)
            }
            self.updateDwellTracking()
        }
    }

    /// Drops visits older than `maxVisitAge`, so the next inside callback starts a new visit.
    private func expireStaleVisits(now: Date = Date()) {
        let stale = insideSince.filter { Self.isStaleVisit(since: $0.value, now: now) }.map(\.key)
        guard !stale.isEmpty else { return }
        for id in stale {
            insideSince[id] = nil
            dwellSent.remove(id)
            dwellRetryAfter[id] = nil
            dwellTasks.removeValue(forKey: id)?.cancel()
        }
        saveState()
        log("expired stale visits: \(stale)")
    }

    static func isStaleVisit(since: Date, now: Date) -> Bool {
        now.timeIntervalSince(since) > maxVisitAge
    }

    /// Foreground timer for dwell; background progress comes from location updates.
    private func scheduleDwellCheck(_ fence: Geofence) {
        let id = fence.identifier
        guard dwellTasks[id] == nil, !dwellSent.contains(id), !dwellInFlight.contains(id),
              let since = insideSince[id] else { return }
        let required = TimeInterval(max(fence.dwellMinutes ?? 0, 0) * 60)
        let remaining = max(required - Date().timeIntervalSince(since), 0)
        log("dwell for \(fence.displayName) fires in \(Int(remaining))s")
        dwellTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000) + 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.dwellTasks[id] = nil
            self.checkDwell(fence)
        }
    }

    /// While a dwell is pending, keep standard location updates on so the app keeps
    /// running in the background (requires the `location` background mode).
    private func updateDwellTracking() {
        let pending = insideSince.keys.contains { id in
            fence(for: id)?.event == .dwell && !dwellSent.contains(id)
        }
        guard pending != isTrackingForDwell else { return }
        isTrackingForDwell = pending
        if pending {
            if Self.hasLocationBackgroundMode {
                manager.allowsBackgroundLocationUpdates = true
                manager.pausesLocationUpdatesAutomatically = false
            }
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            if Self.hasLocationBackgroundMode {
                manager.allowsBackgroundLocationUpdates = false
            }
        }
    }

    private static var hasLocationBackgroundMode: Bool {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        return modes.contains("location")
    }

    enum SendOutcome {
        case sent
        /// Not sent because of `cooldown_minutes`; counts as handled for this visit.
        case skipped
        case failed
    }

    private func send(_ type: GeofenceEventType, for fence: Geofence,
                      completion: (@MainActor (SendOutcome) -> Void)? = nil) {
        let id = fence.identifier
        if let last = lastSent[id], let cooldown = fence.cooldownMinutes, cooldown > 0,
           Date().timeIntervalSince(last) < TimeInterval(cooldown * 60) {
            log("\(type.rawValue) for \(fence.displayName) skipped: cooldown \(cooldown)m")
            completion?(.skipped)
            return
        }
        guard let api else {
            log("\(type.rawValue) not sent: SDK not configured")
            completion?(.failed)
            return
        }
        lastSent[id] = Date()
        saveState()
        let location = manager.location
        log("sending \(type.rawValue) for \(fence.displayName)")
        // Region events wake the app for only ~10s; ask for more time so the POST completes.
        let backgroundTask = BackgroundTask(name: "GeoNest.\(type.rawValue)")
        Task { [weak self] in
            defer { backgroundTask.end() }
            do {
                try await api.sendEvent(fenceId: id, type: type, location: location)
                self?.log("\(type.rawValue) for \(fence.displayName) sent")
                completion?(.sent)
            } catch {
                // Allow a retry on the next trigger instead of waiting out the cooldown.
                self?.lastSent[id] = nil
                self?.saveState()
                self?.log("\(type.rawValue) for \(fence.displayName) failed: \(error)")
                completion?(.failed)
            }
        }
    }

    /// Location is only used locally to detect inside/outside; the backend only
    /// receives `/geofence/event` calls, never a per-update location ping.
    fileprivate func handleLocation(_ location: CLLocation) {
        refreshMonitoredRegions(near: location)
        // Fallback in case a region callback was missed: derive inside/outside from distance.
        for fence in allFences {
            let distance = location.distance(from: fence.location)
            let radius = CLLocationDistance(fence.radiusM ?? 0)
            if distance <= radius {
                handleInside(fence.identifier)
            } else if distance > radius + max(location.horizontalAccuracy, 0) {
                handleOutside(fence.identifier)
            }
        }
    }

    // MARK: - Persistence

    private func saveCache() {
        if let data = try? JSONEncoder().encode(allFences) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    private func saveState() {
        let defaults = UserDefaults.standard
        defaults.set(insideSince.mapValues(\.timeIntervalSince1970), forKey: Self.insideKey)
        defaults.set(lastSent.mapValues(\.timeIntervalSince1970), forKey: Self.lastSentKey)
        defaults.set(Array(dwellSent), forKey: Self.dwellSentKey)
    }

    private func loadState() {
        let defaults = UserDefaults.standard
        let inside = defaults.dictionary(forKey: Self.insideKey) as? [String: Double] ?? [:]
        let sent = defaults.dictionary(forKey: Self.lastSentKey) as? [String: Double] ?? [:]
        insideSince = inside.mapValues(Date.init(timeIntervalSince1970:))
        lastSent = sent.mapValues(Date.init(timeIntervalSince1970:))
        dwellSent = Set(defaults.stringArray(forKey: Self.dwellSentKey) ?? [])
        expireStaleVisits()
    }

    fileprivate func log(_ message: String) {
        // Messages hold fence names/ids and event types only, no personal data.
        geoNestLogger.notice("\(message, privacy: .public)")
    }
}

// CLLocationManager delivers callbacks on the thread it was created on (main here),
// so it is safe to assume main-actor isolation inside these delegate methods.
extension GeofenceManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { handleInside(id) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { handleOutside(id) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     didDetermineState state: CLRegionState, for region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated {
            log("region \(id) state: \(state == .inside ? "inside" : state == .outside ? "outside" : "unknown")")
            switch state {
            case .inside: handleInside(id)
            case .outside: handleOutside(id)
            case .unknown: break
            @unknown default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        MainActor.assumeIsolated { handleLocation(location) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            log("location authorization: \(status.rawValue)")
            // Regions registered before permission was granted need their state re-checked.
            if status == .authorizedAlways || status == .authorizedWhenInUse {
                refreshMonitoredRegions(near: self.manager.location, forceStateCheck: true)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     monitoringDidFailFor region: CLRegion?, withError error: Error) {
        let id = region?.identifier ?? "nil"
        let message = error.localizedDescription
        MainActor.assumeIsolated { log("monitoring failed for \(id): \(message)") }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        MainActor.assumeIsolated { log("location error: \(message)") }
    }
}
