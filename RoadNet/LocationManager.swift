// LocationManager.swift — 定位（显示位置、算附近公路）
import Foundation
import CoreLocation
import Combine

final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var coordinate: CLLocationCoordinate2D?
    @Published var authorized = false

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func request() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        authorized = (status == .authorizedWhenInUse || status == .authorizedAlways)
        if authorized { manager.startUpdatingLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        coordinate = locations.last?.coordinate
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 定位失败不打扰用户，地图照常可用
    }
}

/// 点到线路（途经城市连线）的近似距离，单位公里
func distanceKm(from point: CLLocationCoordinate2D, to road: Road) -> Double {
    let coords = road.coordinates
    guard let first = coords.first else { return .greatestFiniteMagnitude }
    if coords.count == 1 {
        return haversineKm(point, first)
    }
    var best = Double.greatestFiniteMagnitude
    for i in 0..<(coords.count - 1) {
        best = min(best, segmentDistanceKm(point, coords[i], coords[i + 1]))
    }
    return best
}

private func haversineKm(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    let r = 6371.0
    let dLat = (b.latitude - a.latitude) * .pi / 180
    let dLon = (b.longitude - a.longitude) * .pi / 180
    let la1 = a.latitude * .pi / 180
    let la2 = b.latitude * .pi / 180
    let h = sin(dLat / 2) * sin(dLat / 2) + cos(la1) * cos(la2) * sin(dLon / 2) * sin(dLon / 2)
    return 2 * r * asin(min(1, sqrt(h)))
}

private func segmentDistanceKm(_ p: CLLocationCoordinate2D,
                               _ a: CLLocationCoordinate2D,
                               _ b: CLLocationCoordinate2D) -> Double {
    // 本地平面近似（公里）
    let kx = 111.32 * cos(p.latitude * .pi / 180)
    let ky = 110.57
    func xy(_ c: CLLocationCoordinate2D) -> (Double, Double) {
        ((c.longitude - p.longitude) * kx, (c.latitude - p.latitude) * ky)
    }
    let (ax, ay) = xy(a)
    let (bx, by) = xy(b)
    let dx = bx - ax
    let dy = by - ay
    let len2 = dx * dx + dy * dy
    var t = len2 > 0 ? -(ax * dx + ay * dy) / len2 : 0
    t = max(0, min(1, t))
    let cx = ax + t * dx
    let cy = ay + t * dy
    return sqrt(cx * cx + cy * cy)
}
