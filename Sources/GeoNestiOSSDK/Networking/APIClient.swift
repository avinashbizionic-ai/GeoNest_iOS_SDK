//
//  APIClient.swift
//  GeoNestiOSSDK
//
//  Created by Syeda Ummatul Haseeb on 11/12/26.
//

import Foundation
import CoreLocation

public enum GeoNestError: Error, Sendable {
    case notConfigured
    case invalidResponse
    case httpStatus(Int, body: String)
    /// HTTP 2xx, but the backend answered `"success": false`.
    case rejected(message: String)
}

/// Internal networking layer. Clients use `GeoNest`, never this type directly.
/// Payloads follow the Leadnest backend: the API key travels as `app_api_key`
/// and events are keyed by `device_id`.
struct APIClient: Sendable {
    let apiKey: String
    let environment: GeoNestEnvironment
    var user: GeoNestUser?
    var session: URLSession = .shared

    func register(_ user: GeoNestUser) async throws {
        var body = userFields(user)
        body["platform"] = "ios"
        if let fcmToken = user.fcmToken { body["fcm_token"] = fcmToken }
        if let latitude = user.latitude { body["latitude"] = latitude }
        if let longitude = user.longitude { body["longitude"] = longitude }
        body["device_timezone"] = user.timezone
        _ = try await send(path: Endpoint.register, method: "POST", body: body)
    }

    /// Profile changes after registration. This is the only caller of `/geofence/update`,
    /// and it sends exactly `app_api_key`, `device_id`, `user_id`, `email` and `phone`.
    func updateUser(_ user: GeoNestUser) async throws {
        let body: [String: Any] = [
            "device_id": user.deviceId,
            "user_id": user.userId,
            "email": user.email ?? "",
            "phone": user.phone ?? "",
        ]
        _ = try await send(path: Endpoint.update, method: "POST", body: body)
    }

    func fetchGeofences() async throws -> [Geofence] {
        let data = try await send(path: Endpoint.geofences, method: "GET")
        let decoder = JSONDecoder()
        // Accept either a bare array or a `{ "data": [...] }` envelope.
        if let fences = try? decoder.decode([Geofence].self, from: data) {
            return fences
        }
        return try decoder.decode(Envelope<[Geofence]>.self, from: data).data
    }

    func sendEvent(fenceId: String, type: GeofenceEventType, location: CLLocation?) async throws {
        let formatter = ISO8601DateFormatter()
        let body: [String: Any] = [
            "device_id": user?.deviceId ?? "UNKNOWN_DEVICE",
            "geofence_id": Int(fenceId) ?? 0,
            "event": type.rawValue,
            "latitude": location?.coordinate.latitude ?? 0,
            "longitude": location?.coordinate.longitude ?? 0,
            "occurred_at": formatter.string(from: Date()),
        ]
        let data = try await send(path: Endpoint.event, method: "POST", body: body, asJSON: true)
        // The backend can answer 200 with `"success": false` (e.g. event not accepted),
        // so check the flag instead of treating every 2xx as delivered.
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = json?["message"] as? String ?? ""
        if let success = json?["success"] as? Bool, !success {
            throw GeoNestError.rejected(message: message)
        }
        geoNestLogger.notice("event \(type.rawValue, privacy: .public) for fence \(fenceId, privacy: .public) accepted: \(message, privacy: .public)")
    }

    private func userFields(_ user: GeoNestUser) -> [String: Any] {
        var body: [String: Any] = [
            "user_id": user.userId,
            "device_id": user.deviceId,
        ]
        if let email = user.email { body["email"] = email }
        if let phone = user.phone { body["phone"] = phone }
        return body
    }

    // MARK: - Private

    private struct Envelope<T: Decodable>: Decodable {
        let data: T
    }

    /// `key=value&...` with RFC 3986 unreserved characters left as-is (so `+` in phone becomes `%2B`).
    private static func formEncoded(_ body: [String: Any]) -> Data {
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ string: String) -> String {
            string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
        }
        let query = body
            .sorted { $0.key < $1.key }
            .map { "\(escape($0.key))=\(escape("\($0.value)"))" }
            .joined(separator: "&")
        return Data(query.utf8)
    }

    /// POST bodies are form-encoded by default, matching how the backend reads
    /// `/register` and `/geofence/update`; `/geofence/event` takes JSON.
    private func send(path: String, method: String, body: [String: Any]? = nil,
                      asJSON: Bool = false) async throws -> Data {
        var components = URLComponents(
            url: environment.baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )
        if method == "GET" {
            components?.queryItems = [URLQueryItem(name: "app_api_key", value: apiKey)]
        }
        guard let url = components?.url else { throw GeoNestError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if var body {
            body["app_api_key"] = apiKey
            if asJSON {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            } else {
                request.setValue("application/x-www-form-urlencoded; charset=utf-8",
                                 forHTTPHeaderField: "Content-Type")
                request.httpBody = Self.formEncoded(body)
            }
        }

        #if DEBUG
        print("[GeoNest] \(method) \(url.absoluteString)")
        if let httpBody = request.httpBody {
            print("[GeoNest] body: \(String(decoding: httpBody, as: UTF8.self))")
        }
        #endif

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GeoNestError.invalidResponse }

        #if DEBUG
        print("[GeoNest] \(http.statusCode) \(path): \(String(decoding: data.prefix(500), as: UTF8.self))")
        #endif
        // Status only; bodies can contain personal data and stay DEBUG-only.
        geoNestLogger.notice("\(method, privacy: .public) \(path, privacy: .public) → \(http.statusCode)")

        guard (200..<300).contains(http.statusCode) else {
            throw GeoNestError.httpStatus(http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
        return data
    }
}
