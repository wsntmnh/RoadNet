// POIData.swift — 高速公路出口 / 服务区 / 加油站（1.1.0）
// 数据说明：出口按沿线主要城市（互通/出入口）整理；服务区为沿线代表性服务区，
// 位置按途经城市连线推算的大致位置；加油站以服务区加油站为主。
// 均为示意点位、仅供参考，不含精确桩号，出行请以实际道路标识与导航为准。
import Foundation
import CoreLocation
import SwiftUI

enum POIKind: String, CaseIterable, Identifiable {
    case exit = "出口"
    case service = "服务区"
    case gas = "加油站"
    var id: String { rawValue }
    var systemImage: String {
        switch self {
        case .exit: return "arrow.up.right.circle.fill"
        case .service: return "fork.knife.circle.fill"
        case .gas: return "fuelpump.circle.fill"
        }
    }
    var color: Color {
        switch self {
        case .exit: return .blue
        case .service: return .teal
        case .gas: return .orange
        }
    }
}

struct RoadPOI: Identifiable, Hashable {
    let roadCode: String
    let roadName: String
    let kind: POIKind
    let name: String
    let nearCity: String
    let latitude: Double
    let longitude: Double
    /// 沿线路顺序（自起点起的近似累计公里，仅用于排序展示）
    let orderKm: Int
    var id: String { "\(roadCode)-\(kind.rawValue)-\(name)-\(orderKm)" }
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

enum POIData {
    /// 全部高速沿线点位（出口 + 服务区 + 服务区加油站）
    static let all: [RoadPOI] = RoadData.expressways.flatMap { pois(for: $0) }

    private static let cacheLock = NSLock()
    private static var cache: [String: [RoadPOI]] = [:]
    private static var countsCache: [String: [POIKind: Int]] = [:]

    /// 后台预热全部点位（生成含吸附到实际走向，勿在主线程首帧做）
    static func prewarm() {
        _ = all
        _ = countsByKind
    }

    static func pois(for road: Road) -> [RoadPOI] {
        cacheLock.lock(); let hit = cache[road.code]; cacheLock.unlock()
        if let hit { return hit }
        let made = makePOIs(for: road)
        cacheLock.lock(); cache[road.code] = made; cacheLock.unlock()
        return made
    }

    /// 一条线路各类型点位数量（缓存，选中卡片重绘不再反复 filter）
    static func counts(for road: Road) -> [POIKind: Int] {
        cacheLock.lock(); let hit = countsCache[road.code]; cacheLock.unlock()
        if let hit { return hit }
        var counts: [POIKind: Int] = [:]
        for poi in pois(for: road) { counts[poi.kind, default: 0] += 1 }
        cacheLock.lock(); countsCache[road.code] = counts; cacheLock.unlock()
        return counts
    }

