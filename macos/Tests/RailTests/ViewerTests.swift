import CoreGraphics
import Foundation
import XCTest

@testable import Rail

final class ViewerTests: XCTestCase {
  func testLayerDecodesFromRecipeIgnoringExtraKeys() throws {
    let json =
      #"{"layers":[{"id":"cap-1","type":"caption","start":1.5,"end":3,"x":0.5,"y":0.8,"size":0.05,"style":{}}]}"#
    struct Recipe: Decodable { let layers: [RailLayer] }
    let layer = try JSONDecoder().decode(Recipe.self, from: Data(json.utf8)).layers[0]
    XCTAssertEqual(
      layer, RailLayer(id: "cap-1", type: "caption", start: 1.5, end: 3, x: 0.5, y: 0.8))
    XCTAssertTrue(layer.isActive(at: 1.5))
    XCTAssertFalse(layer.isActive(at: 3))
  }

  func testClockFormatting() {
    XCTAssertEqual(ViewerText.clock(0), "0:00.00")
    XCTAssertEqual(ViewerText.clock(3.42), "0:03.42")
    XCTAssertEqual(ViewerText.clock(59.999), "1:00.00")
    XCTAssertEqual(ViewerText.clock(3723.5), "1:02:03.50")
    XCTAssertEqual(ViewerText.clock(-.infinity), "0:00.00")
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

  func testLanesAvoidOverlapAndRespectCap() {
    let l = { (id: String, s: Double, e: Double) in
      RailLayer(id: id, type: "caption", start: s, end: e, x: 0.5, y: 0.5)
    }
    let lanes = ViewerMath.lanes(
      for: [l("a", 0, 2), l("b", 1, 3), l("c", 2, 4), l("d", 1.5, 5)], maxLanes: 2)
    XCTAssertEqual(lanes.map { $0.map(\.id) }, [["a", "d"], ["b", "c"]])
    let free = ViewerMath.lanes(for: [l("a", 0, 2), l("b", 2, 3), l("c", 1, 2)], maxLanes: 3)
    XCTAssertEqual(free.map { $0.map(\.id) }, [["a", "b"], ["c"]])
  }

  func testReferenceTextCarriesTimeCoordinatesAndActiveLayers() {
    let cap = RailLayer(id: "cap-1", type: "caption", start: 0, end: 5, x: 0.5, y: 0.8)
    let frame = ViewerText.frame(time: 3.42, point: CGPoint(x: 0.5124, y: 0.3), active: [cap])
    XCTAssertTrue(frame.contains("0:03.42"))
    XCTAssertTrue(frame.contains("t=3.420s"))
    XCTAssertTrue(frame.contains("(0.512, 0.300)"))
    XCTAssertTrue(frame.contains("cap-1 (caption)"))
    let area = ViewerText.area(
      time: 1, rect: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.3), active: [])
    XCTAssertTrue(area.contains("x 0.100 to 0.500"))
    XCTAssertTrue(area.contains("y 0.200 to 0.500"))
    XCTAssertFalse(area.contains("Active layers"))
    XCTAssertEqual(
      ViewerText.range(1.2...3.4), "Range 0:01.20 to 0:03.40 (t=1.200s to 3.400s, 2.200s long).")
  }

  func testOptionalRecipeFieldsDecodeAndSurviveRetiming() throws {
    let json =
      #"{"id":"pip","type":"video","src":"clips/a.mov","start":2,"end":6,"x":0.75,"y":0.2,"w":0.4,"h":0.3,"label":"Reaction"}"#
    let layer = try JSONDecoder().decode(RailLayer.self, from: Data(json.utf8))
    XCTAssertEqual(layer.box, CGSize(width: 0.4, height: 0.3))
    XCTAssertEqual(layer.displayName, "Reaction")
    let shifted = layer.retimed(start: 0, end: 4)
    XCTAssertEqual(shifted.w, 0.4)
    XCTAssertEqual(shifted.label, "Reaction")
    XCTAssertEqual(shifted.start, 0)
  }

  func testOnlyPlacedVisualsAreMovable() {
    func layer(_ type: String, w: Double? = nil, h: Double? = nil, text: String? = nil) -> RailLayer {
      RailLayer(id: type, type: type, start: 0, end: 1, x: 0.5, y: 0.5, w: w, h: h, text: text)
    }
    XCTAssertTrue(layer("video").isFullFrame)
    XCTAssertFalse(layer("video").isMovable)
    XCTAssertTrue(layer("video", w: 0.4, h: 0.3).isMovable)
    XCTAssertTrue(layer("image").isMovable)
    XCTAssertEqual(layer("image").box, CGSize(width: 0.8, height: 0.5))
    XCTAssertTrue(layer("text").isMovable)
    XCTAssertTrue(layer("captions").isMovable)
    XCTAssertFalse(layer("music").isMovable)
    XCTAssertFalse(layer("sfx").isMovable)
    XCTAssertEqual(layer("text", text: "3 weeks\non one move").displayName, "3 weeks")
    XCTAssertEqual(layer("captions").displayName, "captions")
  }

  func testHandleSitsOffTheAnchorAndStaysInFrame() {
    let size = CGSize(width: 400, height: 700)
    let low = ViewerMath.handlePoint(anchor: CGPoint(x: 200, y: 550), halfHeight: nil, in: size)
    XCTAssertEqual(low.x, 200)
    XCTAssertLessThan(low.y, 550 - 30)
    let top = ViewerMath.handlePoint(anchor: CGPoint(x: 200, y: 10), halfHeight: nil, in: size)
    XCTAssertGreaterThan(top.y, 10 + 30)
    let tall = ViewerMath.handlePoint(anchor: CGPoint(x: 200, y: 350), halfHeight: 400, in: size)
    XCTAssertTrue((12...688).contains(tall.y))
  }

  func testLayerReferenceNamesLabelledLayers() {
    let plain = RailLayer(id: "b", type: "video", start: 1, end: 2, x: 0.5, y: 0.5)
    XCTAssertTrue(ViewerText.layer(plain).hasPrefix("Layer b (video), 1.000s to 2.000s"))
    let named = RailLayer(id: "t", type: "text", start: 0, end: 2, x: 0.5, y: 0.2, text: "Hi")
    XCTAssertTrue(ViewerText.layer(named).hasPrefix("Layer t (text, \"Hi\"), "))
  }
}
