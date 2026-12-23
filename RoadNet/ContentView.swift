// ContentView.swift — 全国公路网：地图 / 查询 / 关于
// 选中一条公路：地图自动定位全程、高亮线路、起止点与途经城市标注，其余线路淡化。
import SwiftUI
import MapKit
import CoreLocation

enum RoadFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case expressway = "高速"
    case national = "国道"
    var id: String { rawValue }
    func includes(_ road: Road) -> Bool {
        switch self {
        case .all: return true
        case .expressway: return road.type == .expressway
        case .national: return road.type == .national
        }
    }
}

func roadColor(_ road: Road) -> Color {
    road.type == .expressway ? .red : .orange
}

/// 框住整条线路的地图区域
func regionFitting(_ road: Road) -> MKCoordinateRegion {
    let coords = road.displaySegments.flatMap { $0 }
    guard let first = coords.first else {
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35, longitude: 105),
                                  span: MKCoordinateSpan(latitudeDelta: 30, longitudeDelta: 40))
    }
    var minLat = first.latitude, maxLat = first.latitude
    var minLon = first.longitude, maxLon = first.longitude
    for c in coords {
        minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
        minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
    }
    let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2,
                                        longitude: (minLon + maxLon) / 2)
    let span = MKCoordinateSpan(latitudeDelta: max(1.2, (maxLat - minLat) * 1.25),
                                longitudeDelta: max(1.2, (maxLon - minLon) * 1.25))
    return MKCoordinateRegion(center: center, span: span)
}

struct ContentView: View {
    @StateObject private var location = LocationManager()
    @State private var tab = 0
    @State private var selectedID: String?
    @State private var destination: NavDestination?

    var selectedRoad: Road? {
        guard let selectedID else { return nil }
        return RoadData.all.first { $0.id == selectedID }
    }

    var body: some View {
        TabView(selection: $tab) {
            MapTab(location: location, selectedID: $selectedID, destination: $destination)
                .tabItem { Label("地图", systemImage: "map") }
                .tag(0)
            SearchTab(location: location, onSelect: { road in
                selectedID = road.id
                tab = 0
            }, onNavigate: { dest in
                destination = dest
                tab = 0
            })
            .tabItem { Label("查询", systemImage: "magnifyingglass") }
            .tag(1)
            AboutTab()
                .tabItem { Label("关于", systemImage: "info.circle") }
                .tag(2)
        }
        .onAppear { location.request() }
    }
}

// MARK: - 地图

