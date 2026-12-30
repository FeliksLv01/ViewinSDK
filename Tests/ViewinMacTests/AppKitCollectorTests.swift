#if os(macOS)
import AppKit
import ViewinProtocol
import XCTest
@testable import ViewinSDK

@MainActor final class AppKitCollectorTests: XCTestCase {
  private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
  }

  private func window() -> NSWindow {
    // AppKit controls may create SwiftUI hosts as soon as a window is created.
    SwiftUIRuntime.prepare()
    _ = NSApplication.shared
    return NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled], backing: .buffered, defer: false)
  }

  func testContentCoordinatesAndWindowOwnership() throws {
    let first = window(), second = window()
    let root = try XCTUnwrap(first.contentView)
    let flipped = FlippedView(frame: NSRect(x: 30, y: 50, width: 140, height: 100))
    root.addSubview(flipped)
    let label = NSTextField(labelWithString: "Title")
    label.identifier = .init("heading")
    label.setAccessibilityIdentifier("demo.title")
    label.frame = NSRect(x: 7, y: 11, width: 100, height: 22)
    flipped.addSubview(label)
    let collector = AppKitCollector(buildType: .internalRelease)
    let result = collector.capture(windows: [first, second])
    let snapshot = result.snapshot
    XCTAssertEqual(snapshot.target.platform, "macos")
    XCTAssertEqual(snapshot.target.buildType, "internalRelease")
    XCTAssertEqual(snapshot.windows.count, 2)
    XCTAssertEqual(snapshot.windows.first?.size, .init(width: 400, height: 300))
    XCTAssertEqual(snapshot.windows.first?.unit, "pt")
    let node = try XCTUnwrap(snapshot.nodes.first { $0.identifiers["identifier"] == "heading" })
    XCTAssertEqual(node.identifiers["accessibilityIdentifier"], "demo.title")
    XCTAssertEqual(node.geometry?.frameInWindow, .init(x: 37, y: 161, width: 100, height: 22))
    XCTAssertEqual(node.geometry?.cornersInWindow.first, .init(x: 37, y: 161))
    XCTAssertEqual(node.windowId, snapshot.windows.first?.id)
    XCTAssertTrue(node.properties.flatMap(\.properties).contains { $0.id == "text" && $0.value == .string("Title") })
    let byID = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.id, $0) })
    for item in snapshot.nodes {
      for child in item.childIds {
        XCTAssertEqual(byID[child]?.parentId, item.id)
        XCTAssertEqual(byID[child]?.windowId, item.windowId)
      }
      if !item.childIds.isEmpty { XCTAssertNil(item.imageId) }
    }
    XCTAssertEqual(snapshot.sessionId, collector.capture(windows: [first]).snapshot.sessionId)
    XCTAssertEqual(Set(snapshot.images.map(\.id)), Set(result.images.keys))
    let screenshot = try XCTUnwrap(snapshot.windows.first?.screenshotId)
    XCTAssertNotNil(NSBitmapImageRep(data: try XCTUnwrap(result.images[screenshot])))
    XCTAssertNoThrow(try JSONEncoder().encode(snapshot))
  }

  func testHiddenViewsAndSecureFields() throws {
    let window = window()
    let field = NSSecureTextField(frame: NSRect(x: 20, y: 80, width: 160, height: 25))
    field.stringValue = "private-value"
    field.identifier = .init("secret")
    field.isHidden = true
    window.contentView?.addSubview(field)
    let snapshot = AppKitCollector().capture(windows: [window]).snapshot
    let node = try XCTUnwrap(snapshot.nodes.first { $0.identifiers["identifier"] == "secret" })
    XCTAssertTrue(node.visibility.hidden)
    XCTAssertNil(node.groupImageId)
    XCTAssertFalse(String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains(field.stringValue))
  }

  func testDepthLimitDoesNotLeaveDanglingChildReferences() throws {
    let window = window()
    var parent = try XCTUnwrap(window.contentView)
    for _ in 0..<130 {
      let child = NSView()
      child.isHidden = true
      parent.addSubview(child)
      parent = child
    }
    let snapshot = AppKitCollector().capture(windows: [window]).snapshot
    XCTAssertEqual(snapshot.capture.completeness, "partial")
    XCTAssertEqual(snapshot.nodes.count, 129)
    XCTAssertEqual(snapshot.nodes.last?.childIds, [])
    XCTAssertTrue(snapshot.capture.warnings.contains { $0.code == "hierarchy-limit" })
  }

  func testNestedSwiftUITransformDoesNotDoubleCountPositionAdjustment() throws {
    let data = Data("""
      [{"properties":[
        {"id":0,"attribute":{"type":"SwiftUI.Text"}},
        {"id":2,"attribute":{"value":{"positionAdjustment":[0,22.5],"items":[{"translation":[0,22.5]},{"translation":[24,98]}]}}},
        {"id":3,"attribute":{"value":[20,42.5]}},
        {"id":4,"attribute":{"value":[215,16]}}
      ]}]
      """.utf8)
    let decoded = try SwiftUIDebugDecoder.decode(data)
    XCTAssertEqual(decoded.nodes.first?.hostFrame, CGRect(x: 44, y: 140.5, width: 215, height: 16))
  }
}
#endif
