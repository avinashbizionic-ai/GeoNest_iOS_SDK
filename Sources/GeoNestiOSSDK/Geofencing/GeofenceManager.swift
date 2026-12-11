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

    private static let cacheKey = "GeoNest.cachedGeofences"
    /// iOS monitors at most 20 regions per app.
    private static let maxRegions = 20

    override init() {
        super.init()
        manager.delegate = self
    }

    func startMonitoring(_ fences: [Geofence]) {
        allFences = fences.filter(\.isMonitorable)
        saveCache()
        manager.requestAlwaysAuthorization()
        manager.startMonitoringSignificantLocationChanges()
        refreshMonitoredRegions(near: manager.location)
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
    }

    func stopAll() {
        manager.monitoredRegions.forEach { manager.stopMonitoring(for: $0) }
        manager.stopMonitoringSignificantLocationChanges()
        allFences = []
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
    }

    // Monitor only the 20 nearest fences, re-evaluated on each significant location change.
    private func refreshMonitoredRegions(near location: CLLocation?) {
        manager.monitoredRegions.forEach { manager.stopMonitoring(for: $0) }
        let sorted = location.map { loc in
            allFences.sorted { $0.location.distance(from: loc) < $1.location.distance(from: loc) }
        } ?? allFences
        sorted.prefix(Self.maxRegions).forEach { manager.startMonitoring(for: $0.region) }
    }

    private func saveCache() {
        if let data = try? JSONEncoder().encode(allFences) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    fileprivate func handleRegion(_ identifier: String, type: GeofenceEventType) {
        guard let api else { return }
        let location = manager.location
        Task { try? await api.sendEvent(fenceId: identifier, type: type, location: location) }
    }

    fileprivate func handleLocation(_ location: CLLocation) {
        if let api {
            Task { try? await api.sendUpdate(location: location) }   // /geofence/update
        }
        refreshMonitoredRegions(near: location)
    }
}

// CLLocationManager delivers callbacks on the thread it was created on (main here),
// so it is safe to assume main-actor isolation inside these delegate methods.
extension GeofenceManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { handleRegion(id, type: .enter) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { handleRegion(id, type: .exit) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        MainActor.assumeIsolated { handleLocation(location) }
    }
}
