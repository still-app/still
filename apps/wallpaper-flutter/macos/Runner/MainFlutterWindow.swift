import Cocoa
import FlutterMacOS
import Network
import UniformTypeIdentifiers

class MainFlutterWindow: NSWindow, NSDraggingDestination {
  private var windowChannel: FlutterMethodChannel?
  private var desktopWidgetHost: DesktopWidgetHost?
  private(set) var ownsDataSession = false
  private let networkMonitor = NWPathMonitor()
  private var networkType = "unknown"
  private var backgroundLaunchPending = CommandLine.arguments.contains("--background")
  private var lastReportedVisibility: Bool?
  private var externalCommandsReady = false
  private var externalCommandsClosed = false
  private var queuedExternalCommands: [ExternalCommand] = []
  private var queuedExternalBytes = 0
  private var activeExternalCommands: [UUID: ExternalCommand] = [:]
  private var externalCommandFailures = 0
  private var externalCommandDrains: [UUID: (FlutterResult, Int, Timer)] = [:]

  private final class ExternalCommand {
    let id = UUID()
    let arguments: [String]
    private var completion: ((Error?) -> Void)?

    init(_ arguments: [String], completion: @escaping (Error?) -> Void) {
      self.arguments = arguments
      self.completion = completion
    }

    func finish(_ error: Error?) {
      let callback = completion
      completion = nil
      callback?(error)
    }
  }

