import Foundation
import Testing
@testable import GeoNestiOSSDK

struct GeofenceDecodingTests {
    @Test func decodesSnakeCaseFields() throws {
        let json = """
        [{"campaign_id": 1, "geofence_id": 42, "name": "Store", "shape": "circle",
          "lat": 12.97, "lng": 77.59, "radius_m": 150, "geofence_status": "active",
          "event_type": "EXIT"}]
        """
        let fences = try JSONDecoder().decode([Geofence].self, from: Data(json.utf8))
        let fence = try #require(fences.first)
        #expect(fence.geofenceId == 42)
        #expect(fence.radiusM == 150)
        #expect(fence.event == .exit)
        #expect(fence.isMonitorable)
        #expect(fence.region.identifier == "42")
    }

    @MainActor @Test func visitOlderThanMaxAgeIsStale() {
        let now = Date()
        let maxAge = GeofenceManager.maxVisitAge
        #expect(!GeofenceManager.isStaleVisit(since: now.addingTimeInterval(-60), now: now))
        #expect(!GeofenceManager.isStaleVisit(since: now.addingTimeInterval(-maxAge), now: now))
        #expect(GeofenceManager.isStaleVisit(since: now.addingTimeInterval(-maxAge - 1), now: now))
    }

    @Test func inactiveFenceIsNotMonitorable() throws {
        let json = #"{"geofence_id": 1, "lat": 0, "lng": 0, "radius_m": 100, "status": "inactive"}"#
        let fence = try JSONDecoder().decode(Geofence.self, from: Data(json.utf8))
        #expect(!fence.isMonitorable)
    }
}
