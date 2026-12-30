import AppKit
import SwiftUI
import ViewinSDK

struct Summary: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("SwiftUI", systemImage: "swift").font(.title2.bold())
      Text("Inspect this stack and its modifiers.")
    }
    .padding(20)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
  }
}

@MainActor private final class DemoDelegate: NSObject, NSApplicationDelegate {
  private lazy var window: NSWindow = {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
      styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Viewin · macOS"
    window.isReleasedWhenClosed = false
    let label = NSTextField(labelWithString: "AppKit")
    label.font = .boldSystemFont(ofSize: 18)
    label.identifier = .init("demo.heading")
    label.frame = NSRect(x: 24, y: 170, width: 210, height: 26)
    let toggle = NSButton(checkboxWithTitle: "Show SwiftUI", target: self, action: #selector(toggleHost))
    toggle.state = .on
    toggle.frame = NSRect(x: 260, y: 170, width: 136, height: 26)
    window.contentView?.addSubview(label)
    window.contentView?.addSubview(toggle)
    window.contentView?.addSubview(host)
    window.center()
    return window
  }()

  private lazy var host: NSHostingView<Summary> = {
    let host = NSHostingView(rootView: Summary())
    host.frame = NSRect(x: 24, y: 24, width: 372, height: 130)
    return host
  }()

  @objc private func toggleHost(_ sender: NSButton) { host.isHidden = sender.state == .off }

  func applicationDidFinishLaunching(_ notification: Notification) {
    window.makeKeyAndOrderFront(nil)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

try Viewin.start(port: 48726, buildType: .debug)
let app = NSApplication.shared
private let delegate = DemoDelegate()
app.delegate = delegate
app.run()
