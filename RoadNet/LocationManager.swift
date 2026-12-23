// LocationManager.swift — 定位（显示位置、算附近公路）
// 1.4.0 性能：定位更新节流。普通模式移动不足约 40 米不发布，
// 避免每次 GPS 回调都触发整页 SwiftUI 重算；导航模式约 8 米发布一次。
// 地图上的蓝点由 MapKit 自己显示，不受此节流影响。
import Foundation
import CoreLocation
import Combine

final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var coordinate: CLLocationCoordinate2D?
    @Published var authorized = false

    private let manager = CLLocationManager()
    private var lastPublished: CLLocation?
    private var navigationMode = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 40
    }

    func request() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    /// 应用内导航跟随时提高定位精度与频率
    func setNavigationMode(_ on: Bool) {
        navigationMode = on
        if on {
            manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            manager.distanceFilter = 8
            manager.startUpdatingLocation()
        } else {
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 40
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let nowAuthorized = (status == .authorizedWhenInUse || status == .authorizedAlways)
        if authorized != nowAuthorized { authorized = nowAuthorized }
        if nowAuthorized { manager.startUpdatingLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        let threshold: CLLocationDistance = navigationMode ? 8 : 40
        if let last = lastPublished, latest.distance(from: last) < threshold {
            return
        }
        lastPublished = latest
        coordinate = latest.coordinate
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
