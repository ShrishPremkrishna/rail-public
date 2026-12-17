import XCTest

@testable import Rail

final class ViewerTests: XCTestCase {
  func testClockFormatting() {
    XCTAssertEqual(Moment.clock(0), "0:00.00")
    XCTAssertEqual(Moment.clock(3.42), "0:03.42")
    XCTAssertEqual(Moment.clock(59.999), "1:00.00")
    XCTAssertEqual(Moment.clock(3723.5), "1:02:03.50")
    XCTAssertEqual(Moment.clock(-.infinity), "0:00.00")
  }

  func testFittedRectCentersAndKeepsAspect() {
    let r = ViewerMath.fittedRect(
      aspect: CGSize(width: 9, height: 16), in: CGRect(x: 0, y: 0, width: 900, height: 800))
    XCTAssertEqual(r.height, 800)
    XCTAssertEqual(r.width, 450)
    XCTAssertEqual(r.midX, 450)
  }

  func testNormalizedRectIsOrderedAndClamped() {
    let r = ViewerMath.normalizedRect(
      from: CGPoint(x: 150, y: 50), to: CGPoint(x: -20, y: 250), in: CGSize(width: 200, height: 200)
    )
    XCTAssertEqual(r.minX, 0)
    XCTAssertEqual(r.maxX, 0.75, accuracy: 1e-9)
    XCTAssertEqual(r.minY, 0.25, accuracy: 1e-9)
    XCTAssertEqual(r.maxY, 1)
  }

  func testRangeRejectsTinyAndClamps() {
    XCTAssertNil(ViewerMath.range(2, 2.01, duration: 10))
    XCTAssertEqual(ViewerMath.range(12, 4, duration: 10), 4...10)
  }
}
