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
    let coords = road.coordinates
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

    var selectedRoad: Road? {
        guard let selectedID else { return nil }
        return RoadData.all.first { $0.id == selectedID }
    }

    var body: some View {
        TabView(selection: $tab) {
            MapTab(location: location, selectedID: $selectedID)
                .tabItem { Label("地图", systemImage: "map") }
                .tag(0)
            SearchTab(location: location) { road in
                selectedID = road.id
                tab = 0
            }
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
    @State private var filter: RoadFilter = .all
    @State private var position: MapCameraPosition = .region(
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 34.5, longitude: 106),
                           span: MKCoordinateSpan(latitudeDelta: 28, longitudeDelta: 38)))
    @State private var showDetail = false
    @State private var pendingLocate = false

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
                Map(position: $position) {
                    // 未选中/其余线路（选中时淡化）
                    ForEach(visibleRoads.filter { $0.id != selectedID && $0.coordinates.count >= 2 }) { road in
                        MapPolyline(coordinates: road.coordinates)
                            .stroke(roadColor(road).opacity(selectedID == nil ? 0.75 : 0.13),
                                    lineWidth: selectedID == nil ? 2.5 : 1.5)
                    }
                    // 选中线路高亮
                    if let road = selectedRoad, road.coordinates.count >= 2 {
                        MapPolyline(coordinates: road.coordinates)
                            .stroke(Color.white, lineWidth: 8)
                        MapPolyline(coordinates: road.coordinates)
                            .stroke(roadColor(road), lineWidth: 5)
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
                    UserAnnotation()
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
                        Text("走向示意")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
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
                .padding(.bottom, selectedRoad == nil ? 24 : 150)
            }
            .navigationTitle(selectedRoad.map { "\($0.code) \($0.name)" } ?? "全国公路网")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if let road = selectedRoad {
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
            }
            .sheet(isPresented: $showDetail) {
                if let road = selectedRoad {
                    RoadDetailView(road: road)
                }
            }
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
            Text("\(road.startName) → \(road.endName) · 约 \(road.lengthKm) 公里 · 途经 \(road.cities.count) 个主要城市")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(road.cities.map(\.name).joined(separator: " → "))
                .font(.caption)
                .lineLimit(2)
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
                        }
                    }
                }
                Section {
                    Text("线路为主要途经城市连线示意，不是精确路形；里程为规划/公开资料约数，仅供参考，出行请以实际道路与导航为准。")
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
                Section("全国公路网 1.0.0") {
                    LabeledContent("高速公路", value: "\(RoadData.expressways.count) 条")
                    LabeledContent("普通国道", value: "\(RoadData.nationals.count) 条")
                    Text("地图显示全国高速公路（红色）与普通国道（橙色）走向，可缩放平移；查询里选中一条公路，地图自动定位并高亮全程，标注起止点与途经城市，其余线路淡化。")
                }
                Section("数据说明") {
                    Text("数据来源：国家高速公路网与普通国道网公开规划编号、线路名称与走向整理。坐标取主要途经城市经纬度，连线为走向示意，不是精确路形；里程为约数。仅供参考，不作导航依据。")
                        .font(.subheadline)
                    Text("实时路况、封路与收费信息不在本版范围。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("关于")
        }
    }
}
