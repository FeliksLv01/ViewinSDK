#if os(macOS)
import AppKit
import CryptoKit
import ViewinProtocol

/// Both the screenshot and the snapshot origin refer to the top left of the content area.
struct AppKitGeometry {
  let frame: CGRect
  let corners: [LayoutPoint]

  @MainActor init(view: NSView, topLeftRect: CGRect) {
    let bounds = view.bounds
    self.init(view: view, rect: topLeftRect, flipped: true) { point in
      CGPoint(x: point.x, y: view.isFlipped ? point.y : bounds.maxY - (point.y - bounds.minY))
    }
  }

  @MainActor init(view: NSView, layer: CALayer) {
    self.init(view: view, rect: layer.bounds, flipped: layer.contentsAreFlipped()) { point in
      view.convertFromLayer(layer.convert(point, to: view.layer))
    }
  }

  @MainActor private init(view: NSView, rect: CGRect, flipped: Bool, toView: (CGPoint) -> CGPoint) {
    let root = view.window?.contentView ?? view
    let content = root.convert(root.bounds, to: nil)
    let top = flipped ? rect.minY : rect.maxY, bottom = flipped ? rect.maxY : rect.minY
    let points = [
      CGPoint(x: rect.minX, y: top), CGPoint(x: rect.maxX, y: top),
      CGPoint(x: rect.maxX, y: bottom), CGPoint(x: rect.minX, y: bottom),
    ].map { point in
      let p = view.convert(toView(point), to: nil)
      return LayoutPoint(x: p.x - content.minX, y: content.maxY - p.y)
    }
    corners = points
    let xs = points.map(\.x), ys = points.map(\.y)
    let x = xs.min()!, y = ys.min()!
    frame = CGRect(x: x, y: y, width: xs.max()! - x, height: ys.max()! - y)
  }
}

@MainActor final class AppKitCollector {
  private let sessionID = UUID().uuidString
  private let buildType: ViewinBuildType

  init(buildType: ViewinBuildType = .unknown) { self.buildType = buildType }

  var target: Target {
    let process = ProcessInfo.processInfo
    let version = process.operatingSystemVersion
    let os = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    let bundle = Bundle.main
    return Target(
      platform: "macos", deviceId: "local-mac", deviceName: "Mac",
      appId: bundle.bundleIdentifier ?? process.processName,
      appName: bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? process.processName,
      appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
      osVersion: os, buildType: buildType.rawValue, frameworks: [.init(name: "AppKit", version: os)])
  }

  // The inspector itself may be frontmost. Key and main windows take priority over panels.
  private var visibleWindows: [NSWindow] {
    let app = NSApplication.shared
    guard !app.isHidden else { return [] }
    return app.windows.filter { window in
      guard window.isVisible, !window.isMiniaturized, window.alphaValue > 0,
        let bounds = window.contentView?.bounds else { return false }
      return !bounds.isEmpty && bounds.width.isFinite && bounds.height.isFinite
    }.sorted { lhs, rhs in
      if lhs.isKeyWindow != rhs.isKeyWindow { return lhs.isKeyWindow }
      return lhs.isMainWindow && !rhs.isMainWindow
    }
  }

  func previewImages() -> [(String, Data)] {
    guard let root = visibleWindows.first?.contentView,
      let png = Self.bitmap(root, limit: 440)?.representation(using: .png, properties: [:])
    else { return [] }
    return [("app-preview", png)]
  }

  private static func bitmap(_ view: NSView, limit: CGFloat) -> NSBitmapImageRep? {
    let bounds = view.bounds
    let longest = max(bounds.width, bounds.height)
    guard !bounds.isEmpty, longest.isFinite, longest < 100_000 else { return nil }
    let scale = min(view.window?.backingScaleFactor ?? 1, limit / longest)
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(ceil(bounds.width * scale)),
      pixelsHigh: Int(ceil(bounds.height * scale)), bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    bitmap.size = bounds.size
    view.cacheDisplay(in: bounds, to: bitmap)
    if let window = view.window, view === window.contentView, window.isOpaque,
      let context = NSGraphicsContext(bitmapImageRep: bitmap) {
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = context
      view.effectiveAppearance.performAsCurrentDrawingAppearance {
        window.backgroundColor.setFill()
        NSRect(origin: .zero, size: bounds.size).fill(using: .destinationOver)
      }
    }
    return bitmap
  }

  struct Capture {
    let snapshot: Snapshot
    let images: [String: Data]
  }

