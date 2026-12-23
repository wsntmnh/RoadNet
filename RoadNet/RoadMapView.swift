// RoadMapView.swift — 公路网地图渲染（1.2.0）
// 路线按道路的样子显示：贴合实际路形的粗线 + 白色描边，线宽随缩放变化，
// 放大到街道级也清晰贴合底图道路；沿线显示编号牌（高速绿牌 / 国道红牌）。
// 按缩放分级取几何：全国总览用抽稀线，省级用中等精度，本地/街道级用实际几何，
// 只绘制当前视野内的线段，避免全量绘制卡顿。
import SwiftUI
import MapKit
import UIKit

/// 一次相机定位命令（选中公路 / 我的位置 / 导航路线框选）
struct CameraCommand: Equatable {
    let id = UUID()
    var centerLatitude: Double
    var centerLongitude: Double
    var latitudeDelta: Double
    var longitudeDelta: Double
    var region: MKCoordinateRegion {
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: centerLatitude, longitude: centerLongitude),
                           span: MKCoordinateSpan(latitudeDelta: latitudeDelta, longitudeDelta: longitudeDelta))
    }
    init(region: MKCoordinateRegion) {
        centerLatitude = region.center.latitude
        centerLongitude = region.center.longitude
        latitudeDelta = region.span.latitudeDelta
        longitudeDelta = region.span.longitudeDelta
    }
}

enum RoadUIColor {
    static let expressway = UIColor(red: 0.0, green: 0.58, blue: 0.27, alpha: 1)   // 高速绿
    static let national = UIColor(red: 0.83, green: 0.18, blue: 0.18, alpha: 1)    // 国道红
    static let selected = UIColor(red: 1.0, green: 0.55, blue: 0.0, alpha: 1)      // 选中橙
    static func of(_ road: Road) -> UIColor {
        road.type == .expressway ? expressway : national
    }
}

// MARK: - Overlays / Annotations

/// 一条公路的全部线段合并为一个 MultiPolyline overlay（全国总览也只有约 183 个 overlay）
final class RoadOverlay: MKMultiPolyline {
    var stroke: UIColor = .red
    var width: CGFloat = 3
    var alpha: CGFloat = 1
    convenience init(segments: [[CLLocationCoordinate2D]], stroke: UIColor, width: CGFloat, alpha: CGFloat) {
        self.init(segments.map { MKPolyline(coordinates: $0, count: $0.count) })
        self.stroke = stroke
        self.width = width
        self.alpha = alpha
    }
}

final class ShieldAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let code: String
    let isExpressway: Bool
    init(coordinate: CLLocationCoordinate2D, code: String, isExpressway: Bool) {
        self.coordinate = coordinate
        self.code = code
        self.isExpressway = isExpressway
    }
}

final class POIAnnotation: NSObject, MKAnnotation {
    let poi: RoadPOI
    var coordinate: CLLocationCoordinate2D { poi.coordinate }
    var title: String? { poi.name }
    var subtitle: String? { "\(poi.roadCode) \(poi.roadName) · \(poi.kind.rawValue)" }
    init(poi: RoadPOI) { self.poi = poi }
}

final class CityAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let name: String
    let badge: String?   // 起 / 终，途经点为 nil
    var title: String? { name }
    init(city: RoadCity, badge: String?) {
        self.coordinate = city.coordinate
        self.name = city.name
        self.badge = badge
    }
}

final class DestinationAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let name: String
    var title: String? { name }
    init(destination: NavDestination) {
        self.coordinate = destination.coordinate
        self.name = destination.name
    }
}

// MARK: - SwiftUI 包装

