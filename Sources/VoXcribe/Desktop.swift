import AppKit
import Combine
import SwiftUI

private enum Theme: String, CaseIterable {
  case light, dark, system

  var title: String {
    switch self {
    case .light: "Светлая"
    case .dark: "Тёмная"
    case .system: "Системная"
    }
  }

  var symbol: String {
    switch self {
    case .light: "sun.max"
    case .dark: "moon"
    case .system: "circle.lefthalf.filled"
    }
  }

  var appearance: NSAppearance? {
    switch self {
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    case .system: nil
    }
  }
}

extension NSToolbarItem.Identifier {
  fileprivate static let library = Self("vox.library")
  fileprivate static let importAudio = Self("vox.import")
  fileprivate static let theme = Self("vox.theme")
  fileprivate static let settings = Self("vox.settings")
  fileprivate static let update = Self("vox.update")
  fileprivate static let screenFill = Self("vox.screenFill")
}

@MainActor final class WorkspaceWindow: NSWindow {
  weak var session: Session?
  private var shadowObserver: AnyCancellable?
  private var screenFillObserver: AnyCancellable?
  private var restoreFrame: NSRect?
  var fillsScreen: Bool { restoreFrame != nil }

  // Keep the ordinary frame independent of screen changes while the window is locked.
  func setScreenFill(_ enabled: Bool) {
    if enabled {
      guard !styleMask.contains(.fullScreen), let display = screen ?? NSScreen.main else { return }
      if !fillsScreen {
        restoreFrame = frame
        styleMask.remove(.resizable)
        isMovable = false
        standardWindowButton(.zoomButton)?.isEnabled = false
        // AppKit can move the window again as it becomes visible. Recheck after
        // the event, when the window's screen and title bar have settled.
        let events = [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                      NSWindow.didBecomeKeyNotification, NSWindow.didDeminiaturizeNotification]
        screenFillObserver = Publishers.MergeMany(events.map {
          NotificationCenter.default.publisher(for: $0, object: self)
        }).receive(on: DispatchQueue.main).sink { [weak self] _ in
          guard let self, fillsScreen, !isMiniaturized else { return }
          setScreenFill(true)
        }
      }
      if frame != display.visibleFrame { setFrame(display.visibleFrame, display: true) }
    } else if let original = restoreFrame {
      screenFillObserver = nil
      styleMask.insert(.resizable)
      isMovable = true
      standardWindowButton(.zoomButton)?.isEnabled = true
      setFrame(original, display: true)
      restoreFrame = nil
    }
  }

  private var becameKeyAt: ContinuousClock.Instant?

  override func becomeKey() {
    if !isKeyWindow { becameKeyAt = .now }
    super.becomeKey()
  }

  func present(fromDock: Bool = false) {
    // A Dock click from another app can make this window key just before
    // the reopen event. Only minimize an already focused workspace.
    if fromDock, NSApp.isActive, isKeyWindow, isVisible, !isMiniaturized,
      let becameKeyAt, becameKeyAt.duration(to: .now) >= .milliseconds(250),
      isOnActiveSpace, !styleMask.contains(.fullScreen), attachedSheet == nil, NSApp.modalWindow == nil {
      performMiniaturize(nil)
      return
    }
    NSApp.activate(ignoringOtherApps: true)
    if isMiniaturized { deminiaturize(nil) }
    makeKeyAndOrderFront(nil)
  }

  func configureWindowShadows() {
    // Only sheets and auxiliary panels opt out of the system shadow.
    hasShadow = true
    shadowObserver = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
      .compactMap { $0.object as? NSWindow }
      .sink { window in
        if window.isSheet || (window is NSPanel && !(window is RecorderWidgetPanel)) {
          window.hasShadow = false
        }
      }
  }

