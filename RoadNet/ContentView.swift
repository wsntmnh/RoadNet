// ContentView.swift — 全国公路网：地图 / 查询 / 关于
// 选中一条公路：地图自动定位全程、高亮线路、起止点与途经城市标注，其余线路淡化。
import SwiftUI
import MapKit
import CoreLocation

enum RoadFilter: String, CaseIterable, Identifiable {
    // 1.5.0：打开软件默认不显示、不加载全部道路，选了才显示/加载
    case none = "不显示"
    case expressway = "高速"
    case national = "国道"
    case all = "全部"
    var id: String { rawValue }
    func includes(_ road: Road) -> Bool {
        switch self {
        case .none: return false
        case .all: return true
        case .expressway: return road.type == .expressway
        case .national: return road.type == .national
        }
    }
}

func roadColor(_ road: Road) -> Color {
    // 与地图编号牌一致：高速绿、国道红
    road.type == .expressway ? Color(red: 0, green: 0.58, blue: 0.27) : Color(red: 0.83, green: 0.18, blue: 0.18)
}

/// 框住整条线路的地图区域
func regionFitting(_ road: Road) -> MKCoordinateRegion {
    guard let b = GeometryData.bounds(for: road) else {
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35, longitude: 105),
                                  span: MKCoordinateSpan(latitudeDelta: 30, longitudeDelta: 40))
    }
    let center = CLLocationCoordinate2D(latitude: (b.minLat + b.maxLat) / 2,
                                        longitude: (b.minLon + b.maxLon) / 2)
    let span = MKCoordinateSpan(latitudeDelta: max(1.2, (b.maxLat - b.minLat) * 1.25),
                                longitudeDelta: max(1.2, (b.maxLon - b.minLon) * 1.25))
    return MKCoordinateRegion(center: center, span: span)
}

struct ContentView: View {
    @StateObject private var location = LocationManager()
    @State private var tab = 0
    @State private var selectedID: String?
    @State private var destination: NavDestination?

    var selectedRoad: Road? {
        guard let selectedID else { return nil }
        return RoadData.byCode[selectedID]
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
        .onAppear {
            // 1.5.0：打开不预热/不加载全部道路几何与点位，选了显示或选中一条才按需加载
            location.request()
        }
    }
}

// MARK: - 地图

struct MapTab: View {
    @ObservedObject var location: LocationManager
    @Binding var selectedID: String?
    @Binding var destination: NavDestination?
    @State private var filter: RoadFilter = .none
    @State private var cameraCommand: CameraCommand?
    @State private var showDetail = false
    @State private var pendingLocate = false
    @State private var showExits = true
    @State private var showServices = true
    @State private var showGas = true
    @State private var routes: [NavRouteInfo] = []
    @State private var selectedRouteIndex = 0
    @State private var planning = false
    @State private var navError: String?
    @State private var following = false
    @State private var pickingDestination = false
    @State private var showSteps = false
    @State private var showNavSearch = false
    @State private var lastReplanAt = Date.distantPast
    @State private var replannedNotice = false
    // 导航进度只在定位更新时算一次存状态，横幅与卡片共用，不在 body 里重复算
    @State private var progress: NavProgress?
    @State private var externalApps: [(name: String, url: URL)] = []

    var route: NavRouteInfo? {
        routes.indices.contains(selectedRouteIndex) ? routes[selectedRouteIndex] : routes.first
    }

