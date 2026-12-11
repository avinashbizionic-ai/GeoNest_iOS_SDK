//
//  GeoNestiOSSDK.swift
//  GeoNestiOSSDK
//

import Foundation

/// Public entry point of the SDK.
///
/// ```swift
/// // AppDelegate.didFinishLaunching
/// GeoNest.shared.configure(apiKey: "YOUR_KEY", environment: .production)
/// // after login
/// try await GeoNest.shared.start(user: GeoNestUser(userId: user.id, email: user.email))
/// ```
@MainActor
public final class GeoNest {
    public static let shared = GeoNest()
    private init() {}

    private var api: APIClient?
    private lazy var geofenceManager = GeofenceManager()

    private static let userKey = "GeoNest.user"

    /// Geofences fetched by the last `start(user:)` or `refreshGeofences()`.
    public private(set) var geofences: [Geofence] = []

    /// The user registered by the last `start(user:)`, restored across launches.
    public var currentUser: GeoNestUser? { api?.user }

    /// Call in didFinishLaunching. This matters: iOS relaunches the app in the
    /// background when a region event fires, and the SDK must be configured again then.
    public func configure(apiKey: String, environment: GeoNestEnvironment = .production) {
        var client = APIClient(apiKey: apiKey, environment: environment)
        client.user = Self.loadUser()
        api = client
        geofenceManager.api = client
        geofenceManager.resumeIfNeeded()
    }

    /// Call after login. Registers the user, then fetches and monitors geofences.
    public func start(user: GeoNestUser) async throws {
        let api = try setUser(user)
        // A failed registration must not block fetching geofences; report it afterwards.
        var registerError: Error?
        do {
            try await api.register(user)
        } catch {
            registerError = error
        }
        try await refreshGeofences()
        if let registerError { throw registerError }
    }

    /// Re-fetches geofences and restarts monitoring without registering again.
    @discardableResult
    public func refreshGeofences() async throws -> [Geofence] {
        guard let api else { throw GeoNestError.notConfigured }
        let fences = try await api.fetchGeofences()
        geofences = fences
        geofenceManager.startMonitoring(fences)
        return fences
    }

    /// Convenience for when only a user ID is known.
    public func start(userId: String) async throws {
        try await start(user: GeoNestUser(userId: userId))
    }

    /// Call when the user's profile (email/phone) changes.
    public func updateUser(_ user: GeoNestUser) async throws {
        let api = try setUser(user)
        try await api.updateUser(user)
    }

    /// Call on logout.
    public func stop() {
        geofenceManager.stopAll()
        api?.user = nil
        if let api { geofenceManager.api = api }
        UserDefaults.standard.removeObject(forKey: Self.userKey)
    }

    // MARK: - Private

    private func setUser(_ user: GeoNestUser) throws -> APIClient {
        guard var api else { throw GeoNestError.notConfigured }
        api.user = user
        self.api = api
        geofenceManager.api = api
        if let data = try? JSONEncoder().encode(user) {
            UserDefaults.standard.set(data, forKey: Self.userKey)
        }
        return api
    }

    private static func loadUser() -> GeoNestUser? {
        guard let data = UserDefaults.standard.data(forKey: userKey) else { return nil }
        return try? JSONDecoder().decode(GeoNestUser.self, from: data)
    }
}
