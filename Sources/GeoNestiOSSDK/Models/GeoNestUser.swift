//
//  GeoNestUser.swift
//  GeoNestiOSSDK
//

import Foundation
import UIKit

/// Identity and contact details sent to `/register` and `/geofence/update`.
public struct GeoNestUser: Codable, Sendable, Equatable {
    public var userId: String
    /// Identifies the device in geofence events. Pass a stable ID if the app has one.
    public var deviceId: String
    public var email: String?
    public var phone: String?
    public var fcmToken: String?
    public var latitude: String?
    public var longitude: String?
    public var timezone: String

    public init(userId: String,
                deviceId: String? = nil,
                email: String? = nil,
                phone: String? = nil,
                fcmToken: String? = nil,
                latitude: String? = nil,
                longitude: String? = nil,
                timezone: String = TimeZone.current.identifier) {
        self.userId = userId
        self.deviceId = deviceId
            ?? UIDevice.current.identifierForVendor?.uuidString
            ?? "UNKNOWN_DEVICE"
        self.email = email
        self.phone = phone
        self.fcmToken = fcmToken
        self.latitude = latitude
        self.longitude = longitude
        self.timezone = timezone
    }
}