    var selectedRoad: Road? {
        guard let selectedID else { return nil }
        return RoadData.byCode[selectedID]
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                RoadMapView(filter: filter,
                            selectedID: selectedID,
                            showExits: showExits,
                            showServices: showServices,
                            showGas: showGas,
                            destination: destination,
                            route: route,
                            pickingDestination: pickingDestination,
                            following: following,
                            cameraCommand: cameraCommand) { coord in
                    pickingDestination = false
                    destination = NavDestination(name: "地图选点",
                                                 latitude: coord.latitude,
                                                 longitude: coord.longitude)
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
                        if filter == .none, selectedRoad == nil {
                            Text("道路未显示，选高速 / 国道 / 全部显示，或在查询里选一条")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if filter == .none, let road = selectedRoad {
                            Text("只显示选中公路：\(road.code) \(road.name)")
                                .font(.caption)
                        } else {
                            legend(color: Color(red: 0, green: 0.58, blue: 0.27), text: "高速公路 \(RoadData.expressways.count) 条")
                            legend(color: Color(red: 0.83, green: 0.18, blue: 0.18), text: "普通国道 \(RoadData.nationals.count) 条")
                            Spacer()
                            Text("路形+编号牌")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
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
                    HStack(spacing: 10) {
                        Button {
                            showNavSearch = true
                        } label: {
                            Label("导航", systemImage: "location.north.line.fill")
                                .font(.headline.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 12)
                                .background(Color.blue, in: Capsule())
                                .shadow(radius: 4)
                        }
                        Button {
                            pickingDestination.toggle()
                        } label: {
                            Label(pickingDestination ? "点地图选目的地…" : "地图点选",
                                  systemImage: "flag.checkered")
                                .font(.subheadline.bold())
                                .foregroundStyle(pickingDestination ? Color.white : Color.primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .background(pickingDestination ? Color.purple : Color.gray.opacity(0.25), in: Capsule())
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                if following, let destination, let progress {
                    followingBanner(destination: destination, progress: progress)
                        .padding(.horizontal, 12)
                        .padding(.top, 196)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }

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
                    cameraCommand = CameraCommand(region: regionFitting(road))
                }
            }
            .onChange(of: location.coordinate?.latitude) { _, _ in
                if pendingLocate, let coord = location.coordinate {
                    pendingLocate = false
                    centerOn(coord)
                }
                if destination != nil, routes.isEmpty, !planning, location.coordinate != nil {
                    planRoute()
                }
                // 应用内导航进度（定位节流后约每 8 米算一次）+ 偏离自动重规划
                if following, let route, let coord = location.coordinate {
                    let current = NavPlanner.progress(route: route, current: coord)
                    progress = current
                    if !planning, Date().timeIntervalSince(lastReplanAt) > 60,
                       current.offRouteMeters > 400, !current.arrived {
                        lastReplanAt = Date()
                        replannedNotice = true
                        planRoute()
                    }
                }
            }
            .onChange(of: destination?.id) { _, _ in
                routes = []
                selectedRouteIndex = 0
                navError = nil
                following = false
                progress = nil
                externalApps = destination.map { NavPlanner.externalApps(destination: $0) } ?? []
                replannedNotice = false
                location.setNavigationMode(false)
                if destination != nil {
                    location.request()
                    planRoute()
                }
            }
            .sheet(isPresented: $showNavSearch) {
                DestinationSearchView(location: location,
                                      onPick: { dest in
                                          showNavSearch = false
                                          destination = dest
                                      },
                                      onPickOnMap: {
                                          showNavSearch = false
                                          pickingDestination = true
                                      })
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
                                    HStack {
                                        Text(step.instructions)
                                        Spacer()
                                        if step.distanceMeters >= 50 {
                                            Text(step.distanceMeters >= 1000
                                                 ? String(format: "%.1f 公里", step.distanceMeters / 1000)
                                                 : "\(Int(step.distanceMeters)) 米")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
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
                let infos = try await NavPlanner.plan(from: coord, to: destination)
                await MainActor.run {
                    routes = infos
                    selectedRouteIndex = 0
                    planning = false
                    if following, let info = infos.first, let coord = location.coordinate {
                        progress = NavPlanner.progress(route: info, current: coord)
                    }
                    if !following, let info = infos.first {
                        frameRoute(info)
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

    private func frameRoute(_ info: NavRouteInfo) {
        let coords = info.coordinates
        guard let first = coords.first else { return }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for c in coords {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        cameraCommand = CameraCommand(region: MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2,
                                           longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(0.3, (maxLat - minLat) * 1.3),
                                   longitudeDelta: max(0.3, (maxLon - minLon) * 1.3))))
    }

    private func startFollowing() {
        following = true
        location.request()
        location.setNavigationMode(true)
        if let route, let coord = location.coordinate {
            progress = NavPlanner.progress(route: route, current: coord)
        }
        if routes.isEmpty, !planning { planRoute() }
    }

    private func endNavigation() {
        following = false
        progress = nil
        location.setNavigationMode(false)
        destination = nil
        routes = []
        replannedNotice = false
    }

    /// 应用内导航顶部指引横幅：下一步 + 距离
    private func followingBanner(destination: NavDestination, progress: NavProgress) -> some View {
        HStack(spacing: 12) {
            Image(systemName: progress.arrived ? "flag.checkered" : "arrow.turn.up.right")
                .font(.title2.bold())
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                if progress.arrived {
                    Text("已到达目的地附近").font(.headline).foregroundStyle(.white)
                    Text(destination.name).font(.caption).foregroundStyle(.white.opacity(0.85))
                } else {
                    if let toNext = progress.distanceToNextMeters {
                        Text(toNext >= 1000
                             ? String(format: "%.1f 公里后", toNext / 1000)
                             : "\(Int(toNext)) 米后")
                            .font(.caption.bold())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Text(progress.nextInstruction ?? "沿路线行驶")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }
                if replannedNotice {
                    Text("已偏离路线，已重新规划").font(.caption2).foregroundStyle(.yellow)
                }
            }
            Spacer()
        }
        .padding(14)
        .background(Color.blue.opacity(0.92), in: RoundedRectangle(cornerRadius: 16))
        .shadow(radius: 4)
    }

    private func navCard(_ destination: NavDestination) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "flag.checkered").foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 1) {
                    Text(destination.name).font(.headline).lineLimit(1)
                    if !destination.subtitle.isEmpty {
                        Text(destination.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    endNavigation()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
            }
            if planning {
                Text(routes.isEmpty ? "正在规划驾车路线…" : "正在重新规划路线…")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if let route {
                if following, let progress {
                    let arrival = Date().addingTimeInterval(Double(progress.remainingMinutes) * 60)
                    Text(progress.arrived
                         ? "已到达目的地附近"
                         : String(format: "剩余 %.0f 公里 · 约 %d 分钟 · 预计 %@ 到达",
                                  progress.remainingKm, progress.remainingMinutes,
                                  arrival.formatted(date: .omitted, time: .shortened)))
                        .font(.subheadline.bold())
                    Text("应用内跟随导航（无语音播报/车道级引导）")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("驾车约 \(Int(route.distanceKm.rounded())) 公里 · 预计 \(route.etaMinutes) 分钟\(route.routeName.isEmpty ? "" : " · 途经 \(route.routeName)")")
                        .font(.subheadline)
                }
                if routes.count > 1, !following {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(routes.enumerated()), id: \.element.id) { index, option in
                                Button {
                                    selectedRouteIndex = index
                                    frameRoute(option)
                                    if following, let coord = location.coordinate {
                                        progress = NavPlanner.progress(route: option, current: coord)
                                    }
                                } label: {
                                    VStack(spacing: 1) {
                                        Text("路线\(index + 1)").font(.caption.bold())
                                        Text("\(Int(option.distanceKm.rounded())) 公里 · \(option.etaMinutes) 分钟")
                                            .font(.caption2)
                                        if !option.routeName.isEmpty {
                                            Text(option.routeName).font(.caption2).lineLimit(1)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(index == selectedRouteIndex ? Color.white : Color.primary)
                                    .background(index == selectedRouteIndex ? Color.blue : Color.gray.opacity(0.2),
                                                in: RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }
                    }
                }
            } else if let navError {
                Text(navError).font(.subheadline).foregroundStyle(.secondary)
            }
            if following {
                HStack(spacing: 10) {
                    Button(role: .destructive) {
                        endNavigation()
                    } label: {
                        Label("结束导航", systemImage: "stop.circle.fill")
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.red, in: RoundedRectangle(cornerRadius: 12))
                    }
                    if route != nil {
                        Button("路线指引") { showSteps = true }
                            .font(.subheadline.bold())
                    }
                }
            } else {
                Button {
                    startFollowing()
                } label: {
                    Label("开始导航", systemImage: "location.north.line.fill")
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                }
                HStack(spacing: 14) {
                    Button("系统地图导航") {
                        NavPlanner.openInSystemMaps(destination: destination)
                    }
                    ForEach(externalApps, id: \.name) { app in
                        Button(app.name) { NavPlanner.openExternal(app.url) }
                    }
                    if route != nil {
                        Button("路线指引") { showSteps = true }
                    }
                    if routes.isEmpty && !planning {
                        Button("规划路线") { planRoute() }
                    }
                    Spacer()
                }
                .font(.subheadline.bold())
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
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
        cameraCommand = CameraCommand(region: MKCoordinateRegion(
            center: coord,
            span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)))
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
                let counts = POIData.counts(for: road)
                Text("沿线：出口 \(counts[.exit] ?? 0) · 服务区 \(counts[.service] ?? 0) · 加油站 \(counts[.gas] ?? 0)（示意点位）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    if let city = road.cities.first {
                        destination = NavDestination(name: city.name,
                                                     subtitle: "\(road.code) \(road.name) 起点",
                                                     latitude: city.latitude,
                                                     longitude: city.longitude)
                    }
                } label: {
                    Label("导航到起点", systemImage: "location.north.line.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.blue, in: Capsule())
                }
                Button {
                    if let city = road.cities.last {
                        destination = NavDestination(name: city.name,
                                                     subtitle: "\(road.code) \(road.name) 终点",
                                                     latitude: city.latitude,
                                                     longitude: city.longitude)
                    }
                } label: {
                    Label("导航到终点", systemImage: "flag.checkered")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.purple, in: Capsule())
                }
                Button("查看详情") { showDetail = true }
                    .font(.subheadline.bold())
            }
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
    // 1.4.0 性能：查询/附近结果存状态、输入防抖、定位移动约 2 公里才重算附近，
    // 不再每次界面重算（定位更新）都全量过滤与算距离。
    @State private var results: [Road] = RoadData.all
    @State private var nearby: [(road: Road, km: Double)] = []
    @State private var nearbyPOIs: [(poi: RoadPOI, km: Double)] = []

    private var searchKey: String { query + "|" + filter.rawValue }
    private var nearbyKey: String {
        guard query.isEmpty, let coord = location.coordinate else { return "none" }
        return "\(Int(coord.latitude * 50))|\(Int(coord.longitude * 50))"
    }

    var body: some View {
        NavigationStack {
            List {
                if !nearby.isEmpty {
                    Section("附近公路") {
                        ForEach(nearby, id: \.road.id) { item in
                            roadRow(item.road, subtitle: String(format: "距您约 %.0f 公里", item.km))
                        }
                    }
                }
                if !nearbyPOIs.isEmpty {
                    Section("附近出口 / 服务区 / 加油站") {
                        ForEach(nearbyPOIs, id: \.poi.id) { item in
                            Button {
                                if let road = RoadData.byCode[item.poi.roadCode] {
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
                                    Button {
                                        onNavigate(NavDestination(name: item.poi.name,
                                                                  subtitle: "\(item.poi.roadCode) \(item.poi.roadName) · \(item.poi.kind.rawValue)",
                                                                  latitude: item.poi.latitude,
                                                                  longitude: item.poi.longitude))
                                    } label: {
                                        Label("导航", systemImage: "location.north.line.fill")
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color.blue, in: Capsule())
                                    }
                                    .buttonStyle(.borderless)
                                }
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
            .task(id: searchKey) {
                if !query.isEmpty {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    if Task.isCancelled { return }
                }
                let q = query.trimmingCharacters(in: .whitespaces).lowercased()
                results = RoadData.all.filter { road in
                    guard filter.includes(road) else { return false }
                    return q.isEmpty || road.searchText.contains(q)
                }
            }
            .task(id: nearbyKey) {
                guard query.isEmpty, let coord = location.coordinate else {
                    nearby = []
                    nearbyPOIs = []
                    return
                }
                nearby = RoadData.all
                    .map { (road: $0, km: distanceKm(from: coord, to: $0)) }
                    .sorted { $0.km < $1.km }
                    .prefix(5)
                    .map { $0 }
                nearbyPOIs = POIData.nearby(from: coord, limit: 8)
            }
            .safeAreaInset(edge: .top) {
                Picker("类型", selection: $filter) {
                    // 查询列表不提供「不显示」，那是地图显示选择
                    ForEach(RoadFilter.allCases.filter { $0 != .none }) { f in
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
                            Button("导航到这里") {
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
                                        Button("导航到这里") {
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
                    Text("出口按沿线主要城市整理，服务区为代表性服务区、位置按连线推算，加油站以服务区加油站为主，均为示意点位、无精确桩号。线路走向取 OpenStreetMap 实际几何并转换为国内地图坐标，地图上按路形粗线+编号牌显示；里程为规划/公开资料约数，仅供参考，出行请以实际道路与导航为准。")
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
                Section("全国公路网 1.5.0") {
                    LabeledContent("高速公路", value: "\(RoadData.expressways.count) 条")
                    LabeledContent("普通国道", value: "\(RoadData.nationals.count) 条")
                    LabeledContent("高速出口", value: "\(POIData.count(.exit)) 个")
                    LabeledContent("服务区", value: "\(POIData.count(.service)) 个")
                    LabeledContent("加油站", value: "\(POIData.count(.gas)) 个")
                    Text("打开软件默认不显示、不加载全部道路，地图是干净底图；顶部选高速/国道/全部才显示对应道路，选不显示回到干净底图，在查询里选中一条只显示该条。地图按道路的样子显示全国高速公路（绿线绿牌）与普通国道（红线红牌）：贴合实际路形的粗线带白色描边，线宽随缩放变化，放大到街道级也贴合底图道路，沿线有编号牌；查询里选中一条公路，地图自动定位并高亮全程，标注起止点与途经城市，其余线路淡化；选中高速公路还显示沿线出口、服务区、加油站，图层可分别开关。查询页定位后列附近公路与附近出口/服务区/加油站。")
                }
                Section("数据说明") {
                    Text("数据来源：国家高速公路网与普通国道网公开规划编号、线路名称与走向整理。线路走向取 OpenStreetMap 实际几何抽稀（覆盖 \(GeometryData.coveredCount) 条），无数据线路回退城市连线示意；里程为约数。出口按沿线主要城市整理，服务区为代表性服务区、位置按连线推算，加油站以服务区加油站为主，均为示意点位、无精确桩号。仅供参考，不作导航依据。")
                        .font(.subheadline)
                    Text("导航：地图页点大「导航」按钮搜目的地（地点/城市/出口/服务区/加油站/地图点选），多路线可选；开始导航为应用内跟随（下一步指引、剩余距离/预计到达、偏离自动重规划，无语音播报/车道级引导），也可跳系统地图/高德/百度导航（装了才显示）。实时路况、封路与收费信息不在本版范围。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("关于")
        }
    }
}

// MARK: - 导航目的地搜索

struct DestinationSearchView: View {
    @ObservedObject var location: LocationManager
    var onPick: (NavDestination) -> Void
    var onPickOnMap: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var places: [NavDestination] = []
    @State private var searching = false
    @State private var builtIn: [NavDestination] = []
    @State private var nearbyPOIs: [(poi: RoadPOI, km: Double)] = []

    private var nearbyKey: String {
        guard let coord = location.coordinate else { return "none" }
        return "\(Int(coord.latitude * 50))|\(Int(coord.longitude * 50))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onPickOnMap()
                    } label: {
                        Label("在地图上点选目的地", systemImage: "mappin.and.ellipse")
                            .font(.headline)
                    }
                }
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if !nearbyPOIs.isEmpty {
                        Section("附近出口 / 服务区 / 加油站") {
                            ForEach(nearbyPOIs, id: \.poi.id) { item in
                                destinationRow(NavDestination(
                                    name: item.poi.name,
                                    subtitle: "\(item.poi.roadCode) \(item.poi.roadName) · \(item.poi.kind.rawValue) · 距您约 \(Int(item.km.rounded())) 公里",
                                    latitude: item.poi.latitude,
                                    longitude: item.poi.longitude),
                                               systemImage: item.poi.kind.systemImage)
                            }
                        }
                    }
                    Section {
                        Text("输入城市、地点、出口、服务区或加油站名称搜索目的地，如「郑州」「郑州服务区」。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    if searching {
                        Section { Text("正在搜索地点…").foregroundStyle(.secondary) }
                    }
                    if !places.isEmpty {
                        Section("地点") {
                            ForEach(places) { dest in
                                destinationRow(dest, systemImage: "mappin.circle.fill")
                            }
                        }
                    }
                    if !builtIn.isEmpty {
                        Section("城市 / 出口 / 服务区 / 加油站") {
                            ForEach(builtIn) { dest in
                                destinationRow(dest, systemImage: "flag.checkered")
                            }
                        }
                    }
                    if !searching, places.isEmpty, builtIn.isEmpty {
                        Section {
                            Text("没有找到，换个名称试试，或用地图点选。")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("导航到哪里")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "城市 / 地点 / 服务区 / 加油站")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task(id: nearbyKey) {
                nearbyPOIs = location.coordinate.map { POIData.nearby(from: $0, limit: 8) } ?? []
            }
            .task(id: query) {
                let q = query.trimmingCharacters(in: .whitespaces)
                guard !q.isEmpty else {
                    places = []
                    builtIn = []
                    searching = false
                    return
                }
                searching = true
                try? await Task.sleep(nanoseconds: 350_000_000)
                if Task.isCancelled { return }
                builtIn = NavPlanner.searchBuiltIn(query: q)
                let found = await NavPlanner.searchPlaces(query: q, near: location.coordinate)
                if !Task.isCancelled {
                    places = found
                    searching = false
                }
            }
        }
        .onAppear { location.request() }
    }

    private func destinationRow(_ dest: NavDestination, systemImage: String) -> some View {
        Button {
            onPick(dest)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(dest.name).foregroundStyle(.primary)
                    if !dest.subtitle.isEmpty {
                        Text(dest.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Label("导航", systemImage: "location.north.line.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.blue, in: Capsule())
            }
        }
    }
}
