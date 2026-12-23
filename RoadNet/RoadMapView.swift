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
        // 1.5.0：打开不加载全部道路几何，干净底图立即就绪；
        // 用户选高速/国道/全部或选中一条后才按需后台加载对应几何再绘制。
        context.coordinator.ready = true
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
        var ready = false
        var lastCommandID: UUID?
        private var lastSignature = ""
        private var lastBuiltRegion: MKCoordinateRegion?
        private var refreshWork: DispatchWorkItem?
        private var loadingSignature: String?
        // 编号牌/城市标记渲染成图片缓存复用，避免每次出队重建子视图与阴影
        private var shieldImages: [String: UIImage] = [:]
        private var badgeImages: [String: UIImage] = [:]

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
            guard ready else { return }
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

        private var lastScheduleAt = Date.distantPast
        private func scheduleRefresh() {
            guard ready else { return }
            // 平移/缩放动画中回调很密，节流到约 8 次/秒安排重绘
            let now = Date()
            if now.timeIntervalSince(lastScheduleAt) < 0.12, refreshWork != nil { return }
            lastScheduleAt = now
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
                    if tierSame, spanRatio > 0.55, spanRatio < 1.8,
                       movedLat < region.span.latitudeDelta * 0.55,
                       movedLon < region.span.longitudeDelta * 0.55 {
                        return
                    }
                }
                self.rebuild(force: false)
            }
            refreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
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

            let selectedRoad = parent.selectedID.flatMap { RoadData.byCode[$0] }
            let visibleRoads = RoadData.all.filter {
                parent.filter.includes($0) || $0.id == parent.selectedID
            }
            // 按需加载：要显示的道路几何还没解码时后台解码，好了再重绘，
            // 不在主线程同步解码全部（默认不显示时 visibleRoads 为空，零加载）。
            let unloaded = visibleRoads.filter { !GeometryData.isLoaded($0) }
            if !unloaded.isEmpty {
                if loadingSignature != signature {
                    loadingSignature = signature
                    let sig = signature
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        for road in unloaded {
                            _ = GeometryData.segments(for: road, tier: .overview)
                            _ = GeometryData.segments(for: road, tier: .mid)
                            _ = GeometryData.bounds(for: road)
                        }
                        DispatchQueue.main.async {
                            guard let self else { return }
                            if self.loadingSignature == sig { self.loadingSignature = nil }
                            self.rebuild(force: true)
                        }
                    }
                }
                return
            }

            // 线宽随缩放：总览细线看清路网，街道级粗如路形
            let baseWidth: CGFloat
            switch tier {
            case .overview: baseWidth = 2.4
            case .mid: baseWidth = 4.0
            case .detail: baseWidth = min(12, max(5, 4.5 / CGFloat(sqrt(max(span, 0.004)))))
            }
            let casingExtra: CGFloat = tier == .overview ? 1.6 : 3.6

            // 1.4.0 性能：同色同宽线段合并成单个 MultiPolyline。
            // 旧写法每条公路描边+填充各一个 overlay（全国约 370 个渲染器），
            // 现合并为描边 1 + 高速绿 1 + 国道红 1 + 选中 2，渲染器降到个位数。
            // 视野裁剪走包围盒缓存，不再逐点扫描全部几何。
            var casingSegments: [[CLLocationCoordinate2D]] = []
            var expresswaySegments: [[CLLocationCoordinate2D]] = []
            var nationalSegments: [[CLLocationCoordinate2D]] = []
            var selectedSegments: [[CLLocationCoordinate2D]] = []

            for road in visibleRoads {
                let isSelected = road.id == parent.selectedID
                var segments = GeometryData.segments(for: road, tier: tier, in: region, expand: 0.65)
                // 视野内线段过多时降一级精度，保证流畅
                if segments.count > 2600, tier == .detail {
                    segments = GeometryData.segments(for: road, tier: .mid, in: region, expand: 0.65)
                }
                for segment in segments where segment.count >= 2 {
                    if isSelected {
                        selectedSegments.append(segment)
                    } else if road.type == .expressway {
                        expresswaySegments.append(segment)
                    } else {
                        nationalSegments.append(segment)
                    }
                }
            }
            casingSegments = expresswaySegments + nationalSegments

            let dimAlpha: CGFloat = selectedRoad != nil ? 0.22 : 0.96
            var overlays: [MKOverlay] = []
            if !casingSegments.isEmpty {
                overlays.append(RoadOverlay(segments: casingSegments, stroke: .white,
                                            width: baseWidth + casingExtra, alpha: dimAlpha))
            }
            if !expresswaySegments.isEmpty {
                overlays.append(RoadOverlay(segments: expresswaySegments, stroke: RoadUIColor.expressway,
                                            width: baseWidth, alpha: dimAlpha))
            }
            if !nationalSegments.isEmpty {
                overlays.append(RoadOverlay(segments: nationalSegments, stroke: RoadUIColor.national,
                                            width: baseWidth, alpha: dimAlpha))
            }
            if !selectedSegments.isEmpty {
                overlays.append(RoadOverlay(segments: selectedSegments, stroke: .white,
                                            width: baseWidth + 2.5 + casingExtra + 2, alpha: 0.96))
                overlays.append(RoadOverlay(segments: selectedSegments, stroke: RoadUIColor.selected,
                                            width: baseWidth + 2.5, alpha: 0.96))
            }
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

        // MARK: 编号牌：沿线等距放置，网格去重防拥挤
        private func shieldAnnotations(roads: [Road], selectedRoad: Road?,
                                       region: MKCoordinateRegion) -> [ShieldAnnotation] {
            let span = region.span.latitudeDelta
            guard span <= 14 else { return [] }
            // 编号牌位置用省级精度几何扫描即可（街道级全量几何点太多）
            let tier: GeometryTier = span > 7 ? .overview : .mid
            let spacing = span * 0.95
            let cell = span / 4.5
            var occupied = Set<String>()
            var result: [ShieldAnnotation] = []
            let cap = 48

            // 选中线路的编号牌优先，其余按筛选显示（选中时只显示选中线路编号牌）
            let shieldRoads: [Road]
            if let selectedRoad {
                shieldRoads = [selectedRoad]
            } else {
                shieldRoads = roads.filter { span <= 7 || $0.code.count <= 4 }
            }

            for road in shieldRoads {
                if result.count >= cap { break }
                if let bounds = GeometryData.bounds(for: road),
                   !bounds.intersects(region: region, expand: 0.1) { continue }
                let segments = GeometryData.segments(for: road, tier: tier, in: region, expand: 0.1)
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
                view.image = shieldImage(code: shield.code, isExpressway: shield.isExpressway)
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
                view.image = badgeImage(badge: city.badge)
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
        private func shieldImage(code: String, isExpressway: Bool) -> UIImage {
            let key = code + (isExpressway ? "-e" : "-n")
            if let hit = shieldImages[key] { return hit }
            let label = UILabel()
            label.text = code
            label.font = .boldSystemFont(ofSize: 11)
            label.textColor = .white
            label.textAlignment = .center
            label.sizeToFit()
            let size = CGSize(width: label.bounds.width + 10, height: 18)
            let renderer = UIGraphicsImageRenderer(size: size)
            let image = renderer.image { _ in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 4)
                (isExpressway ? RoadUIColor.expressway : RoadUIColor.national).setFill()
                path.fill()
                UIColor.white.setStroke()
                path.lineWidth = 1.5
                path.stroke()
                label.frame = CGRect(origin: .zero, size: size)
                label.drawText(in: label.frame)
            }
            shieldImages[key] = image
            return image
        }

        private func badgeImage(badge: String?) -> UIImage {
            let key = badge ?? "dot"
            if let hit = badgeImages[key] { return hit }
            let size = badge == nil ? CGSize(width: 9, height: 9) : CGSize(width: 22, height: 22)
            let renderer = UIGraphicsImageRenderer(size: size)
            let image = renderer.image { _ in
                let rect = CGRect(origin: .zero, size: size)
                if let badge {
                    let path = UIBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
                    (badge == "起" ? UIColor.systemGreen : UIColor.systemRed).setFill()
                    path.fill()
                    UIColor.white.setStroke()
                    path.lineWidth = 2
                    path.stroke()
                    let text = badge as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.boldSystemFont(ofSize: 11),
                        .foregroundColor: UIColor.white
                    ]
                    let textSize = text.size(withAttributes: attrs)
                    text.draw(at: CGPoint(x: (size.width - textSize.width) / 2,
                                          y: (size.height - textSize.height) / 2),
                              withAttributes: attrs)
                } else {
                    let path = UIBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                    UIColor.white.setFill()
                    path.fill()
                    UIColor.black.withAlphaComponent(0.55).setStroke()
                    path.lineWidth = 1.5
                    path.stroke()
                }
            }
            badgeImages[key] = image
            return image
        }

    }
}