struct RoadMapView: UIViewRepresentable {
    var filter: RoadFilter
    var selectedID: String?
    var showExits: Bool
    var showServices: Bool
    var showGas: Bool
    var destination: NavDestination?
    var route: NavRouteInfo?
    var pickingDestination: Bool
    var following: Bool
    var cameraCommand: CameraCommand?
    var onPickDestination: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = true
        map.showsScale = true
        map.isRotateEnabled = true
        map.isPitchEnabled = false
        // 让指南针/比例尺避开顶部筛选条与底部卡片
        map.layoutMargins = UIEdgeInsets(top: 176, left: 8, bottom: 96, right: 8)
        map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 34.5, longitude: 106),
                                         span: MKCoordinateSpan(latitudeDelta: 28, longitudeDelta: 38)),
                      animated: false)
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        context.coordinator.mapView = map
        context.coordinator.rebuild(force: true)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if let command = cameraCommand, command.id != coordinator.lastCommandID {
            coordinator.lastCommandID = command.id
            if !following {
                map.setRegion(command.region, animated: true)
            }
        }
        if following, map.userTrackingMode != .followWithHeading {
            // 开始导航：先放大到街道级再跟随朝向
            if let user = map.userLocation.location {
                map.setRegion(MKCoordinateRegion(center: user.coordinate,
                                                 span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)),
                              animated: true)
            }
            map.setUserTrackingMode(.followWithHeading, animated: true)
        } else if !following, map.userTrackingMode == .followWithHeading {
            map.setUserTrackingMode(.none, animated: false)
        }
        coordinator.rebuildIfStateChanged()
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: RoadMapView
        weak var mapView: MKMapView?
        var lastCommandID: UUID?
        private var lastSignature = ""
        private var lastBuiltRegion: MKCoordinateRegion?
        private var refreshWork: DispatchWorkItem?

        init(parent: RoadMapView) { self.parent = parent }

        // MARK: 状态签名
        private var signature: String {
            [parent.filter.rawValue,
             parent.selectedID ?? "-",
             parent.showExits ? "1" : "0",
             parent.showServices ? "1" : "0",
             parent.showGas ? "1" : "0",
             parent.destination?.id ?? "-",
             parent.route.map { $0.id.uuidString } ?? "-",
             parent.following ? "F" : "-"]
                .joined(separator: "|")
        }

        func rebuildIfStateChanged() {
            if signature != lastSignature {
                rebuild(force: true)
            }
        }

        // MARK: 地图区域变化 -> 按需重绘（分级/视野过滤）
        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            scheduleRefresh()
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            scheduleRefresh()
        }

        private func scheduleRefresh() {
            refreshWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let map = self.mapView else { return }
                let region = map.region
                if let last = self.lastBuiltRegion {
                    let spanRatio = region.span.latitudeDelta / max(last.span.latitudeDelta, 0.0001)
                    let movedLat = abs(region.center.latitude - last.center.latitude)
                    let movedLon = abs(region.center.longitude - last.center.longitude)
                    let tierSame = Self.tier(span: region.span.latitudeDelta) == Self.tier(span: last.span.latitudeDelta)
                    // 区域变化不大就不重绘，避免缩放动画中反复构建
                    if tierSame, spanRatio > 0.62, spanRatio < 1.6,
                       movedLat < region.span.latitudeDelta * 0.4,
                       movedLon < region.span.longitudeDelta * 0.4 {
                        return
                    }
                }
                self.rebuild(force: false)
            }
            refreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
        }

        static func tier(span: Double) -> GeometryTier {
            if span > 7 { return .overview }
            if span > 1.2 { return .mid }
            return .detail
        }

        // MARK: 点选目的地
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard parent.pickingDestination, let map = mapView else { return }
            let point = gesture.location(in: map)
            let coordinate = map.convert(point, toCoordinateFrom: map)
            parent.onPickDestination(coordinate)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        // MARK: 构建 overlays + annotations
        func rebuild(force: Bool) {
            guard let map = mapView else { return }
            lastSignature = signature
            let region = map.region
            lastBuiltRegion = region
            let span = region.span.latitudeDelta
            let tier = Self.tier(span: span)

            let selectedRoad = parent.selectedID.flatMap { id in RoadData.all.first { $0.id == id } }
            let visibleRoads = RoadData.all.filter {
                parent.filter.includes($0) || $0.id == parent.selectedID
            }

            // 线宽随缩放：总览细线看清路网，街道级粗如路形
            let baseWidth: CGFloat
            switch tier {
            case .overview: baseWidth = 2.4
            case .mid: baseWidth = 4.0
            case .detail: baseWidth = min(12, max(5, 4.5 / CGFloat(sqrt(max(span, 0.004)))))
            }
            let casingExtra: CGFloat = tier == .overview ? 1.6 : 3.6

            var casings: [RoadOverlay] = []
            var fills: [RoadOverlay] = []
            var selectedCasings: [RoadOverlay] = []
            var selectedFills: [RoadOverlay] = []

            for road in visibleRoads {
                let isSelected = road.id == parent.selectedID
                var segments = GeometryData.segments(for: road, tier: tier)
                if tier != .overview {
                    segments = segments.filter { Self.intersects($0, region: region, expand: 0.65) }
                }
                // 视野内线段过多时降一级精度，保证流畅
                if segments.count > 2600, tier == .detail {
                    segments = GeometryData.segments(for: road, tier: .mid)
                        .filter { Self.intersects($0, region: region, expand: 0.65) }
                }
                let dimAlpha: CGFloat = (selectedRoad != nil && !isSelected) ? 0.22 : 0.96
                let width = isSelected ? baseWidth + 2.5 : baseWidth
                let drawable = segments.filter { $0.count >= 2 }
                guard !drawable.isEmpty else { continue }
                let casing = RoadOverlay(segments: drawable,
                                         stroke: .white,
                                         width: width + casingExtra + (isSelected ? 2 : 0),
                                         alpha: dimAlpha)
                let fill = RoadOverlay(segments: drawable,
                                       stroke: isSelected ? RoadUIColor.selected : RoadUIColor.of(road),
                                       width: width,
                                       alpha: dimAlpha)
                if isSelected {
                    selectedCasings.append(casing)
                    selectedFills.append(fill)
                } else {
                    casings.append(casing)
                    fills.append(fill)
                }
            }

            var overlays: [MKOverlay] = []
            overlays += casings
            overlays += fills
            overlays += selectedCasings
            overlays += selectedFills
            if let route = parent.route, route.coordinates.count >= 2 {
                let routeWidth: CGFloat = parent.following ? 9 : 6
                overlays.append(RoadOverlay(segments: [route.coordinates], stroke: .white, width: routeWidth + 3.5, alpha: 1))
                overlays.append(RoadOverlay(segments: [route.coordinates], stroke: .systemBlue, width: routeWidth, alpha: 1))
            }

            map.removeOverlays(map.overlays)
            map.addOverlays(overlays, level: .aboveRoads)

            // Annotations：编号牌 + 选中线路城市/POI + 目的地
            var annotations: [MKAnnotation] = []
            annotations += shieldAnnotations(roads: visibleRoads, selectedRoad: selectedRoad, region: region)
            if let road = selectedRoad {
                for (index, city) in road.cities.enumerated() {
                    let badge = index == 0 ? "起" : (index == road.cities.count - 1 ? "终" : nil)
                    annotations.append(CityAnnotation(city: city, badge: badge))
                }
                if road.type == .expressway {
                    for poi in POIData.pois(for: road) where poiVisible(poi) {
                        annotations.append(POIAnnotation(poi: poi))
                    }
                }
            }
            if let destination = parent.destination {
                annotations.append(DestinationAnnotation(destination: destination))
            }
            let old = map.annotations.filter { !($0 is MKUserLocation) }
            map.removeAnnotations(old)
            map.addAnnotations(annotations)
        }

        private func poiVisible(_ poi: RoadPOI) -> Bool {
            switch poi.kind {
            case .exit: return parent.showExits
            case .service: return parent.showServices
            case .gas: return parent.showGas
            }
        }

        static func intersects(_ segment: [CLLocationCoordinate2D],
                               region: MKCoordinateRegion, expand: Double) -> Bool {
            let latPad = region.span.latitudeDelta * expand
            let lonPad = region.span.longitudeDelta * expand
            let minLat = region.center.latitude - region.span.latitudeDelta / 2 - latPad
            let maxLat = region.center.latitude + region.span.latitudeDelta / 2 + latPad
            let minLon = region.center.longitude - region.span.longitudeDelta / 2 - lonPad
            let maxLon = region.center.longitude + region.span.longitudeDelta / 2 + lonPad
            // 线段包围盒与视野相交
            var sMinLat = Double.greatestFiniteMagnitude, sMaxLat = -Double.greatestFiniteMagnitude
            var sMinLon = Double.greatestFiniteMagnitude, sMaxLon = -Double.greatestFiniteMagnitude
            for c in segment {
                sMinLat = min(sMinLat, c.latitude); sMaxLat = max(sMaxLat, c.latitude)
                sMinLon = min(sMinLon, c.longitude); sMaxLon = max(sMaxLon, c.longitude)
            }
            return sMaxLat >= minLat && sMinLat <= maxLat && sMaxLon >= minLon && sMinLon <= maxLon
        }

        // MARK: 编号牌：沿线等距放置，网格去重防拥挤
        private func shieldAnnotations(roads: [Road], selectedRoad: Road?,
                                       region: MKCoordinateRegion) -> [ShieldAnnotation] {
            let span = region.span.latitudeDelta
            guard span <= 14 else { return [] }
            let tier = Self.tier(span: span)
            let spacing = span * 0.95
            let cell = span / 4.5
            var occupied = Set<String>()
            var result: [ShieldAnnotation] = []
            let cap = 56

            // 选中线路的编号牌优先，其余按筛选显示（选中时只显示选中线路编号牌）
            let shieldRoads: [Road]
            if let selectedRoad {
                shieldRoads = [selectedRoad]
            } else {
                shieldRoads = roads.filter { span <= 7 || $0.code.count <= 4 }
            }

            for road in shieldRoads {
                if result.count >= cap { break }
                let segments = GeometryData.segments(for: road, tier: tier)
                var sinceLast = spacing   // 进入视野的第一点就放一块牌
                for segment in segments {
                    if result.count >= cap { break }
                    var previous: CLLocationCoordinate2D?
                    for point in segment {
                        if let previous {
                            let dLat = point.latitude - previous.latitude
                            let dLon = (point.longitude - previous.longitude) * cos(point.latitude * .pi / 180)
                            sinceLast += hypot(dLat, dLon)
                        }
                        previous = point
                        let inside = abs(point.latitude - region.center.latitude) <= span / 2
                            && abs(point.longitude - region.center.longitude) <= region.span.longitudeDelta / 2
                        guard inside, sinceLast >= spacing else { continue }
                        let key = "\(Int(point.latitude / cell))-\(Int(point.longitude / cell))"
                        if occupied.contains(key) { continue }
                        occupied.insert(key)
                        sinceLast = 0
                        result.append(ShieldAnnotation(coordinate: point, code: road.code,
                                                       isExpressway: road.type == .expressway))
                        if result.count >= cap { break }
                    }
                }
            }
            return result
        }

        // MARK: MKMapViewDelegate
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let road = overlay as? RoadOverlay else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKMultiPolylineRenderer(overlay: road)
            renderer.strokeColor = road.stroke
            renderer.lineWidth = road.width
            renderer.lineCap = .round
            renderer.lineJoin = .round
            renderer.alpha = road.alpha
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }

            if let shield = annotation as? ShieldAnnotation {
                let id = "shield"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                    ?? MKAnnotationView(annotation: shield, reuseIdentifier: id)
                view.annotation = shield
                view.canShowCallout = false
                view.displayPriority = .required
                for sub in view.subviews { sub.removeFromSuperview() }
                let label = UILabel()
                label.text = shield.code
                label.font = .boldSystemFont(ofSize: 11)
                label.textColor = .white
                label.textAlignment = .center
                label.sizeToFit()
                let w = label.bounds.width + 10
                let h: CGFloat = 18
                label.frame = CGRect(x: 0, y: 0, width: w, height: h)
                let plate = UIView(frame: CGRect(x: 0, y: 0, width: w, height: h))
                plate.backgroundColor = shield.isExpressway ? RoadUIColor.expressway : RoadUIColor.national
                plate.layer.cornerRadius = 4
                plate.layer.borderWidth = 1.5
                plate.layer.borderColor = UIColor.white.cgColor
                plate.layer.shadowColor = UIColor.black.cgColor
                plate.layer.shadowOpacity = 0.35
                plate.layer.shadowRadius = 2
                plate.layer.shadowOffset = CGSize(width: 0, height: 1)
                plate.addSubview(label)
                view.addSubview(plate)
                view.frame = CGRect(x: 0, y: 0, width: w, height: h)
                view.centerOffset = .zero
                return view
            }

            if let poi = annotation as? POIAnnotation {
                let id = "poi"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: poi, reuseIdentifier: id)
                view.annotation = poi
                view.canShowCallout = true
                view.markerTintColor = UIColor(poi.poi.kind.color)
                view.glyphImage = UIImage(systemName: poi.poi.kind.systemImage)
                view.displayPriority = .defaultHigh
                return view
            }

            if let city = annotation as? CityAnnotation {
                let id = "city"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                    ?? MKAnnotationView(annotation: city, reuseIdentifier: id)
                view.annotation = city
                view.canShowCallout = true
                view.displayPriority = .defaultHigh
                for sub in view.subviews { sub.removeFromSuperview() }
                if let badge = city.badge {
                    let label = UILabel(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
                    label.text = badge
                    label.font = .boldSystemFont(ofSize: 11)
                    label.textColor = .white
                    label.textAlignment = .center
                    label.backgroundColor = badge == "起" ? .systemGreen : .systemRed
                    label.layer.cornerRadius = 11
                    label.layer.masksToBounds = true
                    label.layer.borderWidth = 2
                    label.layer.borderColor = UIColor.white.cgColor
                    view.addSubview(label)
                    view.frame = CGRect(x: 0, y: 0, width: 22, height: 22)
                } else {
                    let dot = UIView(frame: CGRect(x: 0, y: 0, width: 9, height: 9))
                    dot.backgroundColor = .white
                    dot.layer.cornerRadius = 4.5
                    dot.layer.borderWidth = 1.5
                    dot.layer.borderColor = UIColor.black.withAlphaComponent(0.55).cgColor
                    view.addSubview(dot)
                    view.frame = CGRect(x: 0, y: 0, width: 9, height: 9)
                }
                view.centerOffset = .zero
                return view
            }

            if let destination = annotation as? DestinationAnnotation {
                let id = "destination"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: destination, reuseIdentifier: id)
                view.annotation = destination
                view.canShowCallout = true
                view.markerTintColor = .systemPurple
                view.glyphImage = UIImage(systemName: "flag.checkered")
                view.displayPriority = .required
                return view
            }

            return nil
        }
    }
}
