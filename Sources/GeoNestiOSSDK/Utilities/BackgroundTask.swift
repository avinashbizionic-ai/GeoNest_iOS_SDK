//
//  BackgroundTask.swift
//  GeoNestiOSSDK
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Asks iOS for extra running time (about 30s) so work started during a short
/// background wake, such as a region event, can finish before the app is suspended.
@MainActor
final class BackgroundTask {
    #if canImport(UIKit)
    private var id: UIBackgroundTaskIdentifier = .invalid
    #endif

    init(name: String) {
        #if canImport(UIKit)
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
        #endif
    }

    /// Safe to call more than once.
    func end() {
        #if canImport(UIKit)
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
        #endif
    }
}
