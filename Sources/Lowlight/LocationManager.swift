import Foundation
import CoreLocation
import AppKit

final class LocationManager: NSObject, CLLocationManagerDelegate {
    static let shared = LocationManager()

    private let manager = CLLocationManager()
    private static let keyLat = "cachedLocationLatitude"
    private static let keyLng = "cachedLocationLongitude"
    private static let keyHasCached = "hasCachedLocation"

    var onLocationUpdated: ((CLLocationCoordinate2D) -> Void)?
    var onAuthorizationChanged: ((CLAuthorizationStatus) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var cachedCoordinate: CLLocationCoordinate2D? {
        guard UserDefaults.standard.bool(forKey: Self.keyHasCached) else { return nil }
        let lat = UserDefaults.standard.double(forKey: Self.keyLat)
        let lng = UserDefaults.standard.double(forKey: Self.keyLng)
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    var authorizationStatus: CLAuthorizationStatus {
        manager.authorizationStatus
    }

    var isAuthorized: Bool {
        let status = manager.authorizationStatus
        return status == .authorizedAlways || status == .authorized
    }

    var isDenied: Bool {
        let status = manager.authorizationStatus
        return status == .denied || status == .restricted
    }

    var isPending: Bool {
        manager.authorizationStatus == .notDetermined
    }

    static func openLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestAuthorizationAndFetchLocation() {
        NSApp.activate(ignoringOtherApps: true)
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if isAuthorized {
            refreshLocation()
        }
    }

    func refreshLocation() {
        guard isAuthorized else { return }
        manager.requestLocation()
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorizationChanged?(manager.authorizationStatus)
        if isAuthorized {
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let coord = loc.coordinate
        UserDefaults.standard.set(coord.latitude, forKey: Self.keyLat)
        UserDefaults.standard.set(coord.longitude, forKey: Self.keyLng)
        UserDefaults.standard.set(true, forKey: Self.keyHasCached)
        onLocationUpdated?(coord)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Silent recovery: relies on cached location or custom fallback
    }
}
