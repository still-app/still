import Cocoa
import FlutterMacOS

private struct WidgetBlock {
  var type = "body", text = "", attribution = "", label = "", value = ""
  var maxLines = 0
  var fontSize: Double?; var textColor: UInt32?; var alignment: String?
}

private struct WidgetPayload {
  var id = "", renderHash = "", layer = "desktop_bottom", fontFamily = "", alignment = "left"
  var x = 0, y = 0, width = 240, height = 120
  var dpiScale = 1.0, shadowBlur = 20.0, shadowOpacity = 0.24, borderRadius = 0.0, borderWidth = 1.0, fontSize = 16.0, padding = 24.0
  var backgroundOpacity: Double?
  var backgroundColor: UInt32 = 0xAD182029, borderColor: UInt32 = 0x2EFFFFFF, textColor: UInt32 = 0xFFF4F6F8
  var locked = false, clickThrough = false, shadowEnabled = false, glass = false
  var blocks: [WidgetBlock] = []
  var emptyState: (title: String, detail: String)?
}

private func findVal(_ d: [String: Any]?, _ k: String, _ alt: String? = nil) -> Any? {
  guard let d else { return nil }
  if let v = d[k], !(v is NSNull) { return v }
  if let alt, let v = d[alt], !(v is NSNull) { return v }
  return nil
}
private func readBool(_ v: Any?) -> Bool? {
  guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return v as? Bool }
  return n.boolValue
}
private func readNum(_ v: Any?) -> Double? {
  guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
  return n.doubleValue
}
private func readColor(_ v: Any?) -> UInt32? {
  if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return UInt32(truncatingIfNeeded: n.int64Value) }
  guard var hex = v as? String, !hex.isEmpty else { return nil }
  if hex.hasPrefix("#") { hex.removeFirst() } else if hex.hasPrefix("0x") || hex.hasPrefix("0X") { hex.removeFirst(2) }
  guard (hex.count == 6 || hex.count == 8), let parsed = UInt32(hex, radix: 16) else { return nil }
  return hex.count == 6 ? (0xFF000000 | parsed) : parsed
}
private func nsColor(_ argb: UInt32, alpha: CGFloat = 1, replaceAlpha: Bool = false) -> NSColor {
  let base: CGFloat = replaceAlpha ? 1 : CGFloat((argb >> 24) & 0xFF) / 255.0
  return NSColor(srgbRed: CGFloat((argb >> 16) & 0xFF) / 255.0, green: CGFloat((argb >> 8) & 0xFF) / 255.0,
                 blue: CGFloat(argb & 0xFF) / 255.0, alpha: min(max(base * min(max(alpha, 0), 1), 0), 1))
}

