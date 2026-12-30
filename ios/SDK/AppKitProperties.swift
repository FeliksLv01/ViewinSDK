#if os(macOS)
import AppKit
import ViewinProtocol

@MainActor enum AppKitProperties {
  static func kind(_ view: NSView) -> String {
    switch view {
    case is NSTextField, is NSTextView: "text"
    case is NSButton: "button"
    case is NSImageView: "image"
    case is NSScrollView: "scroll"
    case is NSStackView: "stack"
    default: "view"
    }
  }

  static func groups(_ view: NSView) -> [PropertyGroup] {
    func property(_ id: String, _ value: JSONValue) -> NodeProperty {
      .init(id: id, title: id, value: value, availability: "available", reason: nil)
    }
    var fields = [
      property("isHidden", .bool(view.isHidden)), property("alphaValue", .number(view.alphaValue)),
      property("isFlipped", .bool(view.isFlipped)), property("clipsToBounds", .bool(view.clipsToBounds)),
      property("wantsLayer", .bool(view.wantsLayer)),
      property("translatesAutoresizingMaskIntoConstraints", .bool(view.translatesAutoresizingMaskIntoConstraints)),
    ]
    if let identifier = view.identifier { fields.append(property("identifier", .string(identifier.rawValue))) }
    var groups = [PropertyGroup(id: "appkit", title: "NSView", properties: fields)]
    if let control = view as? NSControl {
      var properties = [property("isEnabled", .bool(control.isEnabled))]
      if let font = control.font {
        properties += [property("fontName", .string(font.fontName)), property("fontSize", .number(font.pointSize))]
      }
      if let button = control as? NSButton {
        properties += [property("text", .string(button.title)), property("state", .integer(Int64(button.state.rawValue)))]
      } else if let field = control as? NSTextField {
        properties.append(property("isEditable", .bool(field.isEditable)))
        if !(field is NSSecureTextField) && !(field.cell is NSSecureTextFieldCell) {
          properties.append(property("text", .string(String(field.stringValue.prefix(4096)))))
        }
      }
      groups.append(.init(id: "control", title: "NSControl", properties: properties))
    }
    return groups
  }
}
#endif
