#if os(macOS)
import AppKit
import SwiftUI
import ViewinProtocol
import XCTest
@testable import ViewinSDK

@MainActor final class SwiftUIRenderCaptureTests: XCTestCase {
  func testLayerTextureExcludesSiblingsAndKeepsAlpha() throws {
    let parent = CALayer()
    parent.bounds = CGRect(x: 0, y: 0, width: 80, height: 40)
    parent.isGeometryFlipped = true
    parent.backgroundColor = NSColor.red.cgColor
    let layer = CALayer()
    layer.frame = parent.bounds
    layer.bounds.origin = CGPoint(x: 4, y: 8)
    parent.addSublayer(layer)
    XCTAssertNil(SwiftUIRenderCapture.layerImage(layer, scale: 2))
    let mark = CALayer()
    mark.frame = CGRect(x: 4, y: 8, width: 20, height: 10)
    mark.backgroundColor = NSColor.blue.cgColor
    layer.addSublayer(mark)
    let overlap = CALayer()
    overlap.frame = parent.bounds
    overlap.backgroundColor = NSColor.green.cgColor
    parent.addSublayer(overlap)
    let pixels = try XCTUnwrap(SwiftUIRenderCapture.layerImage(layer, scale: 2))
    let bitmap = NSBitmapImageRep(cgImage: pixels)
    XCTAssertEqual(bitmap.pixelsWide, 160)
    XCTAssertEqual(bitmap.pixelsHigh, 80)
    let top = try XCTUnwrap(bitmap.colorAt(x: 5, y: 5)?.usingColorSpace(.deviceRGB))
    XCTAssertGreaterThan(top.blueComponent, 0.9)
    XCTAssertEqual(bitmap.colorAt(x: 5, y: 70)?.alphaComponent, 0)
    XCTAssertEqual(bitmap.colorAt(x: 120, y: 5)?.alphaComponent, 0)
  }

  func testOverlappingTextKeepsCompositeCrops() async throws {
    try XCTSkipUnless(SwiftUIRuntime.canAttemptInspection, "Requires the macOS 27 SwiftUI renderer")
    SwiftUIRuntime.prepare()
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
      styleMask: [.titled], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: ZStack {
      Text("Same").foregroundStyle(.red)
      Text("Same").foregroundStyle(.green)
    })
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    await Task.yield()
    CATransaction.flush()
    let snapshot = AppKitCollector().capture(windows: [window]).snapshot
    let texts = snapshot.nodes.filter { $0.framework == "swiftui" && $0.kind == "text" }
    XCTAssertEqual(texts.count, 2)
    XCTAssertTrue(texts.allSatisfy { $0.imageId == nil && $0.groupImageId != nil })
    XCTAssertFalse(snapshot.relations.contains { $0.kind == "renderedByGeometry" })
  }

  func testHostingViewExportsRealTexturesAndValidReferences() async throws {
    try XCTSkipUnless(SwiftUIRuntime.canAttemptInspection, "Requires the macOS 27 SwiftUI renderer")
    SwiftUIRuntime.prepare()
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled], backing: .buffered, defer: false)
    let icon = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
      NSColor.cyan.setFill()
      NSBezierPath(ovalIn: rect).fill()
      return true
    }
    let host = NSHostingView(rootView: VStack {
      Text("Texture probe").font(.title)
      Image(nsImage: icon)
    }.padding(16).background(.blue))
    host.frame = CGRect(x: 24, y: 70, width: 280, height: 150)
    window.contentView?.addSubview(host)
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    await Task.yield()
    CATransaction.flush()

    let rendered = SwiftUIRenderCapture.read(host: host)
    XCTAssertNil(rendered.reason)
    XCTAssertTrue(rendered.items.contains { $0.kind == "text" && $0.layer != nil })
    let limited = SwiftUIRenderCapture.read(host: host, maxItems: 1)
    XCTAssertEqual(limited.items.count, 1)
    XCTAssertTrue(limited.truncated)
    let result = AppKitCollector().capture(windows: [window])
    let snapshot = result.snapshot
    let nodes = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.id, $0) })
    for node in snapshot.nodes {
      for child in node.childIds { XCTAssertEqual(nodes[child]?.parentId, node.id) }
      if let parent = node.parentId { XCTAssertTrue(nodes[parent]?.childIds.contains(node.id) == true) }
    }
    let used = Set(snapshot.nodes.flatMap { [$0.imageId, $0.groupImageId].compactMap { $0 } })
    XCTAssertEqual(used, Set(result.images.keys))
    XCTAssertEqual(used, Set(snapshot.images.map(\.id)))
    let links = snapshot.relations.filter { $0.kind == "renderedByGeometry" }
    let imageLink = try XCTUnwrap(links.first { nodes[$0.fromNodeId]?.kind == "image" })
    let imageID = try XCTUnwrap(nodes[imageLink.fromNodeId]?.imageId)
    XCTAssertEqual(imageID, nodes[imageLink.toNodeId]?.imageId)
    let iconBitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(result.images[imageID])))
    XCTAssertEqual(iconBitmap.colorAt(x: 0, y: 0)?.alphaComponent, 0)
    XCTAssertEqual(iconBitmap.colorAt(x: iconBitmap.pixelsWide / 2, y: iconBitmap.pixelsHigh / 2)?.alphaComponent, 1)
    let link = try XCTUnwrap(links.first { nodes[$0.fromNodeId]?.kind == "text" })
    let text = try XCTUnwrap(nodes[link.fromNodeId])
    let layer = try XCTUnwrap(nodes[link.toNodeId])
    XCTAssertEqual(text.framework, "swiftui")
    XCTAssertEqual(layer.framework, "swiftuiRendering")
    XCTAssertEqual(text.imageId, layer.imageId)
    XCTAssertEqual(text.imageId, text.groupImageId)
    XCTAssertTrue(text.properties.flatMap(\.properties).contains {
      $0.id == "associationConfidence" && $0.value == .string("geometryInference")
    })
    let key = try XCTUnwrap(text.imageId)
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(result.images[key])))
    XCTAssertEqual(bitmap.colorAt(x: 0, y: 0)?.alphaComponent, 0)
    let frame = try XCTUnwrap(layer.geometry?.frameInWindow)
    XCTAssertEqual(frame.x + frame.width / 2, 164, accuracy: 1)
    XCTAssertGreaterThanOrEqual(frame.y, 80)
    XCTAssertLessThan(frame.y, 155)
    XCTAssertTrue(snapshot.capabilities.contains { $0.name == "swiftui.logicalLayerImages" && $0.status == "partial" })
    let limitedCapture = SwiftUICaptureAdapter.capture(host: host, window: window, hostId: "test", screenshot: nil,
      maxNodes: snapshot.nodes.filter { $0.framework == "swiftui" }.count + 1, canStoreImage: { false }) { _ in
        XCTFail("Texture budget exhausted")
        return nil
      }
    XCTAssertTrue(limitedCapture.truncated)
    XCTAssertEqual(limitedCapture.renderRelations, 0)
    XCTAssertEqual(limitedCapture.renderImages, 0)

    host.isHidden = true
    let hidden = AppKitCollector().capture(windows: [window])
    XCTAssertFalse(hidden.snapshot.nodes.contains { $0.framework == "swiftuiRendering" && $0.groupImageId != nil })
  }
}
#endif
