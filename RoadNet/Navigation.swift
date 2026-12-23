// Navigation.swift — 导航（1.1.0）
// 选目的地后用 MapKit MKDirections 规划驾车路线（距离/预计时间/途经道路/分段指引），
// 开始导航可跳转系统地图（Apple 地图）驾车导航，或应用内跟随定位显示路线与剩余距离。
// 限制：应用内为跟随定位+路线显示，无语音播报/车道级引导；正式导航建议跳系统地图。
import Foundation
import MapKit
import CoreLocation

struct NavDestination: Identifiable, Hashable {
    let name: String
    let latitude: Double
    let longitude: Double
    var id: String { "\(name)-\(latitude)-\(longitude)" }
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct NavRouteInfo {
    let distanceKm: Double
    let etaMinutes: Int
    let routeName: String
    let coordinates: [CLLocationCoordinate2D]
    let steps: [String]
    let notices: [String]
}

enum NavPlanner {
    /// MapKit 驾车路线规划：当前位置 -> 目的地
    static func plan(from source: CLLocationCoordinate2D,
                     to destination: NavDestination) async throws -> NavRouteInfo {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: source))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination.coordinate))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false
        let response = try await MKDirections(request: request).calculate()
        guard let route = response.routes.first else {
            throw NSError(domain: "RoadNetNav", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "没有找到驾车路线"])
        }
        let polyline = route.polyline
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid,
                                              count: polyline.pointCount)
        polyline.getCoordinates(&coords, range: NSRange(location: 0, length: polyline.pointCount))
        return NavRouteInfo(
            distanceKm: route.distance / 1000,
            etaMinutes: Int((route.expectedTravelTime / 60).rounded()),
            routeName: route.name,
            coordinates: coords,
            steps: route.steps.map(\.instructions).filter { !$0.isEmpty },
            notices: route.advisoryNotices
        )
    }

    /// 跳转系统地图（Apple 地图）开始驾车导航
    static func openInSystemMaps(destination: NavDestination) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: destination.coordinate))
        item.name = destination.name
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
        ])
    }
}