struct MapTab: View {
    @ObservedObject var location: LocationManager
    @Binding var selectedID: String?
    @Binding var destination: NavDestination?
    @State private var filter: RoadFilter = .all
    @State private var position: MapCameraPosition = .region(
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 34.5, longitude: 106),
                           span: MKCoordinateSpan(latitudeDelta: 28, longitudeDelta: 38)))
    @State private var showDetail = false
    @State private var pendingLocate = false
    @State private var showExits = true
    @State private var showServices = true
    @State private var showGas = true
    @State private var route: NavRouteInfo?
    @State private var planning = false
    @State private var navError: String?
    @State private var following = false
    @State private var pickingDestination = false
    @State private var showSteps = false

    var selectedRoad: Road? {
        guard let selectedID else { return nil }
        return RoadData.all.first { $0.id == selectedID }
    }

    var visibleRoads: [Road] {
        RoadData.all.filter { filter.includes($0) || $0.id == selectedID }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                MapReader { proxy in
                Map(position: $position) {
                    // 未选中/其余线路（选中时淡化）
                    ForEach(visibleRoads.filter { $0.id != selectedID }) { road in
                        ForEach(Array(road.overviewSegments.enumerated()), id: \.offset) { _, segment in
                            MapPolyline(coordinates: segment)
                                .stroke(roadColor(road).opacity(selectedID == nil ? 0.75 : 0.13),
                                        lineWidth: selectedID == nil ? 2.5 : 1.5)
                        }
                    }
                    // 选中线路高亮
                    if let road = selectedRoad, !road.displaySegments.isEmpty {
                        ForEach(Array(road.displaySegments.enumerated()), id: \.offset) { _, segment in
                            MapPolyline(coordinates: segment)
                                .stroke(Color.white, lineWidth: 8)
                        }
                        ForEach(Array(road.displaySegments.enumerated()), id: \.offset) { _, segment in
                            MapPolyline(coordinates: segment)
                                .stroke(roadColor(road), lineWidth: 5)
                        }
                        // 途经城市标注
                        ForEach(Array(road.cities.enumerated()), id: \.offset) { index, city in
                            Annotation(city.name, coordinate: city.coordinate) {
                                cityMarker(index: index, count: road.cities.count)
                            }
                        }
                    } else if let road = selectedRoad, let city = road.cities.first {
                        Annotation(city.name, coordinate: city.coordinate) {
                            cityMarker(index: 0, count: 1)
                        }
                    }
                    // 选中高速沿线出口 / 服务区 / 加油站（图层可开关）
                    if let road = selectedRoad, road.type == .expressway {
                        ForEach(visiblePOIs(road)) { poi in
                            Marker(poi.name, systemImage: poi.kind.systemImage, coordinate: poi.coordinate)
                                .tint(poi.kind.color)
                        }
                    }
                    if let route {
                        MapPolyline(coordinates: route.coordinates)
                            .stroke(Color.blue, lineWidth: 6)
                    }
                    if let destination {
                        Marker(destination.name, systemImage: "flag.checkered", coordinate: destination.coordinate)
                            .tint(.purple)
                    }
                    UserAnnotation()
                }
                .onTapGesture { point in
                    guard pickingDestination,
                          let coord = proxy.convert(point, from: .local) else { return }
                    pickingDestination = false
                    destination = NavDestination(name: "地图选点",
                                                 latitude: coord.latitude,
                                                 longitude: coord.longitude)
                }
                }
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                    MapScaleView()
                }
                .ignoresSafeArea(edges: .bottom)

                VStack(spacing: 8) {
                    Picker("类型", selection: $filter) {
                        ForEach(RoadFilter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

                    HStack(spacing: 14) {
                        legend(color: .red, text: "高速公路 \(RoadData.expressways.count) 条")
                        legend(color: .orange, text: "普通国道 \(RoadData.nationals.count) 条")
                        Spacer()
                        Text("实际走向")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))

                    if selectedRoad?.type == .expressway {
                        HStack(spacing: 8) {
                            layerChip(kind: .exit, isOn: $showExits)
                            layerChip(kind: .service, isOn: $showServices)
                            layerChip(kind: .gas, isOn: $showGas)
                            Spacer()
                        }
                    }
                    HStack(spacing: 8) {
                        Button {
                            pickingDestination.toggle()
                        } label: {
                            Label(pickingDestination ? "点地图选目的地…" : "选目的地导航",
                                  systemImage: "flag.checkered")
                                .font(.caption.bold())
                                .foregroundStyle(pickingDestination ? Color.white : Color.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(pickingDestination ? Color.purple : Color.gray.opacity(0.25), in: Capsule())
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                // 我的位置：回到当前位置
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            locateMe()
                        } label: {
                            Label("我的位置", systemImage: "location.fill")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(.regularMaterial, in: Capsule())
                                .shadow(radius: 3)
                        }
                    }
                }
                .padding(.trailing, 12)
                .padding(.bottom, destination != nil ? 190 : (selectedRoad == nil ? 24 : 150))
            }
            .navigationTitle(selectedRoad.map { "\($0.code) \($0.name)" } ?? "全国公路网")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if let destination {
                    navCard(destination)
                } else if let road = selectedRoad {
                    selectedCard(road)
                }
            }
            .onChange(of: selectedID) { _, _ in
                if let road = selectedRoad {
                    withAnimation(.easeInOut(duration: 0.8)) {
                        position = .region(regionFitting(road))
                    }
                }
            }
            .onChange(of: location.coordinate?.latitude) { _, _ in
                if pendingLocate, let coord = location.coordinate {
                    pendingLocate = false
                    centerOn(coord)
                }
                if destination != nil, route == nil, !planning, location.coordinate != nil {
                    planRoute()
                }
            }
            .onChange(of: destination?.id) { _, _ in
                route = nil
                navError = nil
                following = false
                if destination != nil {
                    location.request()
                    planRoute()
                }
            }
            .sheet(isPresented: $showDetail) {
                if let road = selectedRoad {
                    RoadDetailView(road: road) { dest in
                        showDetail = false
                        destination = dest
                    }
                }
            }
            .sheet(isPresented: $showSteps) {
                if let route, let destination {
                    NavigationStack {
                        List {
                            Section("路线") {
                                LabeledContent("目的地", value: destination.name)
                                LabeledContent("距离", value: String(format: "约 %.0f 公里", route.distanceKm))
                                LabeledContent("预计", value: "\(route.etaMinutes) 分钟")
                                if !route.routeName.isEmpty {
                                    LabeledContent("途经", value: route.routeName)
                                }
                                ForEach(route.notices, id: \.self) { Text($0).font(.caption) }
                            }
                            Section("分段指引") {
                                ForEach(Array(route.steps.enumerated()), id: \.offset) { _, step in
                                    Text(step)
                                }
                            }
                        }
                        .navigationTitle("导航路线")
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
            }
        }
    }

    private func planRoute() {
        guard let destination else { return }
        guard let coord = location.coordinate else {
            navError = "等待定位…定位成功后自动规划"
            return
        }
        planning = true
        navError = nil
        Task {
            do {
                let info = try await NavPlanner.plan(from: coord, to: destination)
                await MainActor.run {
                    route = info
                    planning = false
                    // 框住整条路线
                    let coords = info.coordinates
                    if let first = coords.first {
                        var minLat = first.latitude, maxLat = first.latitude
                        var minLon = first.longitude, maxLon = first.longitude
                        for c in coords {
                            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
                            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
                        }
                        withAnimation(.easeInOut(duration: 0.8)) {
                            position = .region(MKCoordinateRegion(
                                center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2,
                                                               longitude: (minLon + maxLon) / 2),
                                span: MKCoordinateSpan(latitudeDelta: max(0.3, (maxLat - minLat) * 1.3),
                                                       longitudeDelta: max(0.3, (maxLon - minLon) * 1.3))))
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    planning = false
                    navError = "路线规划失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func navCard(_ destination: NavDestination) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "flag.checkered").foregroundStyle(.purple)
                Text(destination.name).font(.headline)
                Spacer()
                Button {
                    self.destination = nil
                    route = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
            }
            if planning {
                Text("正在规划驾车路线…").font(.subheadline).foregroundStyle(.secondary)
            } else if let route {
                Text("驾车约 \(Int(route.distanceKm.rounded())) 公里 · 预计 \(route.etaMinutes) 分钟\(route.routeName.isEmpty ? "" : " · 途经 \(route.routeName)")")
                    .font(.subheadline)
                if following, let coord = location.coordinate {
                    Text("距目的地直线约 \(Int(haversineKm(coord, destination.coordinate).rounded())) 公里（应用内跟随定位，无语音播报）")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let navError {
                Text(navError).font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("开始导航") {
                    NavPlanner.openInSystemMaps(destination: destination)
                }
                .font(.subheadline.bold())
                Button(following ? "停止跟随" : "跟随定位") {
                    following.toggle()
                    if following {
                        position = .userLocation(followsHeading: true, fallback: .automatic)
                    }
                }
                .font(.subheadline.bold())
                if route != nil {
                    Button("路线指引") { showSteps = true }
                        .font(.subheadline.bold())
                }
                if route == nil && !planning {
                    Button("规划路线") { planRoute() }
                        .font(.subheadline.bold())
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func visiblePOIs(_ road: Road) -> [RoadPOI] {
        POIData.pois(for: road).filter { poi in
            switch poi.kind {
            case .exit: return showExits
            case .service: return showServices
            case .gas: return showGas
            }
        }
    }

    private func layerChip(kind: POIKind, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Label(kind.rawValue, systemImage: kind.systemImage)
                .font(.caption.bold())
                .foregroundStyle(isOn.wrappedValue ? Color.white : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isOn.wrappedValue ? kind.color : Color.gray.opacity(0.25), in: Capsule())
        }
    }

    private func locateMe() {
        location.request()
        if let coord = location.coordinate {
            centerOn(coord)
        } else {
            pendingLocate = true
        }
    }

    private func centerOn(_ coord: CLLocationCoordinate2D) {
        withAnimation(.easeInOut(duration: 0.8)) {
            position = .region(MKCoordinateRegion(
                center: coord,
                span: MKCoordinateSpan(latitudeDelta: 1.6, longitudeDelta: 1.6)))
        }
    }

    @ViewBuilder
    private func cityMarker(index: Int, count: Int) -> some View {
        if index == 0 {
            markerBadge(text: "起", color: .green)
        } else if index == count - 1 {
            markerBadge(text: "终", color: .red)
        } else {
            Circle()
                .fill(Color.white)
                .frame(width: 9, height: 9)
                .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1.5))
        }
    }

    private func markerBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(color, in: Circle())
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .shadow(radius: 2)
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 18, height: 4)
            Text(text).font(.caption)
        }
    }

    private func selectedCard(_ road: Road) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(road.code)
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(roadColor(road), in: RoundedRectangle(cornerRadius: 6))
                Text(road.name).font(.headline)
                Text(road.type.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    selectedID = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            Text("\(road.startName) → \(road.endName) · 约 \(road.lengthKm) 公里 · 途经 \(road.cities.count) 个主要城市\(road.hasActualGeometry ? " · 实际走向" : " · 连线示意")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(road.cities.map(\.name).joined(separator: " → "))
                .font(.caption)
                .lineLimit(2)
            if road.type == .expressway {
                let pois = POIData.pois(for: road)
                Text("沿线：出口 \(pois.filter { $0.kind == .exit }.count) · 服务区 \(pois.filter { $0.kind == .service }.count) · 加油站 \(pois.filter { $0.kind == .gas }.count)（示意点位）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("查看详情") { showDetail = true }
                .font(.subheadline.bold())
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

// MARK: - 查询

struct SearchTab: View {
    @ObservedObject var location: LocationManager
    var onSelect: (Road) -> Void
    var onNavigate: (NavDestination) -> Void
    @State private var query = ""
    @State private var filter: RoadFilter = .all

    var results: [Road] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return RoadData.all.filter { road in
            guard filter.includes(road) else { return false }
            if q.isEmpty { return true }
            return road.searchText.contains(q)
        }
    }

    var nearby: [Road] {
        guard let coord = location.coordinate, query.isEmpty else { return [] }
        return RoadData.all
            .map { ($0, distanceKm(from: coord, to: $0)) }
            .sorted { $0.1 < $1.1 }
            .prefix(5)
            .map(\.0)
    }

    var nearbyPOIs: [(poi: RoadPOI, km: Double)] {
        guard let coord = location.coordinate, query.isEmpty else { return [] }
        return POIData.nearby(from: coord, limit: 8)
    }

    var body: some View {
        NavigationStack {
            List {
                if !nearby.isEmpty {
                    Section("附近公路") {
                        ForEach(nearby) { road in
                            roadRow(road, subtitle: nearbySubtitle(road))
                        }
                    }
                }
                if !nearbyPOIs.isEmpty {
                    Section("附近出口 / 服务区 / 加油站") {
                        ForEach(nearbyPOIs, id: \.poi.id) { item in
                            Button {
                                if let road = RoadData.all.first(where: { $0.code == item.poi.roadCode }) {
                                    onSelect(road)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.poi.kind.systemImage)
                                        .foregroundStyle(item.poi.kind.color)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.poi.name)
                                            .foregroundStyle(.primary)
                                        Text("\(item.poi.roadCode) \(item.poi.roadName) · \(item.poi.kind.rawValue) · 距您约 \(Int(item.km.rounded())) 公里")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "map")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("导航") {
                                    onNavigate(NavDestination(name: item.poi.name,
                                                              latitude: item.poi.latitude,
                                                              longitude: item.poi.longitude))
                                }
                                .tint(.purple)
                            }
                        }
                    }
                }
                ForEach([RoadType.expressway, RoadType.national], id: \.self) { type in
                    let rows = results.filter { $0.type == type }
                    if !rows.isEmpty {
                        Section("\(type.rawValue)（\(rows.count) 条）") {
                            ForEach(rows) { road in
                                roadRow(road, subtitle: nil)
                            }
                        }
                    }
                }
                if results.isEmpty {
                    Section {
                        Text("没有找到匹配的公路，换个编号、名称或城市试试。")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("公路查询")
            .searchable(text: $query, prompt: "编号 / 名称 / 城市，如 G2、京沪、郑州")
            .safeAreaInset(edge: .top) {
                Picker("类型", selection: $filter) {
                    ForEach(RoadFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
    }

    private func nearbySubtitle(_ road: Road) -> String? {
        guard let coord = location.coordinate else { return nil }
        let d = distanceKm(from: coord, to: road)
        return String(format: "距您约 %.0f 公里", d)
    }

    private func roadRow(_ road: Road, subtitle: String?) -> some View {
        Button {
            onSelect(road)
        } label: {
            HStack(spacing: 10) {
                Text(road.code)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .frame(minWidth: 52)
                    .padding(.vertical, 4)
                    .background(roadColor(road), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(road.name)
                        .foregroundStyle(.primary)
                    Text(subtitle ?? "\(road.startName) → \(road.endName) · 约 \(road.lengthKm) 公里")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "map")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 详情

struct RoadDetailView: View {
    let road: Road
    var onNavigate: (NavDestination) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("线路信息") {
                    LabeledContent("编号", value: road.code)
                    LabeledContent("名称", value: road.name)
                    LabeledContent("类型", value: road.type == .expressway ? "国家高速公路" : "普通国道")
                    LabeledContent("起点", value: road.startName)
                    LabeledContent("终点", value: road.endName)
                    LabeledContent("里程", value: "约 \(road.lengthKm) 公里")
                }
                Section("途经主要城市（\(road.cities.count)）") {
                    ForEach(Array(road.cities.enumerated()), id: \.offset) { index, city in
                        HStack(spacing: 10) {
                            Text(index == 0 ? "起" : (index == road.cities.count - 1 ? "终" : "\(index + 1)"))
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(index == 0 ? Color.green : (index == road.cities.count - 1 ? Color.red : Color.gray),
                                            in: Circle())
                            Text(city.name)
                            Spacer()
                            Button("导航") {
                                onNavigate(NavDestination(name: city.name,
                                                          latitude: city.latitude,
                                                          longitude: city.longitude))
                            }
                            .font(.caption.bold())
                        }
                    }
                }
                if road.type == .expressway {
                    ForEach(POIKind.allCases) { kind in
                        let items = POIData.pois(for: road, kind: kind)
                        if !items.isEmpty {
                            Section("沿线\(kind.rawValue)（\(items.count)）") {
                                ForEach(items) { poi in
                                    HStack(spacing: 10) {
                                        Image(systemName: kind.systemImage)
                                            .foregroundStyle(kind.color)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(poi.name)
                                            Text("附近城市：\(poi.nearCity)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("导航") {
                                            onNavigate(NavDestination(name: poi.name,
                                                                      latitude: poi.latitude,
                                                                      longitude: poi.longitude))
                                        }
                                        .font(.caption.bold())
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    Text("出口按沿线主要城市整理，服务区为代表性服务区、位置按连线推算，加油站以服务区加油站为主，均为示意点位、无精确桩号。线路为主要途经城市连线示意，不是精确路形；里程为规划/公开资料约数，仅供参考，出行请以实际道路与导航为准。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("\(road.code) \(road.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 关于

struct AboutTab: View {
    var body: some View {
        NavigationStack {
            List {
                Section("全国公路网 1.1.0") {
                    LabeledContent("高速公路", value: "\(RoadData.expressways.count) 条")
                    LabeledContent("普通国道", value: "\(RoadData.nationals.count) 条")
                    LabeledContent("高速出口", value: "\(POIData.count(.exit)) 个")
                    LabeledContent("服务区", value: "\(POIData.count(.service)) 个")
                    LabeledContent("加油站", value: "\(POIData.count(.gas)) 个")
                    Text("地图显示全国高速公路（红色）与普通国道（橙色）走向，可缩放平移；查询里选中一条公路，地图自动定位并高亮全程，标注起止点与途经城市，其余线路淡化；选中高速公路还显示沿线出口、服务区、加油站，图层可分别开关。查询页定位后列附近公路与附近出口/服务区/加油站。")
                }
                Section("数据说明") {
                    Text("数据来源：国家高速公路网与普通国道网公开规划编号、线路名称与走向整理。线路走向取 OpenStreetMap 实际几何抽稀（覆盖 \(GeometryData.coveredCount) 条），无数据线路回退城市连线示意；里程为约数。出口按沿线主要城市整理，服务区为代表性服务区、位置按连线推算，加油站以服务区加油站为主，均为示意点位、无精确桩号。仅供参考，不作导航依据。")
                        .font(.subheadline)
                    Text("导航：选目的地（城市/出口/服务区/加油站/地图点选）后 MapKit 规划驾车路线，可跳系统地图导航或应用内跟随定位（无语音播报）。实时路况、封路与收费信息不在本版范围。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("关于")
        }
    }
}