private func parsePayload(_ map: [String: Any]) -> WidgetPayload? {
  guard let id = findVal(map, "id") as? String, !id.isEmpty else { return nil }
  var p = WidgetPayload(id: id)
  let style = findVal(map, "style") as? [String: Any], rect = findVal(map, "rect") as? [String: Any], content = findVal(map, "content") as? [String: Any]
  func get(_ k: String, _ alt: String? = nil) -> Any? { findVal(map, k, alt) ?? findVal(style, k, alt) ?? findVal(rect, k, alt) }

  p.renderHash = get("renderHash", "render_hash") as? String ?? p.renderHash
  p.x = readNum(get("x")).map { Int($0.rounded()) } ?? p.x; p.y = readNum(get("y")).map { Int($0.rounded()) } ?? p.y
  p.width = readNum(get("width")).map { max(1, Int($0.rounded())) } ?? p.width; p.height = readNum(get("height")).map { max(1, Int($0.rounded())) } ?? p.height
  let dpi = readNum(get("dpiScale", "dpi_scale"))
  p.dpiScale = (dpi != nil && dpi! > 0) ? dpi! : 1.0
  p.layer = get("layer") as? String ?? p.layer; p.alignment = get("alignment") as? String ?? p.alignment
  p.locked = readBool(get("locked")) ?? p.locked; p.clickThrough = readBool(get("clickThrough", "click_through")) ?? p.clickThrough
  p.shadowEnabled = readBool(get("shadowEnabled", "shadow_enabled")) ?? p.shadowEnabled; p.glass = readBool(get("glass")) ?? p.glass
  p.shadowBlur = readNum(get("shadowBlur", "shadow_blur")) ?? p.shadowBlur; p.shadowOpacity = readNum(get("shadowOpacity", "shadow_opacity")) ?? p.shadowOpacity
  p.backgroundColor = readColor(get("backgroundColor", "background_color")) ?? p.backgroundColor; p.backgroundOpacity = readNum(get("backgroundOpacity", "background_opacity"))
  p.borderRadius = readNum(get("borderRadius", "border_radius")) ?? p.borderRadius; p.borderWidth = readNum(get("borderWidth", "border_width")) ?? p.borderWidth
  p.borderColor = readColor(get("borderColor", "border_color")) ?? p.borderColor; p.textColor = readColor(get("textColor", "text_color")) ?? p.textColor
  if let v = get("fontFamily", "font_family") as? String, !v.isEmpty { p.fontFamily = v }
  p.fontSize = readNum(get("fontSize", "font_size")) ?? p.fontSize; p.padding = readNum(get("padding")) ?? p.padding

  for item in ((findVal(content, "blocks", "contentBlocks") ?? findVal(map, "blocks", "contentBlocks")) as? [Any]) ?? [] {
    guard let bm = item as? [String: Any] else { continue }
    p.blocks.append(WidgetBlock(
      type: findVal(bm, "type", "kind") as? String ?? "body", text: findVal(bm, "text", "content") as? String ?? "",
      attribution: findVal(bm, "attribution") as? String ?? "", label: findVal(bm, "label") as? String ?? "",
      value: findVal(bm, "value") as? String ?? "",
      maxLines: readNum(findVal(bm, "max_lines", "maxLines")).map { max(0, Int($0.rounded())) } ?? 0,
      fontSize: readNum(findVal(bm, "fontSize", "font_size")), textColor: readColor(findVal(bm, "textColor", "text_color")),
      alignment: findVal(bm, "alignment") as? String
    ))
  }
  if let em = (findVal(content, "emptyState", "empty_state") ?? findVal(map, "emptyState", "empty_state")) as? [String: Any] {
    p.emptyState = (findVal(em, "title") as? String ?? "", findVal(em, "detail", "subtitle") as? String ?? "")
  }
  return p
}

private func cardGeometry(_ b: CGRect, _ p: WidgetPayload) -> (card: CGRect, radius: CGFloat, shadowPad: CGFloat, blur: CGFloat, borderW: CGFloat) {
  let blur = min(max(CGFloat(p.shadowBlur), 0), 24), borderW = min(max(CGFloat(p.borderWidth), 0), 12)
  let pad = (p.shadowEnabled && p.shadowOpacity > 0.01 && blur > 0.5) ? min(blur * 0.75, min(b.width, b.height) * 0.15) : 0
  let inset = pad + borderW * 0.5
  let card = CGRect(x: inset, y: inset, width: max(1, b.width - inset * 2), height: max(1, b.height - inset * 2))
  return (card, min(max(CGFloat(p.borderRadius), 0), min(card.width, card.height) * 0.5), pad, blur, borderW)
}

private final class DesktopWidgetPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
private final class PassthroughVisualEffectView: NSVisualEffectView {
  override var mouseDownCanMoveWindow: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class DesktopWidgetCardView: NSView {
  var payload: WidgetPayload?
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    guard let p = payload, let ctx = NSGraphicsContext.current?.cgContext else { return }
    let g = cardGeometry(bounds, p), path = CGPath(roundedRect: g.card, cornerWidth: g.radius, cornerHeight: g.radius, transform: nil)
    ctx.saveGState(); ctx.addPath(path)
    ctx.setFillColor(nsColor(p.backgroundColor, alpha: CGFloat(p.backgroundOpacity ?? 1), replaceAlpha: p.backgroundOpacity != nil).cgColor)
    ctx.fillPath()
    if g.borderW > 0.05 { ctx.addPath(path); ctx.setStrokeColor(nsColor(p.borderColor).cgColor); ctx.setLineWidth(g.borderW); ctx.strokePath() }
    ctx.restoreGState()
    let pad = max(0, CGFloat(p.padding)), content = g.card.insetBy(dx: pad, dy: pad)
    guard content.width > 2, content.height > 2 else { return }
    ctx.saveGState(); ctx.clip(to: content); drawContent(ctx, rect: content, p); ctx.restoreGState()
  }