  // A sheet may appear while another application has focus, without becoming key.
  override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
    sheetWindow.hasShadow = false
    super.beginSheet(sheetWindow, completionHandler: handler)
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53, event.window === self,
      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
      attachedSheet == nil, NSApp.modalWindow == nil, let session,
      session.recordings.pendingTrash == nil,
      !session.recordings.confirm, session.recordings.editing?.splitPlan == nil,
      (firstResponder as? NSTextView)?.hasMarkedText() != true
    {
      if event.isARepeat { return }
      if handleEscape(session) { return }
    }
    super.sendEvent(event)
  }

  // Sheets, popovers and marked text get first refusal. Handle only one level per press.
  private func handleEscape(_ session: Session) -> Bool {
    let job = session.transcription
    let files = session.recordings
    if job.setup != nil {
      job.setup = nil
    } else if session.showingSettings {
      makeFirstResponder(nil)
      session.closeSettings()
    } else if files.showingLive {
      job.backToList()
    } else if let reply = job.reply, !files.multi {
      if reply.changed {
        confirmExit("Отменить правку реплики?", action: "Отменить правку", destructive: true) {
          if job.reply === reply { job.cancelReply() }
        }
      } else { job.cancelReply() }
    } else if job.inEditor {
      guard job.canReturnToProject else { return true }
      if let editor = files.editing, files.hasAudioEdits(editor.clip.id) {
        confirmExit("Сохранить монтаж перед выходом?", action: "Сохранить копию") {
          Task { await editor.save(files: files) }
        }
      } else if job.needsTranscriptSave {
        confirmExit("Сохранить расшифровку перед возвратом к проекту?",
                    action: job.resultURL == nil ? "Сохранить…" : "Сохранить копию") {
          guard job.needsTranscriptSave, job.canReturnToProject else { return }
          job.saveText()
          if !job.needsTranscriptSave { job.backToList() }
        }
      } else {
        job.backToList()
      }
    } else if files.projectFocus && !files.multi {
      files.projectFocus = false
    } else if files.search {
      files.closeSearch()
    } else if files.multi {
      if !files.merging && !files.deleting { files.chooseMany() }
    } else if session.hideLibrary {
      session.hideLibrary = false
    } else {
      return false
    }
    return true
  }

  private func confirmExit(_ question: String, action: String, destructive: Bool = false,
                           proceed: @escaping @MainActor () -> Void) {
    let alert = NSAlert()
    alert.messageText = question
    alert.addButton(withTitle: "Продолжить правку").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: action).hasDestructiveAction = destructive
    alert.beginSheetModal(for: self) { response in
      if response == .alertSecondButtonReturn { proceed() }
    }
  }
}

