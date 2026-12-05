import Cocoa
import FlutterMacOS

@objc(StillApplication)
class StillApplication: NSApplication {
  override func terminate(_ sender: Any?) {
    // AppKit can bypass applicationShouldTerminate for a second terminate()
    // while terminateLater is pending. Guard even OS Apple-event requests.
    guard (delegate as? AppDelegate)?.quitRequestPending != true else { return }
    super.terminate(sender)
  }
}

@main
class AppDelegate: FlutterAppDelegate {
  fileprivate var quitRequestPending = false
  private var quitErrorAlert: NSAlert?

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if quitRequestPending { return .terminateLater }
    guard let window = sender.windows.first(where: { $0 is MainFlutterWindow }) as? MainFlutterWindow,
          window.ownsDataSession else { return .terminateNow }
    quitRequestPending = true
    window.prepareToQuit { [weak self, weak sender] error in
      guard let self, let sender else { return }
      self.quitRequestPending = false
      if let error {
        sender.reply(toApplicationShouldTerminate: false)
        guard self.quitErrorAlert == nil else { return }
        let chinese = self.trayLanguage?.hasPrefix("zh")
          ?? (Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = chinese ? "暂未退出 Still" : "Still is still running"
        alert.informativeText = (chinese
          ? "数据尚未安全保存。请稍后再次退出。\n\n"
          : "Data could not be saved safely. Try quitting again.\n\n") + error.localizedDescription
        alert.addButton(withTitle: chinese ? "知道了" : "OK")
        self.quitErrorAlert = alert
        window.showWindow()
        alert.beginSheetModal(for: window) { [weak self] _ in self?.quitErrorAlert = nil }
      } else {
        sender.reply(toApplicationShouldTerminate: true)
      }
    }
    return .terminateLater
  }
  private var statusItem: NSStatusItem?
  private var externalCommandAlert: NSAlert?
  private var trayLanguage: String?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    // NSApplication may treat a second terminate() while terminateLater is
    // pending as an immediate termination. Route menu/Cmd-Q through our guard.
    if let menu = NSApp.mainMenu { routeQuitActions(in: menu) }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      let trayImage = NSImage(named: "TrayIcon")
      trayImage?.isTemplate = true
      item.button?.image = trayImage ?? NSImage(
        systemSymbolName: "photo.on.rectangle",
        accessibilityDescription: "Still")
    item.button?.toolTip = "Still"
    let menu = NSMenu()
    let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    let openItem = NSMenuItem(
      title: chinese ? "打开 Still" : "Open Still",
      action: #selector(showMainWindow),
      keyEquivalent: "")
    openItem.target = self
    menu.addItem(openItem)
    menu.addItem(.separator())

    let nextItem = NSMenuItem(
      title: chinese ? "下一张壁纸" : "Next Wallpaper",
      action: #selector(trayNextWallpaper),
      keyEquivalent: "")
    nextItem.target = self
    menu.addItem(nextItem)

    let toggleItem = NSMenuItem(
      title: chinese ? "开始 / 暂停轮换" : "Start / Pause Rotation",
      action: #selector(trayTogglePlayback),
      keyEquivalent: "")
    toggleItem.target = self
    menu.addItem(toggleItem)

    let favoriteItem = NSMenuItem(
      title: chinese ? "收藏当前壁纸" : "Favorite Current",
      action: #selector(trayFavoriteCurrent),
      keyEquivalent: "")
    favoriteItem.target = self
    menu.addItem(favoriteItem)

    menu.addItem(.separator())
    let quitItem = NSMenuItem(
      title: chinese ? "退出 Still" : "Quit Still",
      action: #selector(quitApplication),
      keyEquivalent: "q")
    quitItem.target = self
    menu.addItem(quitItem)
    item.menu = menu
    statusItem = item
    if CommandLine.arguments.contains("--background") {
      DispatchQueue.main.async {
        for case let window as MainFlutterWindow in NSApp.windows {
          window.finishBackgroundLaunch()
        }
      }
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    guard let window = sender.windows.first(where: { $0 is MainFlutterWindow }) as? MainFlutterWindow else {
      return true
    }
    if !flag || !window.isVisible || window.isMiniaturized || !window.occlusionState.contains(.visible) {
      window.showWindow()
    }
    return true
  }

