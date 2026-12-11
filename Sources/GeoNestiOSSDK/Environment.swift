//
//  Environment.swift
//  GeoNestiOSSDK
//
//  Created by Syeda Ummatul Haseeb on 11/12/26.
//

import Foundation

public enum GeoNestEnvironment: Sendable {
    case development, production

    var baseURL: URL {
        switch self {
        case .development: return URL(string: "https://dev.leadnest.ai/api")!
        case .production:  return URL(string: "https://www.leadnest.ai/api")!
        }
    }
}

enum Endpoint {                        // internal: clients never see this
    static let register  = "/register"
    static let geofences = "/geofences"
    static let event     = "/geofence/event"
    static let update    = "/geofence/update"
}