@MainActor final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate
{
  private let state = Session()
  private let window = WorkspaceWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1160, height: 780),
    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
  private var recorderWindow: RecorderWindow?
  private var expandedWidth: CGFloat = 1160
  private var item: NSStatusItem!
  private var host: NSHostingView<Widget>!
  private var subscriptions = Set<AnyCancellable>()
  private let importItem = NSToolbarItem(itemIdentifier: .importAudio)
  private let themeItem = NSMenuToolbarItem(itemIdentifier: .theme)
  private let settingsItem = NSToolbarItem(itemIdentifier: .settings)
  private let screenFillItem = NSToolbarItem(itemIdentifier: .screenFill)
  private var fillWorkspace = UserDefaults.standard.object(forKey: "fillWorkspace") as? Bool ?? true
  private let updateLink = NSButton()
  private var importCommand: NSMenuItem?

  func applicationDidFinishLaunching(_ notification: Notification) {
    configureTheme()
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.target = self
    item.button?.action = #selector(tray)
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    state.showRecordings = { [weak self] in self?.expandLibrary() }
    state.changeIcon = { [weak self] in self?.icon() }
    state.conference.showMain = { [weak self] in self?.showMain() }
    state.$pendingAutoStop.compactMap { $0 }.receive(on: DispatchQueue.main).sink {
      [weak self] mode in self?.askAboutAutoRecording(mode)
    }.store(in: &subscriptions)
    configureMenus()
    state.windowVisible = { [weak self] in
      self?.window.occlusionState.contains(.visible) == true
        || self?.recorderWindow?.window?.occlusionState.contains(.visible) == true
    }
    window.session = state
    window.configureWindowShadows()
    window.title = AppFooter.title
    window.isReleasedWhenClosed = false
    window.collectionBehavior = []
    window.toolbarStyle = .unified
    let bar = NSToolbar(identifier: "VoXcribe")
    bar.delegate = self
    bar.displayMode = .iconOnly
    bar.allowsUserCustomization = false
    window.toolbar = bar
    state.updates.$latest.compactMap { $0 }.sink { [weak self] in self?.showUpdateLink($0) }
      .store(in: &subscriptions)
    state.updates.checkIfDue()
    Timer.publish(every: 3600, on: .main, in: .common).autoconnect().sink { [weak self] _ in
      self?.state.updates.checkIfDue()
    }.store(in: &subscriptions)
    window.titlebarSeparatorStyle = .none
    let job = state.transcription
    job.setup = ModelSetup.firstLaunch(hasModels: job.models.contains(where: \.installed))
    host = NSHostingView(rootView: Widget(state: state))
    host.sizingOptions = []
    window.contentView = host
    window.contentMinSize = NSSize(width: 396, height: 480)
    window.setContentSize(NSSize(width: 1160, height: 780))
    window.center()
    let saved = UserDefaults.standard.double(forKey: "libraryWidth")
    if saved >= Widget.breakpoint { expandedWidth = saved }
    if let frame = UserDefaults.standard.string(forKey: "workspaceFrame") {
      window.setFrame(NSRectFromString(frame), display: false)
    } else if let frame = UserDefaults.standard.string(forKey: "frame") {
      let old = NSRectFromString(frame)
      window.setFrameTopLeftPoint(NSPoint(x: old.minX, y: old.maxY))
    }
    fitScreen()
    window.setScreenFill(fillWorkspace)
    updateImport()
    window.delegate = self
    windowDidResize(Notification(name: NSWindow.didResizeNotification))
    icon()
    showMain()
    state.recordings.resumeRenames(state.transcription)
    recorderWindow = RecorderWindow(state: state)
    DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in
      guard let self, !state.showingSettings, !state.capturing, state.transcription.canImport,
        window.attachedSheet == nil, !state.recordings.legacy.isEmpty,
        !UserDefaults.standard.bool(forKey:"migrationOffered22") else { return }
      UserDefaults.standard.set(true,forKey:"migrationOffered22")
      state.recordings.migrationSheet = true
    }
    state.$problem.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in
      if self?.state.recorderWidgetEnabled == true { self?.showMain() }
    }.store(in: &subscriptions)
    if CommandLine.arguments.contains("--connect-settings") {
      UserDefaults.standard.set(3, forKey: "settingsPage")
      openSettings()
    }
    state.$showingSettings.sink { [weak self] visible in
      if visible && self?.state.recorderWidgetEnabled == true { self?.showMain() }
      self?.settingsItem.image = NSImage(
        systemSymbolName: visible ? "gearshape.fill" : "gearshape",
        accessibilityDescription: visible ? "Закрыть настройки" : "Настройки")
      self?.settingsItem.toolTip = visible ? "Закрыть настройки (Esc)" : "Настройки (⌘,)"
    }.store(in: &subscriptions)
    state.transcription.$phase.combineLatest(state.transcription.$importing)
      .receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.updateImport()
      }.store(in: &subscriptions)
  }

  private func askAboutAutoRecording(_ mode: Session.AutoStop) {
    guard state.pendingAutoStop == mode else { return }
    showMain()
    let alert = NSAlert()
    alert.messageText = mode == .meeting ? "Выключить автозапись встреч этого сервиса?" : "Выключить автозапись?"
    alert.informativeText =
      mode == .meeting
      ? "Запись остановлена. Если оставить автозапись встречи включённой, в открытой комнате сразу начнётся новый файл."
      : "Запись остановлена. Если оставить автозапись включённой, новая запись начнётся при следующей фразе."
    alert.addButton(withTitle: "Оставить включённой")
    alert.addButton(withTitle: "Выключить")
    alert.beginSheetModal(for: window) { [weak self] response in
      self?.state.resolveAutoStop(disable: response == .alertSecondButtonReturn)
    }
  }

  private func configureMenus() {
    let menu = NSMenu()
    func section(_ title: String) -> NSMenu {
      let sub = NSMenu(title: title)
      menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = sub
      return sub
    }
    let app = section("VoXcribe")
    app.addItem(
      withTitle: "О VoXcribe", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
      keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
      .target = self
    app.addItem(.separator())
    app.addItem(
      withTitle: "Скрыть VoXcribe", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(
      withTitle: "Скрыть остальные", action: #selector(NSApplication.hideOtherApplications(_:)),
      keyEquivalent: "h"
    ).keyEquivalentModifierMask = [.command, .option]
    app.addItem(
      withTitle: "Показать все", action: #selector(NSApplication.unhideAllApplications(_:)),
      keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(
      withTitle: "Выйти из VoXcribe", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let file = section("Файл")
    file.autoenablesItems = false
    file.addItem(
      withTitle: "Показать или скрыть проекты", action: #selector(toggleLibrary), keyEquivalent: "l"
    )
    .target = self
    importCommand = file.addItem(
      withTitle: "Импорт…", action: #selector(choose), keyEquivalent: "o")
    importCommand?.target = self
    let open = file.addItem(withTitle:"Открыть папку проекта…",action:#selector(openFolder),keyEquivalent:"o")
    open.keyEquivalentModifierMask = [.command,.shift]
    open.target = self
    file.addItem(withTitle:"Найти проекты в папке…",action:#selector(scanFolders),keyEquivalent:"").target = self
    file.addItem(withTitle:"Перенести старые проекты…",action:#selector(migrateProjects),keyEquivalent:"").target = self
    file.addItem(withTitle:"Вернуть исходные записи…",action:#selector(restoreProjects),keyEquivalent:"").target = self
    file.addItem(
      withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    let edit = section("Правка")
    edit.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Повторить", action: Selector(("redo:")), keyEquivalent: "z")
      .keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    for (s, key, sel) in [
      ("Вырезать", "x", #selector(NSText.cut(_:))), ("Копировать", "c", #selector(NSText.copy(_:))),
      ("Вставить", "v", #selector(NSText.paste(_:))),
      ("Выделить всё", "a", #selector(NSText.selectAll(_:))),
    ] { edit.addItem(withTitle: s, action: sel, keyEquivalent: key) }
    let windows = section("Окно")
    windows.addItem(
      withTitle: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windows.addItem(withTitle: "Показать VoXcribe", action: #selector(showMain), keyEquivalent: "1")
      .target = self
    let widget = windows.addItem(withTitle: "Виджет записи",
      action: #selector(toggleRecorderWidget), keyEquivalent: "")
    widget.target = self
    state.$recorderWidgetEnabled.sink { enabled in
      widget.state = enabled ? .on : .off
    }.store(in: &subscriptions)
    NSApp.windowsMenu = windows
    NSApp.mainMenu = menu
  }

  @objc private func toggleRecorderWidget() {
    state.recorderWidgetEnabled.toggle()
  }

  private func configureTheme() {
    themeItem.label = "Тема"
    let menu = NSMenu(title: themeItem.label)
    for theme in Theme.allCases {
      let item = menu.addItem(withTitle: theme.title, action: #selector(chooseTheme(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = theme.rawValue
      item.image = NSImage(systemSymbolName: theme.symbol, accessibilityDescription: nil)
    }
    themeItem.menu = menu
    applyTheme(Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .system)
  }

  @objc private func chooseTheme(_ sender: NSMenuItem) {
    guard let value = sender.representedObject as? String, let theme = Theme(rawValue: value) else { return }
    UserDefaults.standard.set(value, forKey: "theme")
    applyTheme(theme)
  }

  private func applyTheme(_ theme: Theme) {
    NSApp.appearance = theme.appearance
    for item in themeItem.menu.items {
      item.state = (item.representedObject as? String) == theme.rawValue ? .on : .off
    }
    themeItem.toolTip = "Тема · \(theme.title)"
    themeItem.image = NSImage(systemSymbolName: theme.symbol, accessibilityDescription: themeItem.toolTip)
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, .importAudio, .space, .theme, .screenFill, .settings, .library]
  }
  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar) + [.update]
  }
  func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    let tool: NSToolbarItem
    switch id {
    case .update:
      tool = NSToolbarItem(itemIdentifier: id)
      tool.label = "Обновления"
      tool.view = updateLink
      tool.visibilityPriority = .high
      tool.action = #selector(openUpdates)
    case .importAudio:
      tool = importItem
      tool.label = "Импорт"
      tool.title = "Импорт"
      tool.toolTip = "Импорт аудио или видео (⌘O)"
      tool.action = #selector(choose)
    case .library:
      tool = NSToolbarItem(itemIdentifier: id)
      tool.label = "Проекты"
      tool.toolTip = "Показать или скрыть проекты (⌘L)"
      tool.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: tool.label)
      tool.visibilityPriority = .high
      tool.action = #selector(toggleLibrary)
    case .theme:
      tool = themeItem
    case .screenFill:
      tool = screenFillItem
      tool.visibilityPriority = .high
      tool.action = #selector(toggleScreenFill)
      updateScreenFillItem()
    case .settings:
      tool = settingsItem
      tool.visibilityPriority = .high
      tool.label = "Настройки"
      tool.toolTip = "Настройки (⌘,)"
      tool.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: tool.label)
      tool.action = #selector(toggleSettings)
    default: return nil
    }
    tool.target = self
    tool.isBordered = true
    tool.autovalidates = false
    return tool
  }

  private func showUpdateLink(_ release: GitHubRelease) {
    guard let bar = window.toolbar else { return }
    let index = bar.items.firstIndex { $0.itemIdentifier == .update }
    guard release.newer(than: AppFooter.version ?? "") else {
      if let index { bar.removeItem(at: index) }
      return
    }
    updateLink.isBordered = false
    updateLink.target = self
    updateLink.action = #selector(openUpdates)
    updateLink.attributedTitle = NSAttributedString(string: "↑ " + release.version, attributes: [
      .foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
      .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
    ])
    updateLink.toolTip = "Доступна версия " + release.version + " · Открыть обновления"
    updateLink.setAccessibilityLabel(updateLink.toolTip)
    updateLink.sizeToFit()
    if index == nil { bar.insertItem(withItemIdentifier: .update, at: 0) }
  }

  @objc private func openUpdates() {
    guard window.attachedSheet == nil else { return }
    UserDefaults.standard.set(SettingsView.updatesPage, forKey: "settingsPage")
    openSettings()
  }

  private func updateScreenFillItem() {
    screenFillItem.label = fillWorkspace ? "Снять фиксацию окна" : "Развернуть и закрепить окно"
    screenFillItem.toolTip = fillWorkspace
      ? "Снять фиксацию, чтобы переместить окно или изменить размер"
      : "Развернуть и закрепить окно на этом экране"
    screenFillItem.image = NSImage(systemSymbolName: fillWorkspace ? "lock.fill" : "lock.open",
      accessibilityDescription: screenFillItem.label)
  }

  @objc private func toggleScreenFill() {
    fillWorkspace.toggle()
    UserDefaults.standard.set(fillWorkspace, forKey: "fillWorkspace")
    updateScreenFillItem()
    state.hideLibrary = false
    if fillWorkspace && window.styleMask.contains(.fullScreen) {
      window.toggleFullScreen(nil)
      return
    }
    window.setScreenFill(fillWorkspace)
    fitScreen()
  }

  private func updateImport() {
    let job = state.transcription
    let available = job.importing == nil && ![Phase.running, .preparing].contains(job.phase)
    importCommand?.isEnabled = available
    importItem.isEnabled = available
  }
  private func fitScreen() {
    if window.fillsScreen {
      window.setScreenFill(true)
      return
    }
    guard let screen = window.screen ?? NSScreen.main else { return }
    let zone = screen.visibleFrame
    var f = window.frame
    f.size.width = min(f.width, zone.width)
    f.size.height = min(f.height, zone.height)
    f.origin.x = max(zone.minX, min(zone.maxX - f.width, f.minX))
    f.origin.y = max(zone.minY, min(zone.maxY - f.height, f.minY))
    if f != window.frame { window.setFrame(f, display: true) }
  }
  private func persistFrame() {
    guard !window.fillsScreen, !window.styleMask.contains(.fullScreen) else { return }
    UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: "workspaceFrame")
    if window.frame.width >= Widget.breakpoint {
      expandedWidth = window.frame.width
      UserDefaults.standard.set(expandedWidth, forKey: "libraryWidth")
    }
  }
  func windowDidResize(_ notification: Notification) {
    persistFrame()
    let small = window.frame.width < 510
    window.titleVisibility = small ? .hidden : .visible
    guard small != importItem.title.isEmpty else { return }
    importItem.title = small ? "" : "Импорт"
    importItem.image =
      small
      ? NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Импорт") : nil
  }
  func windowWillClose(_ notification: Notification) {
    state.transcription.setup = nil
    state.showingSettings = false
    state.recordings.stopPlayback()
    state.recordings.editing?.stop()
  }
  func windowDidMove(_ notification: Notification) { persistFrame() }
  func windowDidChangeScreen(_ notification: Notification) {
    if fillWorkspace && window.fillsScreen { fitScreen() }
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) { fitScreen() }
  private func expandLibrary() {
    state.closeSettings()
    guard !state.showingSettings else { return }
    state.transcription.setup = nil
    state.hideLibrary = false
    if window.frame.width < Widget.breakpoint { setWidth(expandedWidth) }
  }
  private func setWidth(_ width: CGFloat) {
    guard !window.fillsScreen else { return }
    var f = window.frame
    f.size.width = width
    window.setFrame(f, display: true)
    fitScreen()
  }
  @objc private func toggleLibrary() {
    showMain()
    if state.showingSettings || state.transcription.setup != nil {
      expandLibrary()
      return
    }
    if window.fillsScreen || window.styleMask.contains(.fullScreen) {
      state.hideLibrary.toggle()
      return
    }
    state.hideLibrary = false
    setWidth(window.frame.width < Widget.breakpoint ? expandedWidth : 426)
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    state.hideLibrary = false
    window.setScreenFill(fillWorkspace)
    persistFrame()
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    state.updates.checkIfDue()
    if !state.capturing && !state.busy { state.refresh() }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    window.present(fromDock: true)
    return false
  }
  @objc private func showMain() {
    window.present()
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    DispatchQueue.main.async { [weak self] in
      guard let self, prepareLibrary() else { return }
      for url in urls {
        do { try state.recordings.openProject(url,job:state.transcription) }
        catch { state.recordings.problem = "Выберите папку проекта VoXcribe. " + error.localizedDescription }
      }
    }
  }
  private func prepareLibrary() -> Bool {
    showMain()
    guard window.attachedSheet == nil, !state.recordings.migrating, !state.transcription.inEditor else { NSSound.beep(); return false }
    state.showingSettings = false
    state.hideLibrary = false
    state.showRecordings?()
    return true
  }
  @objc private func openFolder() { if prepareLibrary() { state.recordings.chooseProject(state.transcription) } }
  @objc private func scanFolders() { if prepareLibrary() { state.recordings.chooseProject(state.transcription,scan:true) } }
  @objc private func migrateProjects() { if prepareLibrary() { state.recordings.migrationSheet = true } }
  @objc private func restoreProjects() { if prepareLibrary() { state.recordings.restoreLegacy(state.transcription) } }
  @objc private func choose() {
    showMain()
    state.transcription.choose(in: state.recordingFolder.url)
    if state.transcription.importReview != nil {
      state.hideLibrary = false
      expandLibrary()
    }
  }
  private func icon() {
    let base = NSImage(systemSymbolName: "waveform", accessibilityDescription: "VoXcribe")!
    let active = state.capturing
    let listening = state.automatic && state.waiting && state.phase == .recording
    NSApp.dockTile.badgeLabel =
      active ? (state.phase == .paused ? "Ⅱ" : (listening ? "AUTO" : "REC")) : nil
    let orange = listening || state.phase == .paused
    let image = NSImage(size: NSSize(width: 22, height: 20), flipped: false) { rect in
      base.draw(in: NSRect(x: 1, y: 1, width: 19, height: 18))
      if active {
        (orange ? NSColor.systemOrange : .systemRed).setFill()
        NSBezierPath(ovalIn: NSRect(x: 15, y: 13, width: 7, height: 7)).fill()
      }
      return true
    }
    image.isTemplate = !active
    item.button?.image = image
    let action = state.recordingCommand.title
    item.button?.toolTip = (active ? state.status + " · " : "VoXcribe · ") + action + "\nПравый клик — меню"
    item.button?.setAccessibilityLabel("VoXcribe · " + action)
    item.button?.appearsDisabled = false
  }
  @objc private func openRecordings() {
    showMain()
    state.hideLibrary = false
    state.transcription.backToList()
    expandLibrary()
  }
  @objc private func toggleSettings() {
    if state.transcription.setup != nil {
      openSettings()
      return
    }
    if state.showingSettings {
      state.closeSettings()
    } else {
      openSettings()
    }
  }
  @objc private func openSettings() {
    showMain()
    state.transcription.setup = nil
    guard !state.showingSettings, window.attachedSheet == nil else { return }
    window.makeFirstResponder(nil)
    state.recordings.stopPlayback()
    state.recordings.editing?.stop()
    state.showingSettings = true
  }
  private func trayMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for command in [state.recordingCommand, .stop] {
      let entry = menu.addItem(withTitle: command.title, action: #selector(runTrayCommand(_:)), keyEquivalent: "")
      entry.target = self
      entry.tag = command.rawValue
      entry.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
      entry.isEnabled = state.allows(command)
    }
    menu.addItem(.separator())
    menu.addItem(withTitle: "Показать VoXcribe", action: #selector(showMain), keyEquivalent: "1").target = self
    menu.addItem(withTitle: "Записи…", action: #selector(openRecordings), keyEquivalent: "l").target = self
    menu.addItem(withTitle: "Настройки…", action: #selector(openSettings), keyEquivalent: ",").target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "Выйти из VoXcribe", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q").target = NSApp
    return menu
  }

  @objc private func runTrayCommand(_ sender: NSMenuItem) {
    if let command = Session.RecordingCommand(rawValue: sender.tag) { state.perform(command) }
  }

  @objc private func tray() {
    if NSApp.currentEvent?.type == .rightMouseUp
      || NSApp.currentEvent?.modifierFlags.contains(.control) == true
    {
      item.menu = trayMenu()
      item.button?.performClick(nil)
      item.menu = nil
    } else {
      state.perform(state.recordingCommand)
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if state.transcription.importing != nil {
      showMain()
      let alert = NSAlert()
      alert.messageText = "Идёт импорт"
      alert.informativeText = "Дождитесь окончания импорта или отмените его в главном окне."
      alert.runModal()
      return .terminateCancel
    }
    if state.recordings.deleting || state.recordings.editing?.saving == true {
      return .terminateCancel
    }
    if state.recordings.movieJob.busy {
      let alert = NSAlert()
      alert.messageText = "Видео ещё сохраняется"
      alert.informativeText = "Дождитесь завершения или отмените сборку в окне VoXcribe."
      alert.runModal()
      return .terminateCancel
    }
    if state.recordings.migrating { showMain(); return .terminateCancel }
    if state.recordings.merging {
      let alert = NSAlert()
      alert.messageText = "Дождитесь завершения объединения записей."
      alert.runModal()
      return .terminateCancel
    }
    if !state.exports.isEmpty {
      let alert = NSAlert()
      alert.messageText = "Сохраняются аудиозаписи"
      alert.informativeText = "Дождитесь завершения экспорта перед выходом."
      alert.runModal()
      return .terminateCancel
    }
    if state.busy || state.transcription.phase == .preparing { return .terminateCancel }
    if state.transcription.hasUnsavedEdits {
      let alert = NSAlert()
      alert.messageText = "Есть несохранённые правки расшифровки"
      alert.informativeText = "Сохраните исправленные копии перед выходом. Несохранённые изменения будут потеряны."
      alert.addButton(withTitle: "Вернуться").keyEquivalent = "\u{1b}"
      alert.addButton(withTitle: "Выйти без правок")
      guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
    }
    if state.transcription.download != nil {
      let alert = NSAlert()
      alert.messageText = "Прервать установку модели и выйти?"
      alert.informativeText = "При следующей установке загрузка начнётся заново."
      alert.addButton(withTitle: "Продолжить установку").keyEquivalent = "\u{1b}"
      alert.addButton(withTitle: "Прервать и выйти")
      if alert.runModal() == .alertSecondButtonReturn {
        Task { [self] in
          await state.transcription.stopDownloadBeforeQuit()
          sender.terminate(nil)
        }
      }
      return .terminateCancel
    }
    if state.transcription.hasBackgroundWork && !state.capturing {
      let alert = NSAlert()
      alert.messageText = "Продолжить транскрибацию при следующем запуске?"
      alert.informativeText = "Очередь сохранится. Текущая запись будет обработана заново."
      alert.addButton(withTitle: "Продолжить обработку").keyEquivalent = "\u{1b}"
      alert.addButton(withTitle: "Выйти и продолжить позже")
      guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
    }
    if state.transcription.phase == .running {
      let a = NSAlert()
      a.messageText = "Остановить транскрибацию и выйти?"
      a.addButton(withTitle: "Остановить")
      a.addButton(withTitle: "Продолжить").keyEquivalent = "\u{1b}"
      if a.runModal() != .alertFirstButtonReturn { return .terminateCancel }
      if !state.capturing { state.transcription.cancel() }
    }

    if state.capturing && state.automatic && state.waiting {
      if state.transcription.phase == .running { state.transcription.cancel() }
      DispatchQueue.main.async { self.state.finish(quit: true) }
      return .terminateCancel
    }
    if state.capturing {
      let a = NSAlert()
      a.messageText = "Завершить и сохранить запись?"
      a.addButton(withTitle: "Сохранить и выйти")
      a.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
      if a.runModal() == .alertFirstButtonReturn {
        if state.transcription.phase == .running { state.transcription.cancel() }
        state.finish(quit: true)
      }
      return .terminateCancel
    }
    guard state.updates.installBeforeQuit(in: state) else { return .terminateCancel }
    state.transcription.suspendForExit()
    Recognition.unload()
    return .terminateNow
  }
}
@MainActor func launch() {
  let app = NSApplication.shared
  let delegate = Desktop()
  app.setActivationPolicy(.regular)
  app.delegate = delegate
  withExtendedLifetime(delegate) { app.run() }
}