  override func application(_ sender: NSApplication, openFiles filenames: [String]) {
    forwardExternalCommand(filenames) { error in
      sender.reply(toOpenOrPrint: error == nil ? .success : .failure)
    }
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    forwardExternalCommand(urls.filter(\.isFileURL).map(\.path)) { _ in }
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  @objc private func showMainWindow() {
    (NSApp.windows.first { $0 is MainFlutterWindow } as? MainFlutterWindow)?.showWindow()
  }

  @objc private func trayNextWallpaper() {
    (NSApp.windows.first { $0 is MainFlutterWindow } as? MainFlutterWindow)?.invokeTrayAction("next_wallpaper")
  }

  @objc private func trayTogglePlayback() {
    (NSApp.windows.first { $0 is MainFlutterWindow } as? MainFlutterWindow)?.invokeTrayAction("toggle_playback")
  }

  @objc private func trayFavoriteCurrent() {
    (NSApp.windows.first { $0 is MainFlutterWindow } as? MainFlutterWindow)?.invokeTrayAction("favorite_current")
  }

  private func forwardExternalCommand(
    _ arguments: [String], completion: @escaping (Error?) -> Void
  ) {
    guard !arguments.isEmpty else {
      showMainWindow()
      completion(nil)
      return
    }
    guard let window = NSApp.windows.first(where: { $0 is MainFlutterWindow }) as? MainFlutterWindow else {
      let error = NSError(domain: "com.still.app.external-command", code: 3,
        userInfo: [NSLocalizedDescriptionKey: "Still is not ready to accept files."])
      completion(error)
      presentExternalCommandError(error)
      return
    }
    let accepted = window.forwardExternalCommand(arguments) { [weak self] error in
      completion(error)
      if let error { self?.presentExternalCommandError(error) }
    }
    if accepted { window.showWindow() }
  }

  private func presentExternalCommandError(_ error: Error) {
    guard externalCommandAlert == nil else { return }
    let chinese = trayLanguage?.hasPrefix("zh")
      ?? (Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true)
    let code = (error as NSError).code
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = chinese ? "未能导入文件" : "Files were not imported"
    if code == 1 {
      alert.informativeText = chinese
        ? "Still 正在维护数据，本次文件请求没有被接收。请在维护结束后重新打开这些文件。"
        : "Still is maintaining its data and did not accept this request. Open these files again after maintenance finishes."
    } else if code == 2 {
      alert.informativeText = chinese
        ? "当前文件请求过多或批次过大，本次请求没有被接收。请稍后分批重试。"
        : "There are too many pending files or this batch is too large. This request was not accepted; try again in smaller batches."
    } else {
      alert.informativeText = chinese
        ? "本次文件导入没有完成。请检查应用中的状态，然后重试；文件不会在数据恢复后自动导入。"
        : "This file import did not finish. Check the application and try again; the files will not be imported automatically after a data restore."
    }
    alert.addButton(withTitle: chinese ? "知道了" : "OK")
    externalCommandAlert = alert
    if let window = NSApp.windows.first(where: { $0 is MainFlutterWindow }) as? MainFlutterWindow {
      window.showWindow()
      alert.beginSheetModal(for: window) { [weak self] _ in
        self?.externalCommandAlert = nil
      }
    } else {
      alert.runModal()
      externalCommandAlert = nil
    }
  }

  @objc private func quitApplication() {
    requestQuit()
  }

  func requestQuit() {
    guard !quitRequestPending else { return }
    NSApp.terminate(nil)
  }

  private func routeQuitActions(in menu: NSMenu) {
    for item in menu.items {
      if item.action == #selector(NSApplication.terminate(_:)) {
        item.target = self
        item.action = #selector(quitApplication)
      }
      if let submenu = item.submenu { routeQuitActions(in: submenu) }
    }
  }

  func setTrayLanguage(_ language: String?) {
    trayLanguage = language
  }

  func updateTrayMenu(_ rawItems: [[String: Any]]) {
    guard let menu = statusItem?.menu else { return }
    menu.removeAllItems()
    populateMenu(menu, with: rawItems)
  }

