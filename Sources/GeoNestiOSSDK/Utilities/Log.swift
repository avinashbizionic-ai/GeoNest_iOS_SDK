//
//  Log.swift
//  GeoNestiOSSDK
//

import os

/// Unified logging, so geofence activity is visible in Console.app for release
/// builds and background wakes, where `print` output is not captured.
/// Filter Console.app by subsystem `ai.leadnest.GeoNest`.
let geoNestLogger = Logger(subsystem: "ai.leadnest.GeoNest", category: "GeoNest")
