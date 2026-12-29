// Screenshot Shelf: your latest screenshots in a small floating window, ready to drag anywhere.
import AppKit
import Carbon.HIToolbox
import QuickLookThumbnailing
import ServiceManagement
import SwiftUI

struct Shot: Identifiable, Equatable {
    let url: URL
    let date: Date
    var size = 0
    var modified = Date.distantPast
    var id: String { url.path }
}

/// The folder macOS saves screenshots to (Screenshot app > Options). SHELF_DIR overrides it for testing.
func screenshotFolder() -> URL {
    if let test = ProcessInfo.processInfo.environment["SHELF_DIR"] { return URL(fileURLWithPath: test) }
    let app = "com.apple.screencapture" as CFString
    CFPreferencesAppSynchronize(app)
    for key in ["location-screenshot", "location"] {
        if let path = CFPreferencesCopyAppValue(key as CFString, app) as? String, !path.isEmpty {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
}

final class Shelf: ObservableObject {
    @Published var shots: [Shot] = []
    @Published var selected: Set<String> = []
    @Published var copied: String?
    @Published var problem: String?
    @Published var query = "" { didSet { if query != oldValue { selected = [] } } }
    @Published var unread = 0
    let words = WordIndex()
    var onNew: () -> Void = {}
    var onMarkup: (Shot) -> Void = { _ in }
    var onDragged: () -> Void = {}

    private(set) var folder = screenshotFolder()
    private var watcher: DispatchSourceFileSystemObject?
    private var watching: URL?
    private var known: Set<String>?
    private static let kinds: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "pdf", "mov", "mp4"]

    init() { words.onProgress = { [weak self] in self?.unread = $0 } }

    /// What the window lists: the latest 80, or every match when searching.
    var visible: [Shot] {
        query.trimmingCharacters(in: .whitespaces).isEmpty ? Array(shots.prefix(80)) : shots.filter { words.matches($0, query) }
    }

    func refresh() {
        let now = screenshotFolder()
        if now != folder { folder = now; known = nil }
        watch()
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
            problem = nil
        } catch {
            problem = "Can't read the screenshots folder. Allow it in System Settings > Privacy & Security > Files & Folders."
            shots = []
            return
        }
        let all = files.compactMap { url -> Shot? in
            guard Self.kinds.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
            return Shot(url: url, date: v.creationDate ?? .distantPast,
                        size: v.fileSize ?? 0, modified: v.contentModificationDate ?? .distantPast)
        }.sorted { $0.date > $1.date }

        if all != shots { shots = all }
        let ids = Set(all.map(\.id))
        selected.formIntersection(ids)
        words.update(all)
        if let known, all.contains(where: { !known.contains($0.id) && $0.date.timeIntervalSinceNow > -60 }) { onNew() }
        known = ids
    }

    private func watch() {
        guard watching != folder else { return }
        watcher?.cancel()
        watcher = nil
        watching = nil
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if !source.data.isDisjoint(with: DispatchSource.FileSystemEvent([.rename, .delete])) { self.watching = nil }
            // A short wait lets macOS finish naming the file.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
        watching = folder
    }

    /// The clicked one, or every selected one when it is part of the selection.
    func group(_ shot: Shot) -> [Shot] {
        selected.contains(shot.id) ? shots.filter { selected.contains($0.id) } : [shot]
    }

    func toggle(_ shot: Shot) {
        if selected.remove(shot.id) == nil { selected.insert(shot.id) }
    }

    func copy(_ shot: Shot) {
        let items = group(shot).map { s -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString(s.url.absoluteString, forType: .fileURL)
            if s.url.pathExtension.lowercased() == "png", let data = try? Data(contentsOf: s.url) {
                item.setData(data, forType: .png)
            }
            return item
        }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.writeObjects(items) else { return }
        copied = shot.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if self.copied == shot.id { self.copied = nil } }
    }

    func open(_ shot: Shot) { NSWorkspace.shared.open(shot.url) }
    func reveal(_ shot: Shot) { NSWorkspace.shared.activateFileViewerSelecting(group(shot).map(\.url)) }
    func trash(_ shot: Shot) {
        NSWorkspace.shared.recycle(group(shot).map(\.url)) { _, _ in DispatchQueue.main.async { self.refresh() } }
    }
}

// MARK: - Tiles

/// Handles the mouse on a tile. Plain AppKit file drags are what every app understands.
final class TileMouse: NSView, NSDraggingSource {
    var shot: Shot!
    var shelf: Shelf!
    var image: NSImage?
    var onMouse: (CGPoint?) -> Void = { _ in }
    private var down: NSPoint?

