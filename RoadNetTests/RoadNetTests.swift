import XCTest
@testable import RoadNet

final class RoadNetTests: XCTestCase {
    func testDataCoverage() {
        XCTAssertGreaterThanOrEqual(RoadData.expressways.count, 100)
        XCTAssertGreaterThanOrEqual(RoadData.nationals.count, 60)
    }

    func testCodesUniqueAndCitiesPresent() {
        let codes = RoadData.all.map(\.code)
        XCTAssertEqual(Set(codes).count, codes.count)
        for road in RoadData.all {
            XCTAssertFalse(road.cities.isEmpty, road.code)
            XCTAssertGreaterThan(road.lengthKm, 0, road.code)
        }
    }

    func testSearchText() {
        let g2 = RoadData.all.first { $0.code == "G2" }
        XCTAssertNotNil(g2)
        XCTAssertTrue(g2?.searchText.contains("京沪") ?? false)
        XCTAssertTrue(g2?.searchText.contains("济南") ?? false)
    }

    func testRegionFitting() {
        let g318 = RoadData.all.first { $0.code == "G318" }!
        let region = regionFitting(g318)
        XCTAssertGreaterThan(region.span.longitudeDelta, 10)
    }
}