  func capture() -> Capture { capture(windows: visibleWindows) }

  func capture(windows: [NSWindow]) -> Capture {
    let started = Date().ISO8601Format()
    var models: [SnapshotWindow] = []
    var nodes: [SnapshotNode] = []
    var relations: [NodeRelation] = []
    var resources: [ViewinProtocol.ImageResource] = []
    var images: [String: Data] = [:]
    var imageBudget = 64 * 1024 * 1024
    var imageLimit = 512
    var missingImages = false
    var truncated = false
    var swiftUITruncated = false
    var hosts = 0, decodedHosts = 0
    var swiftUIIssues = Set<String>()
    var renderIssues = Set<String>()
    var renderBindings = 0, renderRelations = 0, renderImages = 0

    func id(_ object: AnyObject) -> String {
      String(UInt(bitPattern: ObjectIdentifier(object)), radix: 16)
    }
    func store(_ bitmap: NSBitmapImageRep) -> String? {
      guard imageLimit > 0, imageBudget > 0,
        let png = bitmap.representation(using: .png, properties: [:]), png.count <= imageBudget
      else { missingImages = true; return nil }
      imageLimit -= 1
      let key = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
      if images[key] == nil {
        imageBudget -= png.count
        images[key] = png
        resources.append(.init(id: key, path: "images/\(key).png", mimeType: "image/png",
          pixelWidth: bitmap.pixelsWide, pixelHeight: bitmap.pixelsHigh))
      }
      return key
    }

    for window in windows {
      guard let root = window.contentView else { continue }
      let windowID = id(window)
      let size = root.convert(root.bounds, to: nil).size
      guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { continue }
      guard nodes.count < 10_000 else { truncated = true; break }
      var pending: [(NSView, String?, Int)] = [(root, nil, 0)]
      var screenshotID: String?
      while let (view, parent, depth) = pending.popLast() {
        let key = id(view)
        let layout = AppKitGeometry(view: view, topLeftRect: view.bounds)
        let bounds = view.bounds, frame = layout.frame
        let geometry = NodeGeometry(
          localBounds: .init(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height),
          frameInWindow: .init(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
          cornersInWindow: layout.corners, clipInWindow: view.clipsToBounds ? layout.corners : nil)
        var group: String?
        if !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0, !view.visibleRect.isEmpty {
          group = autoreleasepool {
            guard imageLimit > 0, imageBudget > 0, let rep = Self.bitmap(view, limit: 1400) else { return nil }
            return store(rep)
          }
          if group == nil { missingImages = true }
        }
        if view === root { screenshotID = group }
        // Reserve every referenced child before adding optional SwiftUI subtrees.
        let capacity = 10_000 - nodes.count - pending.count - 1
        let children = view.subviews.prefix(depth < 128 ? capacity : 0)
        if children.count < view.subviews.count { truncated = true }
        pending.append(contentsOf: children.reversed().map { ($0, key, depth + 1) })
        var logical: SwiftUICaptureAdapter.Result?
        var hasLogicalTree = false
        if SwiftUIRuntime.isHostingView(view) {
          hosts += 1
          let result = SwiftUICaptureAdapter.capture(host: view, window: window, hostId: key,
            screenshot: group.flatMap { images[$0] },
            maxNodes: depth < 128 ? capacity - children.count : 0,
            canStoreImage: {
              if imageLimit > 0 && imageBudget > 0 { return true }
              missingImages = true
              return false
            }) { pixels in
              autoreleasepool { store(NSBitmapImageRep(cgImage: pixels)) }
            }
          if let reason = result.reason { swiftUIIssues.insert(reason) }
          logical = result
          relations += result.relations
          hasLogicalTree = result.nodes.contains { $0.framework == "swiftui" }
          if hasLogicalTree { decodedHosts += 1 }
          renderBindings += result.renderBindings
          renderRelations += result.renderRelations
          renderImages += result.renderImages
          if let reason = result.renderReason { renderIssues.insert(reason) }
          swiftUITruncated = swiftUITruncated || result.truncated
        }
        var identifiers = ["objectAddress": "0x" + key]
        if let identifier = view.identifier { identifiers["identifier"] = identifier.rawValue }
        let identifier = view.accessibilityIdentifier()
        if !identifier.isEmpty {
          identifiers["accessibilityIdentifier"] = identifier
        }
        let type = String(reflecting: Swift.type(of: view))
        let childIDs = children.map(id) + (logical?.roots ?? [])
        nodes.append(.init(
          id: key, windowId: windowID, parentId: parent, childIds: childIDs,
          framework: "appkit", kind: AppKitProperties.kind(view), typeName: type,
          name: String(describing: Swift.type(of: view)), identifiers: identifiers, geometry: geometry,
          visibility: .init(hidden: view.isHidden, alpha: view.alphaValue),
          properties: AppKitProperties.groups(view), sourceLocation: nil,
          imageId: view.subviews.isEmpty && !hasLogicalTree ? group : nil, groupImageId: group))
        if let logical { nodes += logical.nodes }
      }
      models.append(.init(id: windowID, title: window.title, size: .init(width: size.width, height: size.height),
        unit: "pt", pixelsPerUnit: window.backingScaleFactor, rootNodeIds: [id(root)], screenshotId: screenshotID))
    }
    let done = Date().ISO8601Format()
    let logicalStatus = decodedHosts == 0 ? "unsupported"
      : decodedHosts == hosts && !swiftUITruncated ? "supported" : "partial"
    let logicalNodes = nodes.filter { $0.framework == "swiftui" }
    let measured = logicalNodes.filter { $0.geometry != nil }.count
    let promoted = logicalNodes.filter { $0.imageId != nil }.count
    let cropped = logicalNodes.filter { $0.groupImageId != nil && $0.imageId == nil }.count
    // A promoted leaf no longer references its composited crop.
    let usedImages = Set(nodes.flatMap { [$0.imageId, $0.groupImageId].compactMap { $0 } }
      + models.compactMap(\.screenshotId))
    resources.removeAll { !usedImages.contains($0.id) }
    images = images.filter { usedImages.contains($0.key) }
    var warnings = [CaptureWarning(code: "appkit-rendering",
      message: "AppKit 使用内容视图合成截图，部分系统特效和外部渲染表面可能缺失。", nodeId: nil)]
    if truncated || swiftUITruncated { warnings.append(.init(code: "hierarchy-limit", message: "层级超过采集上限。", nodeId: nil)) }
    if missingImages { warnings.append(.init(code: "image-limit", message: "部分截图不可用或超过采集上限。", nodeId: nil)) }
    let snapshot = Snapshot(
      protocolVersion: .current, snapshotId: UUID().uuidString, sessionId: sessionID, capturedAt: done,
      source: "runtime", target: target, capabilities: [
        .init(name: "appkit.hierarchy", status: truncated ? "partial" : "supported", reason: nil),
        .init(name: "view.images", status: "partial", reason: "仅采集视图子树和叶子截图。"),
        .init(name: "swiftui.logicalTree", status: logicalStatus,
          reason: hosts == 0 ? "当前页面没有 SwiftUI 宿主。" : swiftUIIssues.sorted().first),
        .init(name: "swiftui.geometry", status: measured == 0 ? "unsupported" : "partial",
          reason: "\(logicalNodes.count) 个逻辑节点中 \(measured) 个具有可解析的布局。"),
        .init(name: "swiftui.compositedImages", status: cropped == 0 ? "unsupported" : "partial",
          reason: "\(cropped) 份宿主合成截图裁切。"),
        .init(name: "swiftui.layerBindings", status: renderBindings > 0 ? "partial" : "unsupported",
          reason: "\(renderBindings) 个渲染项通过 ViewCache 关联 CALayer，\(renderRelations) 个逻辑视图通过唯一几何和内容类型推断关联。"
            + renderIssues.sorted().joined(separator: "；")),
        .init(name: "swiftui.layerImages", status: renderImages > 0 ? "partial" : "unsupported",
          reason: "\(renderImages) 份实际 CALayer 子树截图。"),
        .init(name: "swiftui.logicalLayerImages", status: promoted > 0 ? "partial" : "unsupported",
          reason: "\(promoted) 个逻辑叶子节点通过唯一类型和几何匹配使用真实图层纹理。"),
        .init(name: "swiftui.independentImages", status: "unsupported",
          reason: "无法保证每个 SwiftUI View 都有独立纹理，尚未实现 Display List 重放。"),
      ], capture: .init(startedAt: started, completedAt: done,
        completeness: truncated || swiftUITruncated || missingImages ? "partial" : "complete", consistency: "bestEffort", warnings: warnings),
      windows: models, nodes: nodes, relations: relations, images: resources)
    return Capture(snapshot: snapshot, images: images)
  }
}
#endif