    // Tracks the mouse even when another app is in front.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                       owner: self))
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { onMouse(nil) }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let top = isFlipped ? p.y : bounds.height - p.y
        // The outer tenth on each side already shows the very edge.
        func along(_ v: CGFloat, _ length: CGFloat) -> CGFloat { min(max((v / max(length, 1) - 0.1) / 0.8, 0), 1) }
        onMouse(CGPoint(x: along(p.x, bounds.width), y: along(top, Tile.height)))
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { down = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let start = down,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        down = nil
        let at = convert(start, from: nil)
        let items = shelf.group(shot).enumerated().map { i, s -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: s.url as NSURL)
            let pic = s == shot ? (image ?? NSWorkspace.shared.icon(forFile: s.url.path))
                                : NSWorkspace.shared.icon(forFile: s.url.path)
            let scale = min(110 / max(pic.size.width, 1), 80 / max(pic.size.height, 1))
            let size = NSSize(width: pic.size.width * scale, height: pic.size.height * scale)
            let nudge = CGFloat(i) * 6
            item.setDraggingFrame(NSRect(x: at.x - size.width / 2 + nudge, y: at.y - size.height / 2 - nudge,
                                         width: size.width, height: size.height), contents: pic)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard down != nil else { return }
        down = nil
        let p = convert(event.locationInWindow, from: nil), top = isFlipped ? p.y : bounds.height - p.y
        if MarkupWindow.canOpen(shot.url), p.x > bounds.width - 34, top < 34 { shelf.onMarkup(shot); return }
        if event.modifierFlags.contains(.command) { shelf.toggle(shot) }
        else if event.clickCount == 2 { shelf.open(shot) }
        else if event.clickCount == 1 { shelf.copy(shot) }
    }

    // Copy only: dropping into Finder must never move the original.
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { shelf.selected = []; shelf.onDragged() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("Copy", #selector(doCopy)), ("Mark Up", #selector(doMarkup)), ("Open", #selector(doOpen)),
                                ("Show in Finder", #selector(doReveal)), ("Move to Trash", #selector(doTrash))]
            where title != "Mark Up" || MarkupWindow.canOpen(shot.url) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }
    @objc private func doCopy() { shelf.copy(shot) }
    @objc private func doMarkup() { shelf.onMarkup(shot) }
    @objc private func doOpen() { shelf.open(shot) }
    @objc private func doReveal() { shelf.reveal(shot) }
    @objc private func doTrash() { shelf.trash(shot) }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { shot?.url.lastPathComponent }
    override func accessibilityPerformPress() -> Bool { shelf.copy(shot); return true }
}

struct TileMouseView: NSViewRepresentable {
    let shot: Shot, shelf: Shelf, image: NSImage?
    let onMouse: (CGPoint?) -> Void
    func makeNSView(context: Context) -> TileMouse { let v = TileMouse(); updateNSView(v, context: context); return v }
    func updateNSView(_ v: TileMouse, context: Context) {
        v.shot = shot; v.shelf = shelf; v.image = image; v.onMouse = onMouse
        v.toolTip = "Drag it anywhere, or click to copy. The pencil marks it up.\n" + shot.url.lastPathComponent
    }
}

final class TileState: ObservableObject {
    @Published var image: NSImage?
    /// Where the mouse is over the tile, 0...1 from the top left; nil when it's elsewhere.
    @Published var mouse: CGPoint?
}

struct Tile: View {
    let shot: Shot
    @ObservedObject var shelf: Shelf
    static let height: CGFloat = 140
    @StateObject private var state = TileState()

    var body: some View {
        let on = shelf.selected.contains(shot.id)
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(state.mouse != nil ? 1 : 0.5))
                if let image = state.image {
                    // The whole screenshot; under the mouse it zooms in and follows the pointer.
                    GeometryReader { tile in
                        let w = tile.size.width, h = tile.size.height
                        let across = w / max(image.size.width, 1), down = h / max(image.size.height, 1)
                        let fit = min(across, down) * 0.94
                        let scale = state.mouse == nil ? fit : max(across, down, fit * 2)
                        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                        let at = state.mouse ?? CGPoint(x: 0.5, y: 0.5)
                        Image(nsImage: image).resizable()
                            .frame(width: size.width, height: size.height)
                            .offset(x: (w - size.width) * at.x, y: (h - size.height) * at.y)
                            .animation(.easeOut(duration: 0.15), value: state.mouse == nil)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if state.mouse != nil, MarkupWindow.canOpen(shot.url) {
                    Image(systemName: "pencil").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 26)
                        .background(.regularMaterial, in: Circle()).padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
                if shelf.copied == shot.id {
                    Text("Copied").font(.callout.bold()).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            .frame(height: Self.height)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: on ? 3 : 1))
            Text(Self.when(shot.date)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .overlay(TileMouseView(shot: shot, shelf: shelf, image: state.image) { state.mouse = $0 })
        .task(id: shot.id) {
            let request = QLThumbnailGenerator.Request(
                fileAt: shot.url, size: CGSize(width: 600, height: 600), scale: 2, representationTypes: .thumbnail)
            state.image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }

    static func when(_ d: Date) -> String {
        let ago = -d.timeIntervalSinceNow
        if ago < 60 { return "Just now" }
        if ago < 3600 { return "\(Int(ago / 60)) min ago" }
        let time = d.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(d) { return "Today \(time)" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday \(time)" }
        return d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

struct SearchField: NSViewRepresentable {
    @ObservedObject var shelf: Shelf
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let shelf: Shelf
        init(_ shelf: Shelf) { self.shelf = shelf }
        func controlTextDidChange(_ note: Notification) { shelf.query = (note.object as? NSSearchField)?.stringValue ?? "" }
        func control(_ c: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            // Esc clears the search first, then closes the window.
            guard command == #selector(NSResponder.cancelOperation), c.stringValue.isEmpty else { return false }
            c.window?.orderOut(nil)
            return true
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(shelf) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search words in your screenshots"
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != shelf.query { field.stringValue = shelf.query }
    }
}

struct ShelfView: View {
    @ObservedObject var shelf: Shelf
    var body: some View {
        let visible = shelf.visible
        VStack(spacing: 0) {
            SearchField(shelf: shelf).padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ScrollView {
                if let problem = shelf.problem {
                    Text(problem).foregroundStyle(.secondary).padding(30)
                } else if shelf.shots.isEmpty {
                    Text("No screenshots yet").foregroundStyle(.secondary).padding(30)
                } else if visible.isEmpty {
                    Text(shelf.unread > 0 ? "Nothing yet, still reading your screenshots" : "No screenshot has those words")
                        .foregroundStyle(.secondary).padding(30)
                }
                // Redrawn every 30 seconds so "2 min ago" stays true.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(visible) { Tile(shot: $0, shelf: shelf) }
                    }
                    .padding(12)
                }
            }
            Divider()
            HStack {
                Text(!shelf.selected.isEmpty ? "\(shelf.selected.count) selected, drag any one"
                     : shelf.unread > 0 ? "Reading words, \(shelf.unread) left" : "Drag out, or click to copy")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Open folder") { NSWorkspace.shared.open(shelf.folder) }.buttonStyle(.link)
            }
            .font(.caption).padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(minWidth: 190, minHeight: 200)
    }
}

// MARK: - App

final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let shelf = Shelf()
    var panel: ShelfPanel!
    var status: NSStatusItem!
    var hideTimer: Timer?
    var poppedUp = false
    var popUp: Bool {
        get { UserDefaults.standard.object(forKey: "popUp") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "popUp") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 370, height: 480),
                           styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
                           backing: .buffered, defer: false)
        panel.title = "Screenshots"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ShelfView(shelf: shelf))
        panel.setContentSize(NSSize(width: 370, height: 480))
        panel.setFrameUsingName("shelf")   // remembers the size; dropDown() sets the place
        panel.setFrameAutosaveName("shelf")

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: "Screenshot Shelf")
        status.button?.target = self
        status.button?.action = #selector(statusClicked)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        shelf.onNew = { [weak self] in
            guard let self, self.popUp, !self.panel.isVisible else { return }
            self.poppedUp = true
            self.dropDown()
            self.panel.orderFrontRegardless()   // never takes the keyboard away from what you're typing in
            self.hideSoon(12)
        }
        shelf.onDragged = { [weak self] in self?.poppedUp = true; self?.hideSoon(2) }
        shelf.onMarkup = { [weak self] shot in
            guard let self, let window = MarkupWindow(shot.url, onSaved: { self.shelf.query = ""; self.show() }) else { return NSSound.beep() }
            self.panel.orderOut(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(window.canvas)
        }
        registerHotKey()
        // The menu bar needs a moment to place the icon the window hangs from.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show() }
    }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return false }