  private func traySymbolImage(for iconName: String?) -> NSImage? {
    guard #available(macOS 11.0, *), let iconName, !iconName.isEmpty else {
      return nil
    }
    let symbol: String? = switch iconName {
    case "open": "macwindow"
    case "wallpaper": "photo"
    case "status_active": "square.fill"
    case "status_paused": "square"
    case "next": "forward.end"
    case "play": "play"
    case "pause": "pause"
    case "star_outline": "star"
    case "star_filled": "star.fill"
    case "source_link": "arrow.up.right.square"
    case "widgets": "square.grid.2x2"
    case "plugins": "puzzlepiece.extension"
    case "navigation": "safari"
    case "quit": "power"
    default: nil
    }
    guard let symbol,
          let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else {
      return nil
    }
    image.isTemplate = true
    return image
  }

  private func populateMenu(_ menu: NSMenu, with rawItems: [[String: Any]]) {
    for raw in rawItems {
      let kind = raw["kind"] as? String ?? "item"
      if kind == "separator" {
        menu.addItem(.separator())
        continue
      }
      let title = raw["label"] as? String ?? ""
      let actionId = raw["id"] as? String ?? ""
      let icon = raw["icon"] as? String
      let enabled = (raw["enabled"] as? Bool) ?? true
      let checked = (raw["checked"] as? Bool) ?? false
      let isDefault = (raw["default"] as? Bool) ?? false
      if kind == "submenu", let subItems = raw["items"] as? [[String: Any]], !subItems.isEmpty {
        let parentItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parentItem.isEnabled = enabled
        parentItem.image = traySymbolImage(for: icon)
        let subMenu = NSMenu()
        populateMenu(subMenu, with: subItems)
        parentItem.submenu = subMenu
        menu.addItem(parentItem)
        continue
      }
      let item = NSMenuItem(
        title: title,
        action: (kind == "header" || !enabled) ? nil : #selector(handleDynamicTrayItem(_:)),
        keyEquivalent: "")
      item.target = self
      item.representedObject = actionId
      item.isEnabled = enabled && kind != "header"
      item.image = traySymbolImage(for: icon)
      item.state = checked ? .on : .off
      if isDefault {
        let boldFont = NSFontManager.shared.convert(
          NSFont.menuFont(ofSize: 0),
          toHaveTrait: .boldFontMask)
        item.attributedTitle = NSAttributedString(
          string: title,
          attributes: [.font: boldFont])
      }
      menu.addItem(item)
    }
  }

  @objc private func handleDynamicTrayItem(_ sender: NSMenuItem) {
    guard let actionId = sender.representedObject as? String else { return }
    if actionId == "open_window" {
      showMainWindow()
      return
    }
    if actionId == "quit" {
      requestQuit()
      return
    }
    (NSApp.windows.first { $0 is MainFlutterWindow } as? MainFlutterWindow)?.invokeTrayAction(actionId)
  }

  func updateTrayTooltip(_ tooltip: String) {
    statusItem?.button?.toolTip = tooltip.isEmpty ? "Still" : tooltip
  }

  func isLaunchAtStartupEnabled(dataRoot: String) throws -> Bool {
    let expected = try startupArguments(dataRoot: dataRoot)
    guard let document = try? Data(contentsOf: launchAgentURL),
          let value = try? PropertyListSerialization.propertyList(
            from: document,
            options: [],
            format: nil) as? [String: Any],
          let arguments = value["ProgramArguments"] as? [String]
    else { return false }
    guard value["RunAtLoad"] as? Bool == true else { return false }
    if arguments == expected { return true }
    if arguments == [expected[0], "--background"] {
      try setLaunchAtStartupEnabled(true, dataRoot: dataRoot)
      return true
    }
    return false
  }

  func setLaunchAtStartupEnabled(_ enabled: Bool, dataRoot: String) throws {
    let arguments = try startupArguments(dataRoot: dataRoot)
    let manager = FileManager.default
    let target = launchAgentURL
    if !enabled {
      if manager.fileExists(atPath: target.path) {
        try manager.removeItem(at: target)
      }
      return
    }
    try manager.createDirectory(
      at: target.deletingLastPathComponent(),
      withIntermediateDirectories: true)
    let value: [String: Any] = [
      "Label": startupLabel,
      "ProgramArguments": arguments,
      "RunAtLoad": true,
      "KeepAlive": false,
      "LimitLoadToSessionType": "Aqua",
    ]
    let document = try PropertyListSerialization.data(
      fromPropertyList: value,
      format: .xml,
      options: 0)
    try document.write(to: target, options: .atomic)
  }

  private func startupArguments(dataRoot: String) throws -> [String] {
    guard dataRoot.hasPrefix("/"), !dataRoot.contains("\0") else {
      throw NSError(
        domain: "com.still.app.startup",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Expected an absolute startup data root"])
    }
    guard let executable = Bundle.main.executableURL else {
      throw NSError(
        domain: "com.still.app.startup",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Could not resolve the Still executable"])
    }
    let root = URL(fileURLWithPath: dataRoot, isDirectory: true).standardizedFileURL.path
    return [executable.path, "--portable-root", root, "--background"]
  }

  private var startupLabel: String {
    "\(Bundle.main.bundleIdentifier ?? "com.still.app").launch-at-login"
  }

  private var launchAgentURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("LaunchAgents", isDirectory: true)
      .appendingPathComponent("\(startupLabel).plist", isDirectory: false)
  }
}
