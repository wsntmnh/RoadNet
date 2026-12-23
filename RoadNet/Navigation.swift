// Navigation.swift — 导航（1.3.0）
// 入口：地图页大「导航」按钮搜目的地（地点/城市/出口/服务区/加油站/地图点选）。
// MapKit MKDirections 规划驾车路线（多路线可选，距离/预计时间/途经道路/分步指引）；
// 开始导航为应用内跟随：定位跟随、路线高亮、剩余距离/预计到达、下一步指引、偏离自动重规划。
// 也可跳转系统地图 / 高德 / 百度导航（装了才显示，坐标为国内 GCJ-02）。
// 限制：应用内无语音播报/车道级引导；正式长途导航建议跳高德/百度/系统地图。
import Foundation
import MapKit
import CoreLocation
import UIKit

struct NavDestination: Identifiable, Hashable {
    let name: String
    var subtitle: String = ""
    let latitude: Double
    let longitude: Double
    var id: String { "\(name)-\(latitude)-\(longitude)" }
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct NavStepInfo {
    let instructions: String
    let distanceMeters: Double
    let coordinate: CLLocationCoordinate2D?
}

struct NavRouteInfo: Identifiable {
    let id = UUID()
    let distanceKm: Double
    let etaMinutes: Int
    let routeName: String
    let coordinates: [CLLocationCoordinate2D]
    let steps: [NavStepInfo]
    let notices: [String]
    /// 规划时预计算：每个折线点的累计里程（米），进度计算不再逐次全量重算
    let cumulativeMeters: [Double]
    /// 规划时预计算：每个分步起点在路线上的沿程位置（米），与 steps 一一对应
    let stepAlongMeters: [Double?]
}

/// 应用内导航进度（按当前位置投影到路线折线计算）
struct NavProgress {
    let remainingKm: Double
    let remainingMinutes: Int
    let nextInstruction: String?
    let distanceToNextMeters: Double?
    let offRouteMeters: Double
    let arrived: Bool
}

enum NavPlanner {
    /// MapKit 驾车路线规划：当前位置 -> 目的地，返回多条可选路线
    static func plan(from source: CLLocationCoordinate2D,
                     to destination: NavDestination) async throws -> [NavRouteInfo] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: source))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination.coordinate))
        request.transportType = .automobile
        request.requestsAlternateRoutes = true
        let response = try await MKDirections(request: request).calculate()
        guard !response.routes.isEmpty else {
            throw NSError(domain: "RoadNetNav", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "没有找到驾车路线"])
        }
        return response.routes.map { route in
            let coords = coordinates(of: route.polyline)
            let steps = route.steps.compactMap { step -> NavStepInfo? in
                guard !step.instructions.isEmpty else { return nil }
                return NavStepInfo(instructions: step.instructions,
                                   distanceMeters: step.distance,
                                   coordinate: coordinates(of: step.polyline).first)
            }
            // 累计里程与分步沿程位置只在规划时算一次
            var cumulative: [Double] = [0]
            cumulative.reserveCapacity(coords.count)
            for i in 1..<max(coords.count, 1) {
                cumulative.append(cumulative[i - 1] + haversineKm(coords[i - 1], coords[i]) * 1000)
            }
            let stepAlong: [Double?] = steps.map { step in
                guard let stepCoord = step.coordinate, !coords.isEmpty else { return nil }
                let kx = cos(stepCoord.latitude * .pi / 180)
                var bestIndex = 0
                var bestSq = Double.greatestFiniteMagnitude
                for (i, c) in coords.enumerated() {
                    let dLat = c.latitude - stepCoord.latitude
                    let dLon = (c.longitude - stepCoord.longitude) * kx
                    let sq = dLat * dLat + dLon * dLon
                    if sq < bestSq { bestSq = sq; bestIndex = i }
                }
                return cumulative[bestIndex]
            }
            return NavRouteInfo(
                distanceKm: route.distance / 1000,
                etaMinutes: Int((route.expectedTravelTime / 60).rounded()),
                routeName: route.name,
                coordinates: coords,
                steps: steps,
                notices: route.advisoryNotices,
                cumulativeMeters: cumulative,
                stepAlongMeters: stepAlong
            )
        }
    }

    private static func coordinates(of polyline: MKPolyline) -> [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid,
                                              count: polyline.pointCount)
        if polyline.pointCount > 0 {
            polyline.getCoordinates(&coords, range: NSRange(location: 0, length: polyline.pointCount))
        }
        return coords
    }

    /// 地点搜索（城市/地点/地址），MapKit 本地搜索
    static func searchPlaces(query: String,
                             near center: CLLocationCoordinate2D?) async -> [NavDestination] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let center {
            request.region = MKCoordinateRegion(
                center: center,
                span: MKCoordinateSpan(latitudeDelta: 3, longitudeDelta: 3))
        }
        guard let response = try? await MKLocalSearch(request: request).start() else { return [] }
        return response.mapItems.prefix(15).compactMap { item in
            guard let name = item.name, !name.isEmpty else { return nil }
            let placemark = item.placemark
            var parts: [String] = []
            if let locality = placemark.locality { parts.append(locality) }
            if let subLocality = placemark.subLocality { parts.append(subLocality) }
            if let thoroughfare = placemark.thoroughfare { parts.append(thoroughfare) }
            return NavDestination(name: name,
                                  subtitle: parts.joined(separator: " "),
                                  latitude: placemark.coordinate.latitude,
                                  longitude: placemark.coordinate.longitude)
        }
    }

    /// 内置数据搜索：途经城市 + 高速出口/服务区/加油站
    static func searchBuiltIn(query: String) -> [NavDestination] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var seenCities = Set<String>()
        var cities: [NavDestination] = []
        for entry in RoadData.cityIndex where entry.lowerName.contains(q) {
            if seenCities.insert(entry.city.name).inserted {
                cities.append(NavDestination(name: entry.city.name,
                                             subtitle: "\(entry.road.code) \(entry.road.name) 途经城市",
                                             latitude: entry.city.latitude,
                                             longitude: entry.city.longitude))
                if cities.count >= 15 { break }
            }
        }
        let pois = POIData.search(query: q, limit: 20)
            .map { poi in
                NavDestination(name: poi.name,
                               subtitle: "\(poi.roadCode) \(poi.roadName) · \(poi.kind.rawValue)",
                               latitude: poi.latitude,
                               longitude: poi.longitude)
            }
        return cities + pois
    }

    /// 导航进度：投影到路线，算剩余距离/下一步/是否偏离
    static func progress(route: NavRouteInfo,
                         current: CLLocationCoordinate2D) -> NavProgress {
        let coords = route.coordinates
        guard coords.count >= 2 else {
            return NavProgress(remainingKm: route.distanceKm,
                               remainingMinutes: route.etaMinutes,
                               nextInstruction: route.steps.first?.instructions,
                               distanceToNextMeters: nil,
                               offRouteMeters: 0,
                               arrived: false)
        }
        // 本地平面近似（米）
        let kx = 111_320.0 * cos(current.latitude * .pi / 180)
        let ky = 110_570.0
        func xy(_ c: CLLocationCoordinate2D) -> (Double, Double) {
            ((c.longitude - current.longitude) * kx, (c.latitude - current.latitude) * ky)
        }
        let cumulative = route.cumulativeMeters
        let total = cumulative.last ?? route.distanceKm * 1000
        var bestOff = Double.greatestFiniteMagnitude
        var bestAlong = 0.0
        for i in 0..<(coords.count - 1) {
            let (ax, ay) = xy(coords[i])
            let (bx, by) = xy(coords[i + 1])
            let dx = bx - ax
            let dy = by - ay
            let len2 = dx * dx + dy * dy
            var t = len2 > 0 ? -(ax * dx + ay * dy) / len2 : 0
            t = max(0, min(1, t))
            let cx = ax + t * dx
            let cy = ay + t * dy
            let off = sqrt(cx * cx + cy * cy)
            if off < bestOff {
                bestOff = off
                bestAlong = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
            }
        }
        let remainingMeters = max(0, total - bestAlong)
        let fraction = total > 0 ? remainingMeters / total : 0
        // 下一步：沿程位置在当前位置之后的第一个分步（规划时已预计算）
        var nextInstruction: String?
        var distanceToNext: Double?
        for (index, step) in route.steps.enumerated() {
            guard index < route.stepAlongMeters.count,
                  let stepAlong = route.stepAlongMeters[index] else { continue }
            if stepAlong > bestAlong + 30 {
                nextInstruction = step.instructions
                distanceToNext = stepAlong - bestAlong
                break
            }
        }
        if nextInstruction == nil, remainingMeters > 100 {
            nextInstruction = route.steps.last?.instructions
        }
        return NavProgress(
            remainingKm: remainingMeters / 1000,
            remainingMinutes: Int((Double(route.etaMinutes) * fraction).rounded()),
            nextInstruction: nextInstruction,
            distanceToNextMeters: distanceToNext,
            offRouteMeters: bestOff,
            arrived: remainingMeters < 120
        )
    }

    // MARK: - 跳转外部导航

    /// 跳转系统地图（Apple 地图）开始驾车导航
    static func openInSystemMaps(destination: NavDestination) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: destination.coordinate))
        item.name = destination.name
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
        ])
    }

    /// 已安装的第三方导航（高德/百度），装了才返回
    static func externalApps(destination: NavDestination) -> [(name: String, url: URL)] {
        var result: [(String, URL)] = []
        let name = destination.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        // 高德：dev=0 表示坐标已是 GCJ-02
        if let probe = URL(string: "iosamap://"),
           UIApplication.shared.canOpenURL(probe),
           let url = URL(string: "iosamap://navi?sourceApplication=RoadNet&poiname=\(name)&lat=\(destination.latitude)&lon=\(destination.longitude)&dev=0&style=2") {
            result.append(("高德导航", url))
        }
        // 百度：coord_type=gcj02
        if let probe = URL(string: "baidumap://"),
           UIApplication.shared.canOpenURL(probe),
           let url = URL(string: "baidumap://map/direction?destination=name:\(name)|latlng:\(destination.latitude),\(destination.longitude)&mode=driving&coord_type=gcj02&src=RoadNet") {
            result.append(("百度导航", url))
        }
        return result
    }

    static func openExternal(_ url: URL) {
        UIApplication.shared.open(url)
    }
}