    /// Puts the window right under the menu bar icon, or at the top right if the icon is hidden.
    func dropDown() {
        let icon = status.button?.window
        guard let area = (icon?.screen ?? NSScreen.main)?.visibleFrame else { return }
        let middle = icon?.screen == nil ? area.maxX : icon!.frame.midX
        let x = min(max(middle - panel.frame.width / 2, area.minX + 8), area.maxX - panel.frame.width - 8)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: area.maxY - 4))
    }

    func show() {
        shelf.refresh()
        hideTimer?.invalidate()
        poppedUp = false
        dropDown()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    @objc func toggle() { panel.isVisible ? panel.orderOut(nil) : show() }

    func hideSoon(_ seconds: Double) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, self.poppedUp else { return }
            if self.panel.frame.contains(NSEvent.mouseLocation) || NSEvent.pressedMouseButtons != 0 { self.hideSoon(3) }
            else { self.panel.orderOut(nil) }
        }
    }

    @objc func statusClicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp else { return toggle() }
        let menu = NSMenu()
        menu.delegate = self
        func add(_ title: String, _ action: Selector, _ on: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
        }
        add("Show Screenshots (⇧⌘2)", #selector(toggle))
        menu.addItem(.separator())
        add("Pop up after each screenshot", #selector(togglePopUp), popUp)
        add("Open at login", #selector(toggleLogin), SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        status.menu = menu
        status.button?.performClick(nil)
    }
    func menuDidClose(_ menu: NSMenu) { DispatchQueue.main.async { self.status.menu = nil } }

    @objc func togglePopUp() { popUp.toggle() }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }

    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        var ref: EventHotKeyRef?
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_2), UInt32(cmdKey | shiftKey),
                                         EventHotKeyID(signature: 0x5348_4C46, id: 1), GetApplicationEventTarget(), 0, &ref)
        if result != noErr { NSLog("Shift-Cmd-2 is taken by another app (%d)", result) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