  override func awakeFromNib() {
    networkMonitor.pathUpdateHandler = { [weak self] path in
      let type = path.status != .satisfied ? "offline" : path.usesInterfaceType(.wifi) ? "wifi" : "other"
      DispatchQueue.main.async { [weak self] in self?.networkType = type }
    }
    networkMonitor.start(queue: DispatchQueue(label: "com.still.app.network"))
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.isMovableByWindowBackground = true
    self.standardWindowButton(.closeButton)?.isHidden = true
    self.standardWindowButton(.miniaturizeButton)?.isHidden = true
    self.standardWindowButton(.zoomButton)?.isHidden = true
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    if backgroundLaunchPending {
      self.alphaValue = 0
    }

    let registrar = flutterViewController.registrar(forPlugin: "StillWindowControl")
    self.desktopWidgetHost = DesktopWidgetHost(messenger: registrar.messenger)
    let windowChannel = FlutterMethodChannel(
      name: "com.still.app/window",
      binaryMessenger: registrar.messenger)
    self.windowChannel = windowChannel
    windowChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }
      switch call.method {
      case "claimDataRoot":
        guard let options = call.arguments as? [String: Any],
              let root = options["dataRoot"] as? String,
              root.hasPrefix("/"), !root.contains("\0") else {
          result(FlutterError(code: "instance_claim_failed", message: "Expected an absolute data root", details: nil))
          return
        }
        // macOS application ownership is managed by Launch Services. This
        // marks the point before Dart constructs any business data services.
        self.ownsDataSession = true
        result(true)
        return
      case "show":
        self.showWindow()
      case "applicationReady":
        self.externalCommandsReady = true
        self.waitForExternalCommands(result)
        let queued = self.queuedExternalCommands
        self.queuedExternalCommands.removeAll()
        self.queuedExternalBytes = 0
        for command in queued { self.deliverExternalCommand(command) }
        self.finishExternalCommandDrains()
        return
      case "setDataMaintenance":
        guard let closed = call.arguments as? Bool else {
          self.externalCommandsClosed = true
          result(FlutterError(code: "invalid_maintenance_value", message: "Expected a maintenance boolean", details: nil))
          return
        }
        self.externalCommandsClosed = true
        if closed {
          self.waitForExternalCommands(result)
        } else if !self.externalCommandsReady || !self.externalCommandDrains.isEmpty
          || !self.activeExternalCommands.isEmpty || !self.queuedExternalCommands.isEmpty {
          result(FlutterError(code: "data_maintenance_failed", message: "External commands are not ready or still being processed", details: nil))
        } else {
          self.externalCommandsClosed = false
          result(nil)
        }
        return
      case "minimize":
        self.miniaturize(nil)
      case "toggleMaximize":
        self.zoom(nil)
      case "close":
        self.orderOut(nil)
        self.syncWindowVisibility()
      case "quit":
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
          (NSApp.delegate as? AppDelegate)?.requestQuit()
        }
      case "setLocale":
        (NSApp.delegate as? AppDelegate)?.setTrayLanguage(call.arguments as? String)
      case "updateTrayTooltip":
        guard let tooltip = call.arguments as? String else {
          result(FlutterError(
            code: "invalid_tooltip",
            message: "Expected a tooltip string",
            details: nil))
          return
        }
        (NSApp.delegate as? AppDelegate)?.updateTrayTooltip(tooltip)
      case "updateTrayMenu":
        guard let items = call.arguments as? [[String: Any]] else {
          result(FlutterError(
            code: "invalid_tray_menu",
            message: "Expected a tray menu list",
            details: nil))
          return
        }
        (NSApp.delegate as? AppDelegate)?.updateTrayMenu(items)
      case "trimWorkingSet":
        break
      case "isLaunchAtStartupEnabled":
        guard let options = call.arguments as? [String: Any],
              let dataRoot = options["dataRoot"] as? String,
              let delegate = NSApp.delegate as? AppDelegate else {
          result(FlutterError(
            code: "invalid_startup_value",
            message: "Expected an absolute startup data root",
            details: nil))
          return
        }
        do {
          result(try delegate.isLaunchAtStartupEnabled(dataRoot: dataRoot))
        } catch {
          result(FlutterError(
            code: "startup_update_failed",
            message: error.localizedDescription,
            details: nil))
        }
        return
      case "setLaunchAtStartupEnabled":
        guard let options = call.arguments as? [String: Any],
              let enabled = options["enabled"] as? Bool,
              let dataRoot = options["dataRoot"] as? String,
              let delegate = NSApp.delegate as? AppDelegate else {
          result(FlutterError(
            code: "invalid_startup_value",
            message: "Expected a startup value and absolute data root",
            details: nil))
          return
        }
        do {
          try delegate.setLaunchAtStartupEnabled(enabled, dataRoot: dataRoot)
          result(nil)
        } catch {
          result(FlutterError(
            code: "startup_update_failed",
            message: error.localizedDescription,
            details: nil))
        }
        return
      case "startDrag":
        if let event = NSApp.currentEvent {
          self.performDrag(with: event)
        }
      case "pickImages":
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = true
        panel.allowedContentTypes = ["jpg", "jpeg", "png", "webp"].compactMap {
          UTType(filenameExtension: $0)
        }
        if panel.runModal() == .OK {
          result(panel.urls.map(\.path))
        } else {
          result([])
        }
        return
      case "pickDirectory":
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        result(panel.runModal() == .OK ? panel.url?.path : nil)
        return
      case "pickFile", "saveFile":
        guard let options = call.arguments as? [String: Any],
              let extensions = options["extensions"] as? [String],
              extensions.allSatisfy({ $0.range(of: "^[A-Za-z0-9]+$", options: .regularExpression) != nil }) else {
          result(FlutterError(
            code: "invalid_file_options",
            message: "Expected file extensions without dots",
            details: nil))
          return
        }
        let panel: NSSavePanel
        if call.method == "pickFile" {
          let open = NSOpenPanel()
          open.canChooseFiles = true
          open.canChooseDirectories = false
          open.allowsMultipleSelection = false
          open.resolvesAliases = true
          panel = open
        } else {
          let save = NSSavePanel()
          save.canCreateDirectories = true
          if let suggestedName = options["suggestedName"] as? String {
            save.nameFieldStringValue = URL(fileURLWithPath: suggestedName).lastPathComponent
          }
          panel = save
        }
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        if let title = options["title"] as? String { panel.title = title }
        result(panel.runModal() == .OK ? panel.url?.path : nil)
        return
      case "openExternal":
        guard let uri = call.arguments as? String else {
          result(FlutterError(
            code: "invalid_uri",
            message: "Expected a source URI string",
            details: nil))
          return
        }
        let url: URL?
        if uri.hasPrefix("file://") {
          if let parsed = URL(string: uri), parsed.isFileURL {
            url = parsed
          } else {
            let rawPath = String(uri.dropFirst("file://".count))
            url = URL(fileURLWithPath: rawPath.removingPercentEncoding ?? rawPath)
          }
        } else {
          url = URL(string: uri)
        }
        guard let url else {
          result(FlutterError(
            code: "invalid_uri",
            message: "The source URI is invalid",
            details: nil))
          return
        }
        result(NSWorkspace.shared.open(url))
        return
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }

    let platformChannel = FlutterMethodChannel(
      name: "com.still.app/platform",
      binaryMessenger: registrar.messenger)
    platformChannel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "networkType":
        result(self?.networkType ?? "unknown")
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    NSWorkspace.shared.notificationCenter.addObserver(
      self,
      selector: #selector(systemDidWake(_:)),
      name: NSWorkspace.didWakeNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(displaysDidChange(_:)),
      name: NSApplication.didChangeScreenParametersNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(windowVisibilityDidChange(_:)),
      name: NSWindow.didMiniaturizeNotification,
      object: self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(windowVisibilityDidChange(_:)),
      name: NSWindow.didDeminiaturizeNotification,
      object: self)

    registerForDraggedTypes([.fileURL])

    super.awakeFromNib()
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    guard sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: options) else {
      return []
    }
    return .copy
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
      return false
    }
    let paths = urls.filter(\.isFileURL).map(\.path).filter { !$0.isEmpty }.prefix(1024)
    guard !paths.isEmpty else { return false }
    return forwardExternalCommand(["--"] + paths) { _ in }
  }

  @objc private func systemDidWake(_ notification: Notification) {
    windowChannel?.invokeMethod("systemWake", arguments: nil)
  }

  func invokeTrayAction(_ action: String) {
    windowChannel?.invokeMethod("trayAction", arguments: action)
  }

  private var isWindowEffectivelyVisible: Bool {
    !backgroundLaunchPending && isVisible && !isMiniaturized
  }

  private func syncWindowVisibility() {
    notifyWindowVisibility(isWindowEffectivelyVisible)
  }

  func notifyWindowVisibility(_ visible: Bool) {
    if lastReportedVisibility == visible { return }
    lastReportedVisibility = visible
    windowChannel?.invokeMethod("windowVisibilityChanged", arguments: ["visible": visible])
  }

  @objc private func windowVisibilityDidChange(_ notification: Notification) {
    guard !backgroundLaunchPending else { return }
    syncWindowVisibility()
  }

  func prepareToQuit(_ completion: @escaping (Error?) -> Void) {
    desktopWidgetHost?.clearAll()
    guard let windowChannel else {
      completion(NSError(domain: "com.still.app.shutdown", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "The data-session shutdown channel is unavailable."]))
      return
    }
    windowChannel.invokeMethod("prepareToQuit", arguments: nil) { response in
      // terminateLater runs AppKit's modal run-loop mode, which does not drain
      // DispatchQueue.main. Schedule both success and failure in that mode,
      // after the Flutter reply callback has unwound.
      RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
        if let error = response as? FlutterError {
          completion(NSError(domain: "com.still.app.shutdown", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "\(error.code): \(error.message ?? "Could not finish saving data")"]))
        } else if (response as AnyObject?) === FlutterMethodNotImplemented {
          completion(NSError(domain: "com.still.app.shutdown", code: 3,
            userInfo: [NSLocalizedDescriptionKey: "The data-session shutdown handler is unavailable."]))
        } else {
          completion(nil)
        }
      }
    }
  }

  @objc private func displaysDidChange(_ notification: Notification) {
    windowChannel?.invokeMethod("displaysChanged", arguments: nil)
    desktopWidgetHost?.notifyDisplaysChanged()
  }

  @discardableResult
  func forwardExternalCommand(
    _ arguments: [String], completion: @escaping (Error?) -> Void
  ) -> Bool {
    guard !externalCommandsClosed else {
      completion(externalCommandError(1, "Still is maintaining its data. These files were not imported; try again when maintenance finishes."))
      return false
    }
    let bytes = arguments.reduce(0) { $0 + $1.utf8.count }
    guard arguments.count <= 1024, bytes <= 256 * 1024,
          !arguments.contains(where: { $0.contains("\0") }),
          queuedExternalCommands.count + activeExternalCommands.count < 64,
          externalCommandsReady || queuedExternalBytes + bytes <= 256 * 1024 else {
      completion(externalCommandError(2, "Still cannot accept this file request. Try again with fewer files after the current requests finish."))
      return false
    }
    let command = ExternalCommand(arguments, completion: completion)
    if externalCommandsReady {
      deliverExternalCommand(command)
    } else {
      queuedExternalCommands.append(command)
      queuedExternalBytes += bytes
    }
    return true
  }

  private func deliverExternalCommand(_ command: ExternalCommand) {
    guard let windowChannel else {
      externalCommandFailures += 1
      externalCommandsClosed = true
      command.finish(externalCommandError(3, "Still could not deliver the file request. Reopen the application and try again."))
      finishExternalCommandDrains()
      return
    }
    activeExternalCommands[command.id] = command
    windowChannel.invokeMethod("externalCommand", arguments: command.arguments) { [weak self] response in
      RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
        guard let self else {
          command.finish(NSError(domain: "com.still.app.external-command", code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Still closed before the file request completed."]))
          return
        }
        let failed = response is FlutterError
          || (response as AnyObject?) === FlutterMethodNotImplemented
        if failed {
          self.externalCommandFailures += 1
          self.externalCommandsClosed = true
        }
        self.activeExternalCommands.removeValue(forKey: command.id)
        command.finish(failed ? self.externalCommandError(4, "Still could not complete this file import. Check the application and retry.") : nil)
        self.finishExternalCommandDrains()
      }
    }
  }

  private func waitForExternalCommands(_ result: @escaping FlutterResult) {
    guard !externalCommandsReady || !queuedExternalCommands.isEmpty || !activeExternalCommands.isEmpty else {
      result(nil)
      return
    }
    let id = UUID()
    let timeout = Timer(timeInterval: 15, repeats: false) { [weak self] _ in
      guard let self, let request = self.externalCommandDrains.removeValue(forKey: id) else { return }
      self.externalCommandsClosed = true
      request.0(FlutterError(code: "data_maintenance_failed", message: "External commands did not finish; file reception remains closed", details: nil))
    }
    externalCommandDrains[id] = (result, externalCommandFailures, timeout)
    for mode in [RunLoop.Mode.default, .modalPanel, .eventTracking] {
      RunLoop.main.add(timeout, forMode: mode)
    }
  }

  private func finishExternalCommandDrains() {
    guard externalCommandsReady, queuedExternalCommands.isEmpty, activeExternalCommands.isEmpty else { return }
    let requests = Array(externalCommandDrains.values)
    externalCommandDrains.removeAll()
    for request in requests {
      request.2.invalidate()
      if request.1 != externalCommandFailures {
        externalCommandsClosed = true
        request.0(FlutterError(code: "data_maintenance_failed", message: "A queued file import failed; file reception remains closed", details: nil))
      } else {
        request.0(nil)
      }
    }
  }

  private func externalCommandError(_ code: Int, _ message: String) -> Error {
    NSError(domain: "com.still.app.external-command", code: code,
      userInfo: [NSLocalizedDescriptionKey: message])
  }

  func showWindow() {
    backgroundLaunchPending = false
    alphaValue = 1
    if isMiniaturized { deminiaturize(nil) }
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    syncWindowVisibility()
  }

  func finishBackgroundLaunch() {
    guard backgroundLaunchPending else { return }
    backgroundLaunchPending = false
    orderOut(nil)
    alphaValue = 1
    syncWindowVisibility()
  }

  deinit {
    desktopWidgetHost?.clearAll()
    let error = externalCommandError(3, "Still closed before the file request completed.")
    for command in queuedExternalCommands { command.finish(error) }
    for command in activeExternalCommands.values { command.finish(error) }
    for request in externalCommandDrains.values {
      request.2.invalidate()
      request.0(FlutterError(code: "external_command_closed", message: "The application closed before file reception drained", details: nil))
    }
    networkMonitor.cancel()
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    NotificationCenter.default.removeObserver(self)
  }
}