    private static func makePOIs(for road: Road) -> [RoadPOI] {
        guard road.type == .expressway else { return [] }
        var result: [RoadPOI] = []
        var seen = Set<String>()
        var cumulative = 0.0

        func add(_ poi: RoadPOI) {
            let key = "\(poi.kind.rawValue)-\(poi.name)"
            guard !seen.contains(key) else { return }
            seen.insert(key)
            // 点位吸附到实际走向线上（无几何数据时保持原位）
            let snapped = poi.kind == .gas ? poi.coordinate : GeometryData.snap(poi.coordinate, to: road)
            result.append(RoadPOI(roadCode: poi.roadCode, roadName: poi.roadName, kind: poi.kind,
                                  name: poi.name, nearCity: poi.nearCity,
                                  latitude: snapped.latitude, longitude: snapped.longitude,
                                  orderKm: poi.orderKm))
        }

        // 出口：沿线每个主要城市一个代表性出入口
        for (index, city) in road.cities.enumerated() {
            if index > 0 {
                cumulative += haversineKm(road.cities[index - 1].coordinate, city.coordinate)
            }
            add(RoadPOI(roadCode: road.code, roadName: road.name, kind: .exit,
                        name: "\(city.name)出口", nearCity: city.name,
                        latitude: city.latitude, longitude: city.longitude,
                        orderKm: Int(cumulative)))
        }

        // 服务区：相邻主要城市之间按距离布点（约每 90–150 公里一个代表性服务区）
        cumulative = 0
        var services: [RoadPOI] = []
        if road.cities.count >= 2 {
            for i in 0..<(road.cities.count - 1) {
                let a = road.cities[i]
                let b = road.cities[i + 1]
                let segKm = haversineKm(a.coordinate, b.coordinate)
                let count = segKm > 260 ? 2 : (segKm > 90 ? 1 : 0)
                for j in 0..<count {
                    let t = count == 1 ? 0.5 : (j == 0 ? 0.34 : 0.67)
                    let lat = a.latitude + (b.latitude - a.latitude) * t
                    let lon = a.longitude + (b.longitude - a.longitude) * t
                    let near = t < 0.5 ? a.name : b.name
                    let name = count == 1 ? "\(near)服务区" : "\(j == 0 ? a.name : b.name)服务区"
                    services.append(RoadPOI(roadCode: road.code, roadName: road.name, kind: .service,
                                            name: name, nearCity: near,
                                            latitude: lat, longitude: lon,
                                            orderKm: Int(cumulative + segKm * t)))
                }
                cumulative += segKm
            }
        } else if let city = road.cities.first {
            // 绕城等单城市线路：一个代表性服务区
            services.append(RoadPOI(roadCode: road.code, roadName: road.name, kind: .service,
                                    name: "\(city.name)服务区", nearCity: city.name,
                                    latitude: city.latitude + 0.05, longitude: city.longitude + 0.05,
                                    orderKm: 0))
        }
        for s in services { add(s) }

        // 加油站：服务区加油站（与服务区同址，标记略偏移避免重叠）
        for s in services {
            add(RoadPOI(roadCode: road.code, roadName: road.name, kind: .gas,
                        name: "\(s.name)加油站", nearCity: s.nearCity,
                        latitude: s.latitude + 0.018, longitude: s.longitude + 0.018,
                        orderKm: s.orderKm))
        }

        return result
    }

    static func pois(for road: Road, kind: POIKind) -> [RoadPOI] {
        pois(for: road).filter { $0.kind == kind }
    }

    private static let countsByKind: [POIKind: Int] = {
        var counts: [POIKind: Int] = [:]
        for poi in all { counts[poi.kind, default: 0] += 1 }
        return counts
    }()

    static func count(_ kind: POIKind) -> Int {
        countsByKind[kind] ?? 0
    }

    /// 点位搜索索引（小写文本只拼一次）
    private static let searchIndex: [(poi: RoadPOI, text: String)] =
        all.map { ($0, ($0.name + " " + $0.nearCity).lowercased()) }

    static func search(query: String, limit: Int = 20) -> [RoadPOI] {
        var result: [RoadPOI] = []
        for entry in searchIndex where entry.text.contains(query) {
            result.append(entry.poi)
            if result.count >= limit { break }
        }
        return result
    }

    /// 定位附近点位（按距离排序，平面近似足够排序与约数显示）
    static func nearby(from coord: CLLocationCoordinate2D, limit: Int = 8) -> [(poi: RoadPOI, km: Double)] {
        let kx = 111.32 * cos(coord.latitude * .pi / 180)
        return all.map { poi -> (RoadPOI, Double) in
            let dLat = (poi.latitude - coord.latitude) * 110.57
            let dLon = (poi.longitude - coord.longitude) * kx
            return (poi, hypot(dLat, dLon))
        }
        .sorted { $0.1 < $1.1 }
        .prefix(limit)
        .map { (poi: $0.0, km: $0.1) }
    }
}

func haversineKm(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    let r = 6371.0
    let dLat = (b.latitude - a.latitude) * .pi / 180
    let dLon = (b.longitude - a.longitude) * .pi / 180
    let la1 = a.latitude * .pi / 180
    let la2 = b.latitude * .pi / 180
    let h = sin(dLat / 2) * sin(dLat / 2) + cos(la1) * cos(la2) * sin(dLon / 2) * sin(dLon / 2)
    return 2 * r * asin(min(1, sqrt(h)))
}