  private func resolveFont(_ family: String, size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
    let sz = max(6, size)
    var traits: NSFontTraitMask = []
    if bold { traits.insert(.boldFontMask) }; if italic { traits.insert(.italicFontMask) }
    let chosen = family == "system" ? "" : family
    if !chosen.isEmpty, let f = NSFontManager.shared.font(withFamily: chosen, traits: traits, weight: bold ? 9 : 5, size: sz) { return f }
    let base = NSFont.systemFont(ofSize: sz, weight: bold ? .medium : .regular)
    return italic ? NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask) : base
  }

  private func drawText(_ text: String, font: NSFont, color: NSColor, align: String, rect: CGRect, maxLines: Int = 0, paint: Bool = true) -> CGFloat {
    guard !text.isEmpty, rect.width > 1, rect.height > 1 else { return 0 }
    let ps = NSMutableParagraphStyle()
    ps.alignment = align == "center" ? .center : (align == "right" ? .right : .left); ps.lineBreakMode = .byWordWrapping
    let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: ps])
    var limitH = rect.height
    if maxLines > 0 { limitH = min(limitH, ceil((ceil(font.ascender - font.descender + font.leading) + 1) * CGFloat(maxLines))) }
    let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    let drawH = min(limitH, ceil(attr.boundingRect(with: CGSize(width: rect.width, height: limitH), options: opts).height))
    guard drawH > 0.5 else { return 0 }
    if paint {
      attr.draw(with: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: drawH), options: opts.union(.truncatesLastVisibleLine))
    }
    return drawH
  }

  private func blockStyle(_ type: String) -> (mul: CGFloat, alpha: CGFloat, bold: Bool, italic: Bool, gap: CGFloat) {
    switch type {
    case "heading": return (1.10, 1.0, true, false, 10)
    case "quote": return (1.12, 1.0, false, false, 10)
    case "caption", "metadata": return (0.82, 0.92, false, false, 6)
    default: return (1.0, 1.0, false, false, 8)
    }
  }

  private func drawContent(_ ctx: CGContext, rect: CGRect, _ p: WidgetPayload) {
    let base = min(max(CGFloat(p.fontSize), 8), 144), bottom = rect.maxY
    let family = p.fontFamily
    func blockText(_ b: WidgetBlock) -> String {
      if b.type != "metadata" || !b.text.isEmpty { return b.text }
      return (!b.label.isEmpty && !b.value.isEmpty) ? "\(b.label): \(b.value)" : (!b.value.isEmpty ? b.value : b.label)
    }
    var y = rect.minY
    if p.blocks.isEmpty, let empty = p.emptyState {
      if !empty.title.isEmpty {
        y += drawText(empty.title, font: resolveFont(family, size: base * 1.10, bold: true, italic: false),
                      color: nsColor(p.textColor), align: p.alignment, rect: CGRect(x: rect.minX, y: y, width: rect.width, height: bottom - y)) + 6
      }
      if !empty.detail.isEmpty && y < bottom {
        _ = drawText(empty.detail, font: resolveFont(family, size: base * 0.82, bold: false, italic: false),
                     color: nsColor(p.textColor, alpha: 0.92), align: p.alignment, rect: CGRect(x: rect.minX, y: y, width: rect.width, height: bottom - y))
      }
      return
    }
    func tailHeight(_ start: Int) -> CGFloat {
      var height: CGFloat = 0
      for tail in p.blocks.dropFirst(start) {
        if tail.type == "divider" { height += 11; continue }
        let style = blockStyle(tail.type)
        let font = resolveFont(family, size: tail.fontSize.map { CGFloat($0) } ?? (base * style.mul), bold: style.bold, italic: false)
        let lines = tail.type == "caption" || tail.type == "metadata" ? 2 : 1
        let measured = drawText(blockText(tail), font: font, color: nsColor(p.textColor), align: p.alignment,
                                rect: CGRect(x: 0, y: 0, width: rect.width, height: rect.height),
                                maxLines: tail.maxLines > 0 ? min(lines, tail.maxLines) : lines, paint: false)
        if measured > 0.5 { height += measured + style.gap }
      }
      return height
    }
    for (index, b) in p.blocks.enumerated() {
      if y >= bottom - 1 { break }
      if b.type == "divider" {
        if y + 5 < bottom {
          ctx.setStrokeColor(nsColor(p.textColor, alpha: 0.16).cgColor); ctx.setLineWidth(1)
          ctx.move(to: CGPoint(x: rect.minX, y: y + 5)); ctx.addLine(to: CGPoint(x: rect.maxX, y: y + 5)); ctx.strokePath()
        }
        y += 11; continue
      }
      let bs = blockStyle(b.type), col = b.textColor ?? p.textColor, align = b.alignment ?? p.alignment
      let font = resolveFont(family, size: b.fontSize.map { CGFloat($0) } ?? (base * bs.mul), bold: bs.bold, italic: bs.italic)
      let following = tailHeight(index + 1), hasAuthor = b.type == "quote" && !b.attribution.isEmpty
      let authorFont = resolveFont(family, size: base * 0.82, bold: false, italic: false)
      let authorHeight: CGFloat = hasAuthor ? 10 + drawText(b.attribution, font: authorFont, color: nsColor(col), align: align,
          rect: CGRect(x: 0, y: 0, width: rect.width, height: rect.height), maxLines: 2, paint: false) : 0
      let reserve = min(following + authorHeight + (following > 0 ? bs.gap : 0), (bottom - y) * 0.65)
      let drawn = drawText(blockText(b), font: font, color: nsColor(col, alpha: b.textColor != nil ? 1 : bs.alpha), align: align,
                           rect: CGRect(x: rect.minX, y: y, width: rect.width, height: bottom - y - reserve), maxLines: b.maxLines)
      guard drawn > 0.5 else { continue }
      y += drawn
      if hasAuthor && y + 10 < bottom {
        y += 10
        y += drawText(b.attribution, font: authorFont, color: nsColor(col, alpha: b.textColor != nil ? 1 : 0.92), align: align,
                      rect: CGRect(x: rect.minX, y: y, width: rect.width,
                                   height: max(0, bottom - y - min(following, (bottom - y) * 0.65))), maxLines: 2)
      }
      y += bs.gap
    }
  }
}

