//
//  Geofence.swift
//  GeoNestiOSSDK
//
//  Created by Syeda Ummatul Haseeb on 11/12/26.
//

import Foundation
import CoreLocation

public enum GeofenceEventType: String, Codable, Sendable {
    case enter, exit, dwell
}

/// A campaign geofence as returned by `/geofences`.
/// Same fields as `CampignListData` in the app, but using `Codable`
/// so the SDK has no dependency on ObjectMapper.
public struct Geofence: Codable, Sendable, Hashable {
    public var campaignId: Int?
    public var geofenceId: Int?
    public var name: String?
    public var shape: String?
    public var lat: Double?
    public var lng: Double?
    public var radiusM: Int?
    public var polygonGeojson: String?
    public var status: String?
    public var geofenceStatus: String?
    public var eventType: String?
    public var dwellMinutes: Int?
    public var cooldownMinutes: Int?
    public var startDate: String?
    public var endDate: String?
    public var activeHoursStart: String?
    public var activeHoursEnd: String?
    public var timezone: String?
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case campaignId       = "campaign_id"
        case geofenceId       = "geofence_id"
        case name
        case shape
        case lat
        case lng
        case radiusM          = "radius_m"
        case polygonGeojson   = "polygon_geojson"
        case status
        case geofenceStatus   = "geofence_status"
        case eventType        = "event_type"
        case dwellMinutes     = "dwell_minutes"
        case cooldownMinutes  = "cooldown_minutes"
        case startDate        = "start_date"
        case endDate          = "end_date"
        case activeHoursStart = "active_hours_start"
        case activeHoursEnd   = "active_hours_end"
        case timezone
        case updatedAt        = "updated_at"
    }

    public var event: GeofenceEventType {
        GeofenceEventType(rawValue: (eventType ?? "enter").lowercased()) ?? .enter
    }

    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return "Campaign #\(geofenceId ?? 0)"
    }

    public var isMonitorable: Bool {
        let currentStatus = (geofenceStatus ?? status ?? "active").lowercased()
        let isActive = currentStatus == "active" || currentStatus == "1" || currentStatus == "true"
        let isCircle = (shape ?? "circle").lowercased() == "circle"
        return isCircle && isActive && (radiusM ?? 0) > 0 && (geofenceId ?? 0) > 0
            && lat != nil && lng != nil
    }

    /// Region identifier used with CLLocationManager; maps back to `geofenceId`.
    var identifier: String { String(geofenceId ?? 0) }

    var location: CLLocation {
        CLLocation(latitude: lat ?? 0, longitude: lng ?? 0)
    }

    var region: CLCircularRegion {
        let region = CLCircularRegion(
            center: CLLocationCoordinate2D(latitude: lat ?? 0, longitude: lng ?? 0),
            radius: CLLocationDistance(radiusM ?? 0),
            identifier: identifier
        )
        // Dwell is detected as an enter followed by staying inside, so it needs entry events too.
        region.notifyOnEntry = event == .enter || event == .dwell
        region.notifyOnExit = event == .exit || event == .dwell
        return region
    }
}