private final class DesktopWidgetContainerView: NSView {
  private let effectView = PassthroughVisualEffectView(), cardView = DesktopWidgetCardView()
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }
  override init(frame: NSRect) {
    super.init(frame: frame); wantsLayer = true
    effectView.blendingMode = .behindWindow; effectView.material = .underWindowBackground; effectView.state = .active
    effectView.wantsLayer = true; effectView.layer?.masksToBounds = true
    addSubview(effectView); addSubview(cardView)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
  func update(_ p: WidgetPayload) { cardView.payload = p; layout(); needsDisplay = true; cardView.needsDisplay = true }
  override func layout() {
    super.layout(); cardView.frame = bounds
    guard let p = cardView.payload else { effectView.isHidden = true; return }
    let g = cardGeometry(bounds, p)
    effectView.isHidden = !p.glass; effectView.frame = g.card; effectView.layer?.cornerRadius = g.radius
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let p = cardView.payload, let ctx = NSGraphicsContext.current?.cgContext else { return }
    let g = cardGeometry(bounds, p); guard g.shadowPad > 0.5 else { return }
    let path = CGPath(roundedRect: g.card, cornerWidth: g.radius, cornerHeight: g.radius, transform: nil)
    ctx.saveGState(); ctx.addRect(bounds); ctx.addPath(path); ctx.clip(using: .evenOdd)
    let color = NSColor.black.withAlphaComponent(min(max(CGFloat(p.shadowOpacity), 0), 1)).cgColor
    ctx.setShadow(offset: CGSize(width: 0, height: -max(1, g.blur * 0.16)), blur: g.blur, color: color)
    ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath(); ctx.restoreGState()
  }
}

final class DesktopWidgetHost {
  private final class Entry {
    let id: String; let panel: DesktopWidgetPanel; let container: DesktopWidgetContainerView
    var renderHash = "", layer = "desktop_bottom", x = 0, y = 0, width = 0, height = 0
    var dpiScale = 1.0, locked = false, clickThrough = false, suppressMove = false
    var moveObserver: NSObjectProtocol?; var moveDebounce: DispatchWorkItem?
    init(_ id: String, _ p: DesktopWidgetPanel, _ c: DesktopWidgetContainerView) { self.id = id; panel = p; container = c }
  }

  private var channel: FlutterMethodChannel?
  private var entries: [String: Entry] = [:]

  init(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "still/desktop_widgets", binaryMessenger: messenger)
    channel = ch
    ch.setMethodCallHandler { [weak self] call, result in self?.handleMethodCall(call, result: result) }
  }
  deinit { channel?.setMethodCallHandler(nil); channel = nil; clearAll() }

  func notifyDisplaysChanged() { channel?.invokeMethod("displaysMetricsChanged", arguments: ["monitors": Self.enumerateMonitors()]) }
  func clearAll() { entries.values.forEach(destroy); entries.removeAll() }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "capabilities":
      result(["supported": true, "backend": "macos_nswindow_appkit", "surfaces": ["in_app", "desktop"],
              "supportsClickThrough": true, "supportsLayers": ["desktop_bottom", "normal", "always_on_top"],
              "supportsGlass": true, "glassMode": "nsvisualeffect_tint", "monitors": Self.enumerateMonitors()])
    case "syncWidgets":
      guard let widgets = (call.arguments as? [String: Any])?["widgets"] as? [Any] ?? (call.arguments as? [Any]) else {
        result(FlutterError(code: "invalid_arguments", message: "Expected a widgets list", details: nil)); return
      }
      syncWidgets(widgets); result(nil)
    case "removeWidget":
      guard let id = (call.arguments as? [String: Any])?["id"] as? String ?? (call.arguments as? String), !id.isEmpty else {
        result(FlutterError(code: "invalid_arguments", message: "Expected a widget id", details: nil)); return
      }
      if let e = entries.removeValue(forKey: id) { destroy(e) }
      result(nil)
    case "clearAll": clearAll(); result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func syncWidgets(_ widgets: [Any]) {
    var active = Set<String>()
    for item in widgets {
      guard let map = item as? [String: Any], let p = parsePayload(map) else { continue }
      active.insert(p.id)
      let isNew = entries[p.id] == nil
      let e: Entry; if let cur = entries[p.id] { e = cur } else { e = createEntry(p); entries[p.id] = e }
      let sameVis = !isNew && !p.renderHash.isEmpty && e.renderHash == p.renderHash
        && e.width == p.width && e.height == p.height && abs(e.dpiScale - p.dpiScale) < 0.001
      if sameVis && e.x == p.x && e.y == p.y && e.layer == p.layer && e.locked == p.locked && e.clickThrough == p.clickThrough { continue }
      e.renderHash = p.renderHash; e.layer = p.layer; e.x = p.x; e.y = p.y
      e.width = p.width; e.height = p.height; e.dpiScale = p.dpiScale; e.locked = p.locked; e.clickThrough = p.clickThrough
      e.suppressMove = true; e.panel.setFrame(Self.appKitFrame(p), display: !sameVis); e.suppressMove = false
      e.panel.level = Self.windowLevel(p.layer); e.panel.ignoresMouseEvents = p.clickThrough
      e.panel.isMovableByWindowBackground = !p.locked && !p.clickThrough
      if !sameVis { e.container.update(p) }
      e.panel.orderFrontRegardless()
    }
    for id in Array(entries.keys) where !active.contains(id) { if let e = entries.removeValue(forKey: id) { destroy(e) } }
  }

  private func createEntry(_ p: WidgetPayload) -> Entry {
    let frame = Self.appKitFrame(p)
    let panel = DesktopWidgetPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
    panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    let container = DesktopWidgetContainerView(frame: NSRect(origin: .zero, size: frame.size))
    panel.contentView = container
    let e = Entry(p.id, panel, container)
    e.moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
      self?.scheduleMoveEmit(p.id)
    }
    return e
  }

  private func destroy(_ e: Entry) {
    e.moveDebounce?.cancel(); e.moveDebounce = nil
    if let obs = e.moveObserver { NotificationCenter.default.removeObserver(obs) }
    e.moveObserver = nil; e.panel.orderOut(nil); e.panel.close()
  }
  private func scheduleMoveEmit(_ id: String) {
    guard let e = entries[id], !e.suppressMove, !e.locked, !e.clickThrough else { return }
    e.moveDebounce?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, let cur = self.entries[id], !cur.suppressMove, !cur.locked, !cur.clickThrough else { return }
      if NSEvent.pressedMouseButtons != 0 { self.scheduleMoveEmit(id); return }
      guard let (monId, x, y) = Self.movedPosition(cur.panel) else { return }
      cur.x = x; cur.y = y
      self.channel?.invokeMethod("widgetMoved", arguments: ["id": id, "monitorId": monId, "x": x, "y": y])
    }
    e.moveDebounce = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  private static func windowLevel(_ layer: String) -> NSWindow.Level {
    if layer == "always_on_top" { return .floating }
    if layer == "normal" { return .normal }
    return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
  }
  private static func screenId(_ screen: NSScreen, index: Int) -> String {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { "display_\($0.uint32Value)" } ?? "display_\(index)"
  }
  private static func primaryScreen(_ screens: [NSScreen]) -> NSScreen? {
    screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
  }
  private static func enumerateMonitors() -> [[String: Any]] {
    let screens = NSScreen.screens; guard let primary = primaryScreen(screens) else { return [] }
    let ph = primary.frame.height
    // AppKit frames share one global logical point coordinate space across all
    // displays, even in mixed-DPI (Retina + 1x) layouts. Report logical coordinates
    // with dpiScale = 1.0 so monitors never overlap or leave phantom gaps and
    // NSWindow.setFrame / widgetMoved round-trip losslessly across screens.
    return screens.enumerated().map { idx, s in
      let f = s.frame, vf = s.visibleFrame, id = screenId(s, index: idx)
      let isPrimary = (s == primary)
      return [
        "id": id, "name": s.localizedName.isEmpty ? id : s.localizedName,
        "left": Int(f.minX.rounded()), "top": Int((ph - f.maxY).rounded()),
        "width": Int(f.width.rounded()), "height": Int(f.height.rounded()),
        "workLeft": Int(vf.minX.rounded()), "workTop": Int((ph - vf.maxY).rounded()),
        "workWidth": Int(vf.width.rounded()), "workHeight": Int(vf.height.rounded()),
        "dpiScale": 1.0, "primary": isPrimary, "isPrimary": isPrimary,
      ]
    }
  }
  private static func appKitFrame(_ p: WidgetPayload) -> NSRect {
    let ph = primaryScreen(NSScreen.screens)?.frame.height ?? 1080
    let sc = CGFloat(min(max(p.dpiScale, 0.5), 4))
    let w = max(1, CGFloat(p.width) / sc), h = max(1, CGFloat(p.height) / sc)
    return NSRect(x: CGFloat(p.x) / sc, y: ph - CGFloat(p.y) / sc - h, width: w, height: h)
  }
  private static func movedPosition(_ window: NSWindow) -> (String, Int, Int)? {
    let screens = NSScreen.screens; guard let primary = primaryScreen(screens) else { return nil }
    let f = window.frame, center = NSPoint(x: f.midX, y: f.midY)
    let idx = screens.firstIndex(where: { $0.frame.contains(center) }) ?? window.screen.flatMap { screens.firstIndex(of: $0) } ?? 0
    let s = screens[idx]
    return (screenId(s, index: idx), Int(f.minX.rounded()), Int((primary.frame.height - f.maxY).rounded()))
  }
}
