import AppKit
import Metal

final class RootView: NSView {
    weak var controller: AppController?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, controller?.handle(keyCode: event.keyCode, isRepeat: event.isARepeat) == true { return }
        super.keyDown(with: event)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        controller?.layoutViews()
    }
}

enum AppMode { case sort, edit }

final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private let root = RootView()
    private let toolbar = ToolbarView()
    private let status = StatusBarView()
    private var photoView: PhotoView!
    private let overlay = MaskOverlayView()
    private let toast = ToastView()
    private let message = NSTextField(wrappingLabelWithString: "")

    private let sortContent = SortContent()
    private let sortKeys = KeysContent(rows: KeysContent.sortRows)
    private let infoContent = InfoContent()
    private let progressContent = ProgressContent()
    private var sortDock: DockView!

    private let histogramView = HistogramView()
    private let histContent = FormContent()
    private let lightContent = FormContent()
    private let colorContent = FormContent()
    private let effectsContent = FormContent()
    private let masksContent = FormContent()
    private let cropContent = FormContent()
    private let detailContent = FormContent()
    private let cropOverlay = CropOverlayView()
    private var cropTool = false
    private var cropAtStart: Crop?
    private var brushRadiusPx: Double = UserDefaults.standard.object(forKey: "brushRadius") as? Double ?? 60
    private var brushErase = false
    private var refineMode = 0
    private weak var brushSizeRow: SliderRow?
    private let editKeys = KeysContent(rows: KeysContent.editRows)
    private var editDock: DockView!
    private var globalSliders: [Param: SliderRow] = [:]

    private var store: PhotoStore!
    private var sorter: Sorter?
    private var counts: [String: Int] = [:]
    private var moved = 0
    private var mode: RenderMode = UserDefaults.standard.string(forKey: "mode") == "sdr" ? .sdr : .hdr
    private var appMode = AppMode.sort
    private var displayed: (url: URL, kind: String)?
    private var testMode = false
    private var lastHeadroom: CGFloat = 0
    private var headroomTimer: Timer?
    private var filterIndex = 0

    private var editStore: EditStore?
    private var edit = EditState()
    private var editKey: String?
    private var undoStack: [EditState] = []
    private var redoStack: [EditState] = []
    private var selectedMask: UUID?
    private var showOverlay = false
    private var before = false
    private var clipboard: EditState?
    private var visionCache: [String: VisionMasks] = [:]
    private var visionOrder: [String] = []
    private let visionQueue = DispatchQueue(label: "shotsort.vision", qos: .userInitiated)
    private var proxyBase: CIImage?
    private var proxies: [CGFloat: CIImage] = [:]
    private let histQueue = DispatchQueue(label: "shotsort.histogram", qos: .utility)
    private var histToken = 0
    private lazy var analysisContext = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    private lazy var exportContext = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    private var pendingSaves = 0
    private var terminating = false
    private var editIndex: Int?
    private var frameTimes: [Double] = []

    static let testKeyCodes: [Character: UInt16] = [
        "q": 12, "w": 13, "e": 14, "r": 15, "a": 0, "s": 1, "d": 2, "f": 3,
        "z": 6, "h": 4, "0": 29, "1": 18, " ": 49, ">": 124, "<": 123, "=": 24, "-": 27,
        "!": 36, "~": 53, "\\": 42, "o": 31, "#": 51,
        "k": 40, "l": 37, "i": 34, "p": 35, "c": 8, "m": 46,
    ]

    private var filterTitles: [String] {
        ["Unsorted", "All photos", "Edited"] + allBins.map { $0.title }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let device = MTLCreateSystemDefaultDevice()!
        let screenPx = NSScreen.main.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor } ?? 2560
        store = PhotoStore(device: device, previewPixels: Int(min(max(screenPx, 1600), 3200)))
        store.onUpdate = { [weak self] url in self?.storeUpdated(url) }
        photoView = PhotoView(device: device)
        photoView.hdr = mode == .hdr
        photoView.onZoomChange = { [weak self] in self?.updateZoomUI() }
        photoView.provider = { [weak self] base, s in self?.displayImage(base: base, s: s) ?? (base, 1) }
        overlay.photo = photoView
        overlay.onChange = { [weak self] kind, phase in self?.overlayChanged(kind, phase) }
        overlay.onPaint = { [weak self] p, erase, phase in self?.paint(p, erase, phase) }
        overlay.toContent = { [weak self] n in self?.toContent(n) ?? n }
        overlay.fromContent = { [weak self] c in self?.fromContent(c) ?? c }
        overlay.brushRadiusContent = CGFloat(brushRadiusPx)
        cropOverlay.photo = photoView
        cropOverlay.onChange = { [weak self] c, phase in self?.cropChanged(c, phase) }
        cropOverlay.onDone = { [weak self] in self?.setCropTool(false) }
        photoView.contentSizeFor = { [weak self] full in self?.contentSize(for: full) ?? full }
        buildMenu()
        buildWindow()
        buildEditPanels()
        headroomTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.checkHeadroom() }

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--test"), i + 1 < args.count {
            testMode = true
            photoView.onFrameTime = { [weak self] ms in self?.frameTimes.append(ms) }
            window.orderBack(nil)
            print("WINDOW \(window.windowNumber)")
            fflush(stdout)
            open(root: URL(fileURLWithPath: args[i + 1]))
            if let k = args.firstIndex(of: "--keys"), k + 1 < args.count {
                runTestKeys(Array(args[k + 1]))
            }
            return
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if let start = startingRoot() {
            open(root: start)
        } else {
            chooseFolder(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        editStore?.flush()
    }

    static func onMain(_ block: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking], block: block)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        leaveCurrentPhoto()
        editStore?.flush()
        if pendingSaves > 0 {
            terminating = true
            toast.show("Saving edited JPGs before quitting…", dot: nil)
            let es = editStore
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak self] in
                AppController.onMain {
                    guard let self, self.terminating else { return }
                    self.terminating = false
                    es?.flush()
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        return .terminateNow
    }

    func windowDidEnterFullScreen(_ notification: Notification) { layoutViews() }
    func windowDidExitFullScreen(_ notification: Notification) { layoutViews() }
    func windowDidBecomeKey(_ notification: Notification) { window.makeFirstResponder(root) }

    private func buildMenu() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            holder.submenu = m
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        menu("ShotSort", [
            item("About ShotSort", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide ShotSort", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit ShotSort", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("File", [
            item("Open Folder…", #selector(chooseFolder(_:)), "o"),
            item("Show Photo in Finder", #selector(revealCurrent(_:)), "r"),
            .separator(),
            item("Save Edited JPG Now", #selector(exportCurrent(_:)), "e"),
            item("Save All Edited JPGs", #selector(exportAllEdited(_:)), "e", [.command, .shift]),
            item("Open Edited Folder", #selector(openExports(_:))),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        menu("Edit", [
            item("Undo", #selector(undoAction(_:)), "z"),
            item("Redo", #selector(redoAction(_:)), "z", [.command, .shift]),
            .separator(),
            item("Copy Edits", #selector(copyEdits(_:)), "c"),
            item("Paste Edits", #selector(pasteEdits(_:)), "v"),
            item("Reset Edits", #selector(resetEdits(_:)), "r", [.command, .option]),
        ])
        let fullScreen = item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        menu("View", [
            item("Sort Mode   Esc", #selector(menuSortMode(_:))),
            item("Edit Mode   ↩", #selector(menuEditMode(_:))),
            .separator(),
            item("Switch HDR / SDR   H", #selector(toggleMode(_:))),
            item("Before / After   \\", #selector(toggleBefore(_:))),
            item("Fit to Window   0", #selector(menuFit(_:))),
            item("Actual Size   1", #selector(menuActual(_:))),
            .separator(),
            fullScreen,
        ])
        NSApp.mainMenu = main
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(pasteEdits(_:)): return clipboard != nil && sorter?.current != nil
        case #selector(copyEdits(_:)), #selector(resetEdits(_:)): return sorter?.current != nil && !edit.isEmpty
        case #selector(exportCurrent(_:)): return sorter?.current != nil
        case #selector(redoAction(_:)): return appMode == .edit && !redoStack.isEmpty
        default: return true
        }
    }

    private func buildWindow() {
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "ShotSort"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "shotsort")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.win
        window.minSize = NSSize(width: 1080, height: 660)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrame(frame, display: false)

        root.controller = self
        root.wantsLayer = true
        window.contentView = root

        message.font = NSFont.systemFont(ofSize: 15)
        message.textColor = Theme.text2
        message.alignment = .center
        message.isHidden = true

        toolbar.modeSeg.target = self
        toolbar.modeSeg.action = #selector(modeSegChanged(_:))
        toolbar.hdrSeg.target = self
        toolbar.hdrSeg.action = #selector(hdrSegChanged(_:))
        toolbar.hdrSeg.selectedSegment = mode == .hdr ? 0 : 1
        toolbar.zoomSeg.target = self
        toolbar.zoomSeg.action = #selector(zoomSegChanged(_:))
        toolbar.openButton.target = self
        toolbar.openButton.action = #selector(chooseFolder(_:))
        toolbar.exportButton.target = self
        toolbar.exportButton.action = #selector(exportCurrent(_:))
        toolbar.filterPopup.addItems(withTitles: filterTitles)
        toolbar.filterPopup.target = self
        toolbar.filterPopup.action = #selector(filterChanged(_:))

        sortContent.onPick = { [weak self] bin in self?.sort(into: bin) }
        sortDock = DockView(panels: [
            PanelView(title: "Sort", content: sortContent),
            PanelView(title: "Keys", content: sortKeys),
            PanelView(title: "Progress", content: progressContent),
            PanelView(title: "Photo", content: infoContent),
        ])
        let editPanels = [
            PanelView(title: "Histogram", content: histContent),
            PanelView(title: "Masks", content: masksContent),
            PanelView(title: "Crop", content: cropContent),
            PanelView(title: "Light", content: lightContent),
            PanelView(title: "Color", content: colorContent),
            PanelView(title: "Detail", content: detailContent),
            PanelView(title: "Effects", content: effectsContent),
            PanelView(title: "Edit keys", content: editKeys),
        ]
        editDock = DockView(panels: editPanels)
        editDock.isHidden = true
        for form in [histContent, lightContent, colorContent, effectsContent, masksContent, cropContent, detailContent] {
            form.onHeightChange = { [weak self] in self?.editDock.relayout() }
        }
        overlay.isHidden = true
        cropOverlay.isHidden = true
        for v in [photoView!, overlay, cropOverlay, sortDock!, editDock!, toolbar, status, message, toast] as [NSView] {
            root.addSubview(v)
        }
        toast.onSizeChange = { [weak self] in self?.layoutViews() }
        layoutViews()
        window.makeFirstResponder(root)
    }

    func layoutViews() {
        guard let window, photoView != nil, sortDock != nil, editDock != nil else { return }
        let b = root.bounds
        guard b.width > 0, b.height > 0 else { return }
        let titlebar = window.frame.height - window.contentLayoutRect.height
        let tbH = max(44, titlebar)
        let sbH: CGFloat = 24
        let dockW: CGFloat = 296
        toolbar.frame = NSRect(x: 0, y: b.height - tbH, width: b.width, height: tbH)
        toolbar.resizeSubviews(withOldSize: .zero)
        status.frame = NSRect(x: 0, y: 0, width: b.width, height: sbH)
        let viewport = NSRect(x: 0, y: sbH, width: b.width - dockW, height: b.height - tbH - sbH)
        photoView.frame = viewport
        overlay.frame = viewport
        cropOverlay.frame = viewport
        let dockFrame = NSRect(x: b.width - dockW, y: sbH, width: dockW, height: viewport.height)
        sortDock.frame = dockFrame
        editDock.frame = dockFrame
        message.preferredMaxLayoutWidth = 520
        let ms = message.fittingSize
        message.frame = NSRect(x: (viewport.midX - 260).rounded(), y: (viewport.midY - ms.height / 2).rounded(), width: 520, height: ms.height)
        let ts = toast.preferredSize
        toast.frame = NSRect(x: (viewport.midX - ts.width / 2).rounded(), y: viewport.minY + 24, width: ts.width, height: ts.height)
    }

    private func startingRoot() -> URL? {
        var isDir: ObjCBool = false
        if let saved = UserDefaults.standard.string(forKey: "root"),
           FileManager.default.fileExists(atPath: saved, isDirectory: &isDir), isDir.boolValue {
            return URL(fileURLWithPath: saved)
        }
        return nil
    }

    private func makeSorter(_ url: URL) -> Sorter {
        switch filterIndex {
        case 0:
            return Sorter(root: url)
        case 1:
            return Sorter(root: url, include: { _, _ in true })
        case 2:
            let es = editStore
            return Sorter(root: url, include: { u, _ in es?.hasEdits(u) ?? false })
        default:
            let bin = allBins[filterIndex - 3]
            return Sorter(root: url, include: { _, b in b == bin })
        }
    }

    private func open(root url: URL) {
        leaveCurrentPhoto()
        editStore?.flush()
        store.reset()
        displayed = nil
        editKey = nil
        visionCache = [:]
        visionOrder = []
        editStore = EditStore(root: url.resolvingSymlinksInPath())
        sorter = makeSorter(url)
        moved = 0
        if !testMode { UserDefaults.standard.set(url.path, forKey: "root") }
        toolbar.folderLabel.stringValue = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        window.title = "ShotSort — \(url.lastPathComponent)"
        toolbar.resizeSubviews(withOldSize: .zero)
        recount()
        refresh(resetZoom: true)
    }

    private func recount() {
        guard let s = sorter else { return }
        counts = Dictionary(uniqueKeysWithValues: allBins.map { ($0.path, s.count(in: $0)) })
    }

    private func showMessage(_ text: String) {
        message.stringValue = text
        message.isHidden = false
        layoutViews()
    }

    private func refresh(resetZoom: Bool) {
        guard let s = sorter else { return }
        let total = s.items.count
        let left = s.unsortedCount
        let skipped = (0..<min(s.index, total)).filter { s.bin(at: $0) == nil }.count
        sortContent.counts = counts
        sortContent.currentBin = s.current == nil ? nil : s.bin(at: s.index)
        progressContent.total = total
        progressContent.left = left
        progressContent.skipped = skipped
        progressContent.moved = moved
        progressContent.undoSteps = s.undoCount
        progressContent.needsDisplay = true
        toolbar.counterLabel.stringValue = total == 0 ? "" : (s.current == nil ? "Done · \(total) photos" : "\(s.index + 1) / \(total)")
        loadEditForCurrent()
        focusStore()

        if total == 0 {
            displayed = nil
            photoView.show(nil, size: .zero, headroom: 1, reset: true)
            showMessage(filterIndex == 0
                ? "No unsorted photos here.\n\nIf you clicked Don't Allow when ShotSort asked for the Desktop folder, turn it on in System Settings → Privacy & Security → Files & Folders.\n\nPick another folder with ⌘O, or change Show at the top right."
                : "Nothing to show for “\(filterTitles[filterIndex])”.\n\nChange Show at the top right.")
        } else if s.current == nil {
            displayed = nil
            photoView.show(nil, size: .zero, headroom: 1, reset: true)
            showMessage(left == 0 || filterIndex != 0
                ? "End of the list · \(total) photos."
                : "End of the list.\n\n\(left) skipped photos are still unsorted. Press ← to go back, or reopen the folder (⌘O) to see only those.")
        } else {
            updateImage(resetZoom: resetZoom)
        }
        updateOverlayTarget()
        updateInfo()
        updateStatus()
        scheduleHistogram()
    }

    private func updateImage(resetZoom: Bool) {
        guard let s = sorter, let url = s.current else { return }
        let preview = store.preview(url)
        var image: CIImage?
        var headroom: Float = 1
        var kind = "none"
        if let b = store.best(url, mode: mode, noise: edit.noise) {
            image = b.image.image
            headroom = b.image.headroom
            kind = "full-\(b.key.mode.label)-\(b.key.noise.lum)-\(b.key.noise.color)"
        } else if let p = preview {
            image = p.image
            kind = "preview"
        }
        let size = preview?.info.pixelSize ?? image?.extent.size ?? .zero
        let newPhoto = displayed?.url != url
        if !newPhoto && !resetZoom && displayed?.kind == kind { return }
        photoView.show(image, size: size, headroom: headroom, reset: resetZoom || newPhoto)
        displayed = (url, kind)
        overlay.needsDisplay = true
        if image == nil {
            showMessage(store.previewFailed(url) && store.fullFailed(url, mode) ? "Can't open this file." : "Loading…")
        } else {
            message.isHidden = true
        }
    }

    private func storeUpdated(_ url: URL) {
        guard let s = sorter, s.current == url else { return }
        updateImage(resetZoom: false)
        ensureVision()
        updateInfo()
        updateStatus()
        scheduleHistogram()
    }

    private func displayImage(base: CIImage, s: CGFloat) -> (CIImage, CGFloat) {
        let k: CGFloat = s >= 0.999 ? 1 : pow(2, ceil(log2(max(s, 1.0 / 64))))
        let proxy = proxyImage(base, k)
        if before || edit.isEmpty { return (proxy, k) }
        let overlayID = appMode == .edit && showOverlay && !cropTool ? selectedMask : nil
        let vision = editKey.flatMap { visionCache[$0] }
        return (Pipeline.render(base: proxy, state: edit, vision: vision, k: k, overlay: overlayID, geometry: cropTool ? .rotateOnly : .full), k)
    }

    private func contentSize(for full: CGSize) -> CGSize {
        guard !before, !cropTool, let c = edit.activeCrop else { return full }
        return CGSize(width: (c.w * full.width).rounded(), height: (c.h * full.height).rounded())
    }

    private func toContent(_ n: CGPoint) -> CGPoint {
        let s = photoView.logicalSize
        var p = CGPoint(x: n.x * s.width, y: n.y * s.height)
        guard !before, let c = edit.activeCrop else { return p }
        if abs(c.angle) > 0.001 {
            let a = -c.angle * .pi / 180
            let dx = p.x - s.width / 2, dy = p.y - s.height / 2
            p = CGPoint(x: s.width / 2 + dx * cos(a) - dy * sin(a), y: s.height / 2 + dx * sin(a) + dy * cos(a))
        }
        if !cropTool {
            p.x -= c.x * s.width
            p.y -= c.y * s.height
        }
        return p
    }

    private func fromContent(_ q: CGPoint) -> CGPoint {
        let s = photoView.logicalSize
        guard s.width > 0, s.height > 0 else { return .zero }
        var p = q
        if !before, let c = edit.activeCrop {
            if !cropTool {
                p.x += c.x * s.width
                p.y += c.y * s.height
            }
            if abs(c.angle) > 0.001 {
                let a = c.angle * .pi / 180
                let dx = p.x - s.width / 2, dy = p.y - s.height / 2
                p = CGPoint(x: s.width / 2 + dx * cos(a) - dy * sin(a), y: s.height / 2 + dx * sin(a) + dy * cos(a))
            }
        }
        return CGPoint(x: p.x / s.width, y: p.y / s.height)
    }

    private func noise(for url: URL) -> Noise {
        if url == sorter?.current { return edit.noise }
        return editStore?.state(for: EditStore.key(for: url)).noise ?? Noise()
    }

    private func focusStore() {
        guard let s = sorter else { return }
        store.focus(items: s.items, index: s.index, mode: mode, noise: { [weak self] url in self?.noise(for: url) ?? Noise() })
    }

    private func proxyImage(_ base: CIImage, _ k: CGFloat) -> CIImage {
        if proxyBase !== base {
            proxyBase = base
            proxies = [:]
        }
        if k >= 0.999 { return base }
        if let p = proxies[k] { return p }
        let p = base.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true).insertingIntermediate(cache: true)
        proxies[k] = p
        return p
    }

    private func showingText() -> (String, NSColor) {
        guard let s = sorter, let url = s.current else { return ("—", Theme.text2) }
        var text: String
        var color: NSColor
        if let f = store.full(url, mode, edit.noise) {
            text = "Full-res RAW · \(mode.label) · decoded in \(f.decodeMs) ms"
            color = Theme.ok
        } else if let b = store.best(url, mode: mode, noise: edit.noise) {
            text = b.key.mode != mode
                ? "Full-res RAW · \(b.key.mode.label) · \(mode.label) loading…"
                : "Full-res RAW · \(mode.label) · applying noise reduction…"
            color = Theme.warn
        } else if store.fullFailed(url, mode, edit.noise) {
            text = "Camera preview · RAW couldn't be decoded"
            color = Theme.danger
        } else if store.preview(url) != nil {
            text = "Camera preview · full-res RAW loading…"
            color = Theme.warn
        } else {
            text = "Loading…"
            color = Theme.text2
        }
        if before && !edit.isEmpty {
            text = "BEFORE (\\ to see edits) · " + text
            color = Theme.warn
        }
        return (text, color)
    }

    private func updateInfo() {
        guard let s = sorter, let url = s.current else {
            infoContent.rows = []
            histogramView.caption = ""
            return
        }
        let info = store.preview(url)?.info ?? PhotoInfo()
        let rootPath = s.root.path
        var folder = url.deletingLastPathComponent().standardizedFileURL.path
        if folder == rootPath {
            folder = "(top of folder)"
        } else if folder.hasPrefix(rootPath + "/") {
            folder = String(folder.dropFirst(rootPath.count + 1))
        }
        let bin = s.bin(at: s.index)
        let pixels = info.pixelSize.width > 0
            ? String(format: "%d × %d · %.1f MP", Int(info.pixelSize.width), Int(info.pixelSize.height), info.pixelSize.width * info.pixelSize.height / 1_000_000)
            : "—"
        var headroom = "—"
        if let f = store.anyFull(url, .hdr) {
            headroom = f.headroom > 1.05 ? String(format: "%.1f× brighter than white", f.headroom) : "none, fits in SDR"
        } else if mode == .hdr {
            headroom = "measuring…"
        }
        let showing = showingText()
        infoContent.rows = [
            ("File", url.lastPathComponent, nil),
            ("Folder", folder, nil),
            ("Sorted into", bin?.title ?? "Not sorted yet", bin.map { Theme.color(for: $0) } ?? Theme.text3),
            ("Edits", edit.summary, edit.isEmpty ? Theme.text3 : Theme.accent),
            ("Edited JPG", jpgStatus().0, jpgStatus().1),
            ("File size", info.fileSize > 0 ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file) : "—", nil),
            ("Pixels", pixels, nil),
            ("Camera", info.camera, nil),
            ("Lens", info.lens, nil),
            ("Focal length", info.focal, nil),
            ("Aperture", info.aperture, nil),
            ("Shutter", info.shutter, nil),
            ("ISO", info.iso, nil),
            ("Exposure comp.", info.exposure, nil),
            ("Taken", info.taken, nil),
            ("Showing", showing.0, showing.1),
            ("HDR highlights", headroom, nil),
        ]
        histogramView.caption = [info.iso, info.focal, info.aperture, info.shutter, info.exposure].filter { $0 != "—" }.joined(separator: " · ")
    }

    private func updateStatus() {
        guard let s = sorter else { return }
        let total = s.items.count
        let showing = showingText()
        status.middle = s.current == nil ? "" : showing.0
        status.middleColor = showing.1
        if appMode == .edit {
            status.left = total == 0 ? "No photos" : "Editing \(min(s.index + 1, total)) of \(total) · \(edit.summary)" + (pendingSaves > 0 ? " · saving JPG…" : "")
        } else {
            status.left = total == 0 ? "No photos" : "Photo \(min(s.index + 1, total)) of \(total) · \(s.unsortedCount) left" + (pendingSaves > 0 ? " · saving JPG…" : "")
        }
        let potential = photoView.potentialHeadroom
        let current = photoView.displayHeadroom
        let screen = potential > 1.01 ? String(format: "Screen HDR %.1f× (max %.1f×)", current, potential) : "Screen can't show HDR"
        status.right = "Zoom \(photoView.zoomPercent)% · \(screen)"
    }

    private func updateZoomUI() {
        toolbar.zoomLabel.stringValue = "\(photoView.zoomPercent)%"
        toolbar.zoomSeg.selectedSegment = photoView.fitMode ? 0 : (photoView.isActualSize ? 1 : -1)
        overlay.needsDisplay = true
        updateStatus()
    }

    private func checkHeadroom() {
        let h = photoView.displayHeadroom
        guard abs(h - lastHeadroom) > 0.01 else { return }
        lastHeadroom = h
        if mode == .hdr { photoView.refresh() }
        updateStatus()
    }

    func handle(keyCode: UInt16, isRepeat: Bool) -> Bool {
        if appMode == .sort, let bin = allBins.first(where: { $0.keyCode == keyCode }) {
            if !isRepeat { sort(into: bin) }
            return true
        }
        switch keyCode {
        case 49, 124:
            sorter?.skip()
            refresh(resetZoom: true)
        case 123:
            sorter?.back()
            refresh(resetZoom: true)
        case 6:
            if !isRepeat { undoAction(nil) }
        case 4:
            if !isRepeat { setMode(mode.other) }
        case 29:
            photoView.zoomToFit()
        case 18:
            photoView.zoomToActual(at: nil)
        case 24:
            photoView.zoom(by: 1.25, at: nil)
        case 27:
            photoView.zoom(by: 0.8, at: nil)
        case 42:
            if !isRepeat { toggleBefore(nil) }
        case 36, 76:
            if cropTool {
                setCropTool(false)
            } else if appMode == .sort {
                setAppMode(.edit)
            }
        case 53:
            if cropTool {
                setCropTool(false)
            } else if appMode == .edit {
                setAppMode(.sort)
            } else if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        case 46:
            if appMode == .edit, !isRepeat { setOverlay(!showOverlay) }
        case 40:
            nudge(.shadows, -5, isRepeat: isRepeat)
        case 37:
            nudge(.shadows, 5, isRepeat: isRepeat)
        case 34:
            nudge(.highlights, -5, isRepeat: isRepeat)
        case 31:
            nudge(.highlights, 5, isRepeat: isRepeat)
        case 35:
            if !isRepeat { exportCurrent(nil) }
        case 51, 117:
            if appMode == .edit, !isRepeat, let id = selectedMask { deleteMask(id) }
        case 8:
            if !isRepeat, sorter?.current != nil {
                if appMode == .sort { setAppMode(.edit) }
                setCropTool(!cropTool)
            }
        case 33:
            if appMode == .edit { setBrushRadius(brushRadiusPx / 1.2) }
        case 30:
            if appMode == .edit { setBrushRadius(brushRadiusPx * 1.2) }
        default:
            return false
        }
        return true
    }

    private func sort(into bin: Bin) {
        guard let s = sorter, s.current != nil else { return }
        do {
            let already = s.bin(at: s.index) == bin
            if let move = try s.send(to: bin) {
                store.rename(move.from, to: move.to)
                moved += 1
                recount()
            }
            sortContent.flash(bin)
            toast.show(already ? "Already in \(bin.title)" : "Moved to \(bin.title)", dot: Theme.color(for: bin))
        } catch {
            toast.show("Couldn't move: \(error.localizedDescription)", dot: Theme.danger)
        }
        refresh(resetZoom: true)
        window.makeFirstResponder(root)
    }

    private func undoMove() {
        guard let s = sorter else { return }
        do {
            if let u = try s.undo() {
                store.rename(u.from, to: u.to)
                moved = max(0, moved - 1)
                recount()
                toast.show("Undone · taken out of \(u.bin?.title ?? "folder")", dot: u.bin.map { Theme.color(for: $0) })
            } else {
                toast.show("Nothing to undo", dot: nil)
            }
        } catch {
            toast.show("Couldn't undo: \(error.localizedDescription)", dot: Theme.danger)
        }
        refresh(resetZoom: true)
    }

    private func setMode(_ newMode: RenderMode) {
        guard newMode != mode else { return }
        mode = newMode
        if !testMode { UserDefaults.standard.set(newMode == .hdr ? "hdr" : "sdr", forKey: "mode") }
        photoView.hdr = newMode == .hdr
        toolbar.hdrSeg.selectedSegment = newMode == .hdr ? 0 : 1
        toast.show("Showing \(newMode.label)", dot: nil)
        focusStore()
        updateImage(resetZoom: false)
        updateInfo()
        updateStatus()
        scheduleHistogram()
        window.makeFirstResponder(root)
    }

    private func setAppMode(_ m: AppMode) {
        guard m != appMode else { return }
        if m == .sort && cropTool { setCropTool(false) }
        appMode = m
        sortDock.isHidden = m == .edit
        editDock.isHidden = m == .sort
        overlay.isHidden = m == .sort
        toolbar.modeSeg.selectedSegment = m == .sort ? 0 : 1
        toolbar.exportButton.isHidden = m == .sort
        toolbar.resizeSubviews(withOldSize: .zero)
        if m == .edit {
            syncGlobalSliders()
            rebuildMasksPanel()
            rebuildCropPanel()
            editDock.relayout()
            scheduleHistogram()
        }
        updateOverlayTarget()
        updateStatus()
        photoView.refresh()
        window.makeFirstResponder(root)
    }

    private func loadEditForCurrent() {
        let key = sorter?.current.map { EditStore.key(for: $0) }
        guard key != editKey else { return }
        leaveCurrentPhoto()
        editKey = key
        editIndex = sorter?.index
        edit = key.map { editStore?.state(for: $0) ?? EditState() } ?? EditState()
        undoStack = []
        redoStack = []
        selectedMask = edit.masks.last?.id
        before = false
        if cropTool {
            cropTool = false
            cropOverlay.isHidden = true
        }
        ensureVision()
        syncGlobalSliders()
        if appMode == .edit {
            rebuildMasksPanel()
            rebuildCropPanel()
        }
        if let key, let s = sorter, let cur = s.current, let r = editStore?.exportRecord(key), let target = editedURL(for: cur) {
            let rel = relativePath(target)
            let old = s.root.appendingPathComponent(r.path)
            if r.path != rel, FileManager.default.fileExists(atPath: old.path), moveJPG(old, to: target) {
                editStore?.setExportRecord(ExportRecord(path: rel, hash: r.hash), for: key)
            }
        }
        photoView.contentChanged(reset: true)
        photoView.refresh()
    }

    private func beginChange() {
        undoStack.append(edit)
        if undoStack.count > 300 { undoStack.removeFirst() }
        redoStack = []
    }

    private func editChanged() {
        if before { before = false }
        photoView.refresh()
        scheduleHistogram()
    }

    private func saveEdit() {
        if let key = editKey { editStore?.set(edit, for: key) }
        updateInfo()
        updateStatus()
    }

    private func buildEditPanels() {
        histContent.setRows([histogramView])
        func sliders(_ params: [Param]) -> [RowView] {
            params.map { p in
                let row = SliderRow(param: p, value: 0)
                row.onChange = { [weak self] v, phase in self?.globalSlider(p, v, phase) }
                globalSliders[p] = row
                return row
            }
        }
        lightContent.setRows(sliders(Param.light))
        colorContent.setRows(sliders(Param.color))
        detailContent.setRows(sliders(Param.detail) + [LabelRow("Noise reduction re-decodes the RAW (about half a second). 0 = Apple's automatic amount for this ISO.", color: Theme.text3, height: 30)])
        effectsContent.setRows(sliders(Param.effects))
        rebuildMasksPanel()
        rebuildCropPanel()
    }

    private func syncGlobalSliders() {
        for (p, row) in globalSliders { row.value = edit.global[p] }
    }

    private var nudgeSave: DispatchWorkItem?

    private func nudge(_ p: Param, _ delta: Double, isRepeat: Bool) {
        guard sorter?.current != nil else { return }
        if appMode == .sort { setAppMode(.edit) }
        if !isRepeat { beginChange() }
        let v = min(max(edit.global[p] + delta, p.range.lowerBound), p.range.upperBound)
        edit.global[p] = v
        globalSliders[p]?.value = v
        editChanged()
        toast.show("\(p.title) \(p.format(v))", dot: nil)
        nudgeSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveEdit() }
        nudgeSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func globalSlider(_ p: Param, _ v: Double, _ phase: Phase) {
        guard sorter?.current != nil else { return }
        switch phase {
        case .began:
            beginChange()
        case .changed:
            edit.global[p] = v
            editChanged()
        case .ended:
            edit.global[p] = v
            saveEdit()
            if p == .noise || p == .colorNoise {
                focusStore()
                if store.full(sorter!.current!, mode, edit.noise) == nil {
                    toast.show("Applying noise reduction…", dot: nil)
                }
                updateStatus()
            }
        }
    }

    private func visionStatus(_ layer: MaskLayer) -> String? {
        guard layer.kind.usesVision else { return nil }
        let vm = editKey.flatMap { visionCache[$0] }
        let what = layer.kind == .people ? "people" : (layer.kind == .sky ? "the sky" : "the subject")
        switch vm?.state(for: layer.kind) ?? .idle {
        case .idle, .running: return "finding \(what)…"
        case .failed: return "detection failed"
        case .done:
            if vm?.mask(for: layer.kind, instance: layer.instance) == nil {
                return layer.kind == .people ? "no people found" : (layer.kind == .sky ? "no sky found" : "no subject found")
            }
            if layer.kind == .sky, let f = vm?.skyFraction {
                return String(format: "sky = %.0f%% of the photo", f * 100) + (layer.adjust.isNeutral ? " · no changes yet" : "")
            }
            return nil
        }
    }

    private func rebuildMasksPanel() {
        let hasPhoto = sorter?.current != nil
        var rows: [RowView] = [
            ButtonsRow([
                .init(title: "+ Subject", enabled: hasPhoto) { [weak self] in self?.addMask(.subject) },
                .init(title: "+ People", enabled: hasPhoto) { [weak self] in self?.addMask(.people) },
                .init(title: "+ Sky", enabled: hasPhoto) { [weak self] in self?.addMask(.sky) },
            ]),
            ButtonsRow([
                .init(title: "+ Brush", enabled: hasPhoto) { [weak self] in self?.addMask(.brush(strokes: [])) },
                .init(title: "+ Linear", enabled: hasPhoto) { [weak self] in self?.addMask(.linear(x0: 0.5, y0: 0.98, x1: 0.5, y1: 0.55)) },
                .init(title: "+ Radial", enabled: hasPhoto) { [weak self] in self?.addMask(.radial(cx: 0.5, cy: 0.5, rx: 0.22, ry: 0.3)) },
            ]),
        ]
        if edit.masks.isEmpty {
            rows.append(LabelRow("No masks yet. Add one, then move its sliders.", color: Theme.text3, height: 28))
        }
        for layer in edit.masks {
            let row = MaskRowView(layer: layer, selected: layer.id == selectedMask, status: visionStatus(layer))
            let id = layer.id
            row.onSelect = { [weak self] in self?.selectMask(id) }
            row.onToggleHidden = { [weak self] in self?.mutateMask(id, rebuild: true) { $0.hidden.toggle() } }
            row.onDelete = { [weak self] in self?.deleteMask(id) }
            rows.append(row)
        }
        if let id = selectedMask, let layer = edit.masks.first(where: { $0.id == id }) {
            rows.append(LabelRow("Selected mask", color: Theme.text2))
            let vm = editKey.flatMap { visionCache[$0] }
            let count = vm?.count(for: layer.kind) ?? 0
            if layer.kind.usesVision, count > 1 {
                let options = ["All"] + (1...count).map { layer.kind == .people ? "P\($0)" : "\($0)" }
                let choice = ChoiceRow(title: layer.kind == .people ? "Which person" : "Which subject", options: options, selected: layer.instance + 1)
                choice.onChange = { [weak self] i in self?.mutateMask(id, rebuild: true) { $0.instance = i - 1 } }
                rows.append(choice)
            }
            if layer.kind.isBrush {
                rows.append(LabelRow("Paint on the photo · hold ⌥ to erase · [ ] size", color: Theme.text3))
                let size = SliderRow(title: "Brush size", range: 3...600, value: brushRadiusPx, defaultValue: 60, step: 1, format: { String(format: "%.0f px", $0) })
                size.onChange = { [weak self] v, _ in self?.setBrushRadius(v) }
                brushSizeRow = size
                rows.append(size)
                let erase = ToggleRow(title: "Erase", isOn: brushErase)
                erase.onChange = { [weak self] on in
                    self?.brushErase = on
                    self?.overlay.eraseDefault = on
                }
                rows.append(erase)
                rows.append(ButtonsRow([.init(title: "Clear strokes", enabled: true) { [weak self] in
                    self?.mutateMask(id, rebuild: true) { $0.kind = .brush(strokes: []) }
                }]))
            }
            if !layer.kind.isBrush {
                let refine = ChoiceRow(title: "Refine with brush", options: ["Off", "Add", "Erase"], selected: refineMode)
                refine.onChange = { [weak self] i in
                    self?.refineMode = i
                    self?.updateOverlayTarget()
                    if i > 0 { self?.toast.show(i == 1 ? "Paint to add to the mask · [ ] size" : "Paint to remove from the mask · [ ] size", dot: Theme.accent) }
                }
                rows.append(refine)
                if refineMode > 0 {
                    let size = SliderRow(title: "Brush size", range: 3...600, value: brushRadiusPx, defaultValue: 60, step: 1, format: { String(format: "%.0f px", $0) })
                    size.onChange = { [weak self] v, _ in self?.setBrushRadius(v) }
                    brushSizeRow = size
                    rows.append(size)
                }
                if let refineStrokes = layer.refine, !refineStrokes.isEmpty {
                    rows.append(ButtonsRow([.init(title: "Clear refine strokes (\(refineStrokes.count))", enabled: true) { [weak self] in
                        self?.mutateMask(id, rebuild: true) { $0.refine = nil }
                    }]))
                }
            }
            let invert = ToggleRow(title: "Invert (everything else)", isOn: layer.invert)
            invert.onChange = { [weak self] on in self?.mutateMask(id, rebuild: true) { $0.invert = on } }
            rows.append(invert)
            let show = ToggleRow(title: "Show mask in red", isOn: showOverlay, hint: "M")
            show.onChange = { [weak self] on in self?.setOverlay(on) }
            rows.append(show)
            switch layer.kind {
            case .linear:
                break
            default:
                rows.append(maskSlider(id, title: "Feather", range: 0...100, value: layer.feather, def: 40, keyPath: \.feather))
            }
            rows.append(maskSlider(id, title: "Amount", range: 0...100, value: layer.amount, def: 100, keyPath: \.amount))
            rows.append(LabelRow("Adjust inside the mask", color: Theme.text2))
            for p in Param.local {
                let row = SliderRow(param: p, value: layer.adjust[p])
                row.onChange = { [weak self] v, phase in
                    self?.maskValueChange(id, phase) { $0.adjust[p] = v }
                }
                rows.append(row)
            }
        }
        masksContent.setRows(rows)
        editDock?.relayout()
    }

    private func maskSlider(_ id: UUID, title: String, range: ClosedRange<Double>, value: Double, def: Double, keyPath: WritableKeyPath<MaskLayer, Double>) -> SliderRow {
        let row = SliderRow(title: title, range: range, value: value, defaultValue: def, step: 1, format: { String(format: "%.0f", $0) })
        row.onChange = { [weak self] v, phase in
            self?.maskValueChange(id, phase) { $0[keyPath: keyPath] = v }
        }
        return row
    }

    private func maskValueChange(_ id: UUID, _ phase: Phase, _ apply: (inout MaskLayer) -> Void) {
        guard let i = edit.masks.firstIndex(where: { $0.id == id }) else { return }
        switch phase {
        case .began:
            beginChange()
        case .changed:
            apply(&edit.masks[i])
            editChanged()
            if overlay.target?.id == id { overlay.target = edit.masks[i] }
        case .ended:
            apply(&edit.masks[i])
            saveEdit()
            DispatchQueue.main.async { [weak self] in self?.refreshMaskRows() }
        }
    }

    private func refreshMaskRows() {
        for case let row as MaskRowView in masksContent.rows {
            if let layer = edit.masks.first(where: { $0.id == row.layer0.id }), layer != row.layer0 {
                rebuildMasksPanel()
                return
            }
        }
    }

    private func mutateMask(_ id: UUID, rebuild: Bool, _ apply: (inout MaskLayer) -> Void) {
        guard let i = edit.masks.firstIndex(where: { $0.id == id }) else { return }
        beginChange()
        apply(&edit.masks[i])
        editChanged()
        saveEdit()
        updateOverlayTarget()
        if rebuild { rebuildMasksPanel() }
    }

    private func addMask(_ kind: MaskKind) {
        guard sorter?.current != nil else { return }
        beginChange()
        var layer = MaskLayer(kind: kind)
        if case .linear = kind { layer.feather = 0 }
        if kind.isBrush { layer.feather = 50 }
        edit.masks.append(layer)
        selectedMask = layer.id
        if kind.usesVision { requestVision(kind) }
        editChanged()
        saveEdit()
        updateOverlayTarget()
        rebuildMasksPanel()
        let what: String
        switch kind {
        case .subject: what = "Subject mask added · finding the subject…"
        case .people: what = "People mask added · finding people…"
        case .sky: what = "Sky mask added · finding the sky…"
        case .linear: what = "Linear gradient added · drag the dots on the photo"
        case .radial: what = "Radial gradient added · drag the dots on the photo"
        case .brush: what = "Brush added · paint on the photo (⌥ erases)"
        }
        toast.show(what, dot: Theme.accent)
    }

    private func selectMask(_ id: UUID) {
        selectedMask = selectedMask == id ? nil : id
        refineMode = 0
        updateOverlayTarget()
        rebuildMasksPanel()
        photoView.refresh()
    }

    private func deleteMask(_ id: UUID) {
        guard let i = edit.masks.firstIndex(where: { $0.id == id }) else { return }
        beginChange()
        edit.masks.remove(at: i)
        if selectedMask == id { selectedMask = edit.masks.last?.id }
        editChanged()
        saveEdit()
        updateOverlayTarget()
        rebuildMasksPanel()
        toast.show("Mask deleted · Z to undo", dot: nil)
    }

    private func setOverlay(_ on: Bool) {
        showOverlay = on
        photoView.refresh()
        if appMode == .edit { rebuildMasksPanel() }
        if on && selectedMask == nil { toast.show("Select a mask to see it in red", dot: nil) }
    }

    private func updateOverlayTarget() {
        guard appMode == .edit, let id = selectedMask, let layer = edit.masks.first(where: { $0.id == id }) else {
            overlay.target = nil
            overlay.brushActive = false
            return
        }
        overlay.brushActive = refineMode > 0 && !layer.kind.isBrush
        overlay.eraseDefault = refineMode == 2 || (layer.kind.isBrush && brushErase)
        if overlay.brushActive {
            overlay.target = layer
            return
        }
        switch layer.kind {
        case .linear, .radial, .brush: overlay.target = layer
        default: overlay.target = nil
        }
    }

    private func overlayChanged(_ kind: MaskKind, _ phase: Phase) {
        guard let id = overlay.target?.id, let i = edit.masks.firstIndex(where: { $0.id == id }) else { return }
        switch phase {
        case .began:
            beginChange()
        case .changed:
            edit.masks[i].kind = kind
            editChanged()
        case .ended:
            edit.masks[i].kind = kind
            saveEdit()
        }
    }

    private func ensureVision() {
        for layer in edit.masks where layer.kind.usesVision {
            requestVision(layer.kind)
        }
    }

    private func requestVision(_ kind: MaskKind) {
        guard let key = editKey, let url = sorter?.current else { return }
        let vm: VisionMasks
        if let existing = visionCache[key] {
            vm = existing
        } else {
            vm = VisionMasks()
            visionCache[key] = vm
            visionOrder.append(key)
            while visionOrder.count > 8 {
                visionCache.removeValue(forKey: visionOrder.removeFirst())
            }
        }
        guard vm.state(for: kind) == .idle else { return }
        guard let cg = store.preview(url)?.cgImage else { return }
        vm.setState(.running, for: kind)
        visionQueue.async { [weak self] in
            let started = Date()
            let result = kind == .sky ? nil : VisionMasks.detect(kind, in: cg)
            let sky = kind == .sky ? SkyDetector.detect(cg) : nil
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            DispatchQueue.main.async {
                guard let self else { return }
                switch kind {
                case .people:
                    vm.peopleAll = result?.all
                    vm.people = result?.instances ?? []
                    vm.peopleState = result == nil ? .failed : .done
                case .sky:
                    vm.sky = sky?.mask
                    vm.skyFraction = sky?.fraction ?? 0
                    vm.skyState = .done
                default:
                    vm.subjectAll = result?.all
                    vm.subjects = result?.instances ?? []
                    vm.subjectState = result == nil ? .failed : .done
                }
                if self.testMode {
                    let found = kind == .sky ? String(format: "%.1f%% sky", (sky?.fraction ?? 0) * 100) : "\(result?.instances.count ?? -1) found"
                    print("VISION \(kind.badge): \(found) in \(ms) ms")
                }
                if self.editKey == key {
                    self.photoView.refresh()
                    self.scheduleHistogram()
                    if self.appMode == .edit { self.rebuildMasksPanel() }
                }
            }
        }
    }

    private func scheduleHistogram() {
        guard appMode == .edit else { return }
        histToken += 1
        let token = histToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, token == self.histToken else { return }
            self.computeHistogram(token)
        }
    }

    private func computeHistogram(_ token: Int) {
        guard let base = photoView.source, sorter?.current != nil else {
            histogramView.bins = []
            return
        }
        let k = min(1, 720 / max(base.extent.width, base.extent.height))
        var proxy = base.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
        proxy = proxy.transformed(by: CGAffineTransform(translationX: -proxy.extent.minX, y: -proxy.extent.minY))
        let state = before ? EditState() : edit
        let vision = editKey.flatMap { visionCache[$0] }
        let headroom = sorter?.current.flatMap { store.best($0, mode: mode, noise: edit.noise)?.image.headroom } ?? 1
        let ctx = analysisContext
        let geometry: Geometry = cropTool ? .rotateOnly : .full
        histQueue.async { [weak self] in
            var img = Pipeline.render(base: proxy, state: state, vision: vision, k: k, overlay: nil, geometry: geometry)
            if headroom > 1.01, let f = CIFilter(name: "CIToneMapHeadroom") {
                f.setValue(img, forKey: kCIInputImageKey)
                f.setValue(headroom, forKey: "inputSourceHeadroom")
                f.setValue(Float(1), forKey: "inputTargetHeadroom")
                img = f.outputImage ?? img
            }
            let bins = Pipeline.histogram(of: img, context: ctx)
            DispatchQueue.main.async {
                guard let self, token == self.histToken else { return }
                self.histogramView.bins = bins
            }
        }
    }

    private func runTestKeys(_ keys: [Character]) {
        var delay = 2.5
        for k in keys {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.runTestAction(k)
                let times = self.frameTimes
                self.frameTimes = []
                let avg = times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count)
                print(String(format: "KEY '%@' → photo %d, %@, mode %@, zoom %d%%, edit: %@, frames %d avg %.1f ms max %.1f ms",
                             String(k), (self.sorter?.index ?? -1) + 1, self.appMode == .edit ? "EDIT" : "SORT", self.mode.label,
                             self.photoView.zoomPercent, self.edit.summary, times.count, avg, times.max() ?? 0))
                fflush(stdout)
            }
            delay += 1.6
        }
    }

    private func runTestAction(_ k: Character) {
        func setGlobal(_ p: Param, _ v: Double) {
            globalSlider(p, v, .began)
            globalSlider(p, v, .changed)
            globalSlider(p, v, .ended)
            syncGlobalSliders()
        }
        func setSelected(_ p: Param, _ v: Double) {
            guard let id = selectedMask else { return }
            maskValueChange(id, .began) { _ in }
            maskValueChange(id, .changed) { $0.adjust[p] = v }
            maskValueChange(id, .ended) { $0.adjust[p] = v }
        }
        switch k {
        case "C":
            setGlobal(.exposure, 0.3)
            setGlobal(.contrast, 25)
            setGlobal(.highlights, -60)
            setGlobal(.shadows, 40)
            setGlobal(.vibrance, 25)
        case "M":
            addMask(.subject)
            setSelected(.exposure, 0.8)
        case "N":
            addMask(.people)
            setSelected(.exposure, 0.8)
        case "G":
            addMask(.linear(x0: 0.5, y0: 0.98, x1: 0.5, y1: 0.55))
            setSelected(.exposure, -1.2)
        case "U":
            addMask(.radial(cx: 0.5, cy: 0.5, rx: 0.22, ry: 0.3))
            setSelected(.exposure, 0.7)
        case "I":
            if let id = selectedMask { mutateMask(id, rebuild: true) { $0.invert.toggle() } }
        case "K":
            addMask(.sky)
            setSelected(.exposure, -0.8)
        case "B":
            addMask(.brush(strokes: []))
            paint(CGPoint(x: 0.25, y: 0.5), false, .began)
            for i in 1...30 { paint(CGPoint(x: 0.25 + Double(i) * 0.015, y: 0.5 + sin(Double(i) / 5) * 0.08), false, .changed) }
            paint(CGPoint(x: 0.7, y: 0.5), false, .ended)
            paint(CGPoint(x: 0.45, y: 0.4), true, .began)
            paint(CGPoint(x: 0.5, y: 0.6), true, .ended)
            setSelected(.exposure, 1.2)
        case "T":
            setAspect(3)
            straightenChanged(4, .began)
            straightenChanged(4, .changed)
            straightenChanged(4, .ended)
        case "J":
            setCropTool(false)
        case "Q":
            NSApp.terminate(nil)
        case "R":
            setGlobal(.noise, 80)
        case "X":
            exportCurrent(nil)
        case "Y":
            let s = Sorter(root: sorter!.root, include: { _, _ in true })
            print("ALL PHOTOS \(s.items.count), edited keys \(editStore?.edits.count ?? 0)")
        default:
            if let code = Self.testKeyCodes[k] { _ = handle(keyCode: code, isRepeat: false) }
        }
    }

    @objc func chooseFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open This Folder"
        panel.message = "Pick the folder with the photos"
        if let s = sorter { panel.directoryURL = s.root }
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.open(root: url) }
        }
    }

    @objc func revealCurrent(_ sender: Any?) {
        if let url = sorter?.current { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc func undoAction(_ sender: Any?) {
        if appMode == .sort {
            undoMove()
            return
        }
        guard let previous = undoStack.popLast() else {
            toast.show("Nothing to undo", dot: nil)
            return
        }
        redoStack.append(edit)
        edit = previous
        afterHistoryJump()
        toast.show("Undone", dot: nil)
    }

    @objc func redoAction(_ sender: Any?) {
        guard appMode == .edit, let next = redoStack.popLast() else { return }
        undoStack.append(edit)
        edit = next
        afterHistoryJump()
        toast.show("Redone", dot: nil)
    }

    private func afterHistoryJump() {
        if let id = selectedMask, !edit.masks.contains(where: { $0.id == id }) { selectedMask = edit.masks.last?.id }
        syncGlobalSliders()
        ensureVision()
        rebuildMasksPanel()
        rebuildCropPanel()
        if cropTool, let c = edit.crop { cropOverlay.crop = c }
        updateOverlayTarget()
        photoView.contentChanged(reset: false)
        editChanged()
        saveEdit()
        focusStore()
    }

    private func setBrushRadius(_ v: Double) {
        brushRadiusPx = min(600, max(3, v))
        UserDefaults.standard.set(brushRadiusPx, forKey: "brushRadius")
        overlay.brushRadiusContent = CGFloat(brushRadiusPx)
        brushSizeRow?.value = brushRadiusPx
    }

    private func paint(_ p: CGPoint, _ erase: Bool, _ phase: Phase) {
        guard let id = selectedMask, let i = edit.masks.firstIndex(where: { $0.id == id }) else { return }
        let refining = !edit.masks[i].kind.isBrush
        var strokes: [Stroke]
        if refining {
            guard refineMode > 0 else { return }
            strokes = edit.masks[i].refine ?? []
        } else if case let .brush(existing) = edit.masks[i].kind {
            strokes = existing
        } else {
            return
        }
        let s = photoView.logicalSize
        let long = Double(max(s.width, s.height, 1))
        switch phase {
        case .began:
            beginChange()
            strokes.append(Stroke(points: [Double(p.x), Double(p.y)], radius: brushRadiusPx / long, erase: erase))
        case .changed, .ended:
            guard var last = strokes.popLast(), last.points.count >= 2 else { return }
            let lx = last.points[last.points.count - 2], ly = last.points[last.points.count - 1]
            let dist = hypot((Double(p.x) - lx) * Double(s.width), (Double(p.y) - ly) * Double(s.height))
            if dist > max(1.5, brushRadiusPx * 0.15) {
                last.points += [Double(p.x), Double(p.y)]
            }
            strokes.append(last)
        }
        if refining {
            edit.masks[i].refine = strokes
        } else {
            edit.masks[i].kind = .brush(strokes: strokes)
        }
        overlay.target = edit.masks[i]
        editChanged()
        if phase == .ended {
            saveEdit()
            DispatchQueue.main.async { [weak self] in self?.rebuildMasksPanel() }
        }
    }

    private func rebuildCropPanel() {
        let hasPhoto = sorter?.current != nil
        let c = edit.crop ?? Crop()
        var rows: [RowView] = [
            ButtonsRow([
                .init(title: cropTool ? "Done  (C)" : "Crop  (C)", enabled: hasPhoto) { [weak self] in
                    guard let self else { return }
                    self.setCropTool(!self.cropTool)
                },
                .init(title: "Reset", enabled: hasPhoto && edit.activeCrop != nil) { [weak self] in self?.resetCrop() },
            ]),
        ]
        let aspect = ChoiceRow(title: "", options: Crop.aspectNames, selected: c.aspect)
        aspect.onChange = { [weak self] i in self?.setAspect(i) }
        rows.append(aspect)
        let straighten = SliderRow(title: "Straighten", range: -45...45, value: c.angle, defaultValue: 0, step: 0.1,
                                   format: { abs($0) < 0.05 ? "0°" : String(format: "%+.1f°", $0) })
        straighten.onChange = { [weak self] v, phase in self?.straightenChanged(v, phase) }
        rows.append(straighten)
        let size = photoView.logicalSize
        if size.width > 0 {
            let r = c.pixelRect(in: size)
            rows.append(LabelRow(String(format: "Output %d × %d px%@", Int(r.width.rounded()), Int(r.height.rounded()), edit.activeCrop == nil ? " (full photo)" : ""), color: Theme.text3))
        }
        cropContent.setRows(rows)
        editDock?.relayout()
    }

    private func setCropTool(_ on: Bool) {
        guard on != cropTool else { return }
        if on {
            guard sorter?.current != nil else { return }
            if appMode != .edit { setAppMode(.edit) }
            if edit.crop == nil { edit.crop = Crop() }
            cropOverlay.crop = edit.crop ?? Crop()
            before = false
        } else if let c = edit.crop, c.isIdentity {
            edit.crop = nil
        }
        cropTool = on
        cropOverlay.isHidden = !on
        overlay.isHidden = on || appMode != .edit
        photoView.contentChanged(reset: true)
        photoView.refresh()
        rebuildCropPanel()
        saveEdit()
        scheduleHistogram()
        toast.show(on ? "Crop · drag the corners or the box · C or double-click when done" : (edit.activeCrop == nil ? "No crop" : "Crop applied"), dot: on ? Theme.accent : nil)
        window.makeFirstResponder(root)
    }

    private func cropChanged(_ c: Crop, _ phase: Phase) {
        switch phase {
        case .began:
            beginChange()
        case .changed:
            edit.crop = c
            editChanged()
        case .ended:
            edit.crop = c
            saveEdit()
            rebuildCropPanel()
        }
    }

    private func setAspect(_ i: Int) {
        let size = photoView.logicalSize
        guard sorter?.current != nil, size.width > 0 else { return }
        beginChange()
        edit.crop = (edit.crop ?? Crop()).withAspect(i, imageSize: size)
        if !cropTool { setCropTool(true) }
        cropOverlay.crop = edit.crop ?? Crop()
        photoView.contentChanged(reset: false)
        editChanged()
        saveEdit()
        rebuildCropPanel()
    }

    private func straightenChanged(_ v: Double, _ phase: Phase) {
        let size = photoView.logicalSize
        guard sorter?.current != nil, size.width > 0 else { return }
        switch phase {
        case .began:
            beginChange()
            if !cropTool { setCropTool(true) }
            var start = edit.crop ?? Crop()
            start.angle = 0
            cropAtStart = start
        case .changed, .ended:
            var c = cropAtStart ?? Crop()
            c.angle = v
            edit.crop = c.constrained(imageSize: size)
            cropOverlay.crop = edit.crop ?? Crop()
            editChanged()
            if phase == .ended {
                saveEdit()
                DispatchQueue.main.async { [weak self] in self?.rebuildCropPanel() }
            }
        }
    }

    private func resetCrop() {
        guard edit.crop != nil else { return }
        beginChange()
        edit.crop = cropTool ? Crop() : nil
        cropOverlay.crop = Crop()
        photoView.contentChanged(reset: true)
        editChanged()
        saveEdit()
        rebuildCropPanel()
    }

    @objc func copyEdits(_ sender: Any?) {
        clipboard = edit
        toast.show("Copied edits · \(edit.summary)", dot: Theme.accent)
    }

    @objc func pasteEdits(_ sender: Any?) {
        guard let c = clipboard, sorter?.current != nil else { return }
        beginChange()
        edit = c.copiedWithNewIDs()
        selectedMask = edit.masks.last?.id
        afterHistoryJump()
        toast.show("Pasted edits · \(edit.summary)", dot: Theme.accent)
    }

    @objc func resetEdits(_ sender: Any?) {
        guard !edit.isEmpty else { return }
        beginChange()
        edit = EditState()
        selectedMask = nil
        afterHistoryJump()
        toast.show("Edits reset · Z to undo", dot: nil)
    }

    @objc func exportCurrent(_ sender: Any?) {
        guard let s = sorter, let url = s.current, let key = editKey else { return }
        if edit.isEmpty {
            toast.show("No edits on this photo yet", dot: nil)
            return
        }
        saveJPG(key: key, url: url, state: edit, force: true)
    }

    @objc func exportAllEdited(_ sender: Any?) {
        guard let s = sorter, let es = editStore else { return }
        let all = Sorter(root: s.root, include: { u, _ in es.hasEdits(u) }).items
        guard !all.isEmpty else {
            toast.show("No edited photos yet", dot: nil)
            return
        }
        var queued = 0
        for url in all {
            let key = EditStore.key(for: url)
            let state = key == editKey ? edit : es.state(for: key)
            if saveJPG(key: key, url: url, state: state, force: false) { queued += 1 }
        }
        toast.show(queued == 0 ? "All \(all.count) edited JPGs are already up to date" : "Saving \(queued) edited JPG\(queued == 1 ? "" : "s")…", dot: queued == 0 ? Theme.ok : nil)
    }

    private func editedURL(for url: URL) -> URL? {
        guard let s = sorter else { return nil }
        let tag = s.binFor(url)?.path ?? "Unsorted"
        return s.root.appendingPathComponent("Edited", isDirectory: true)
            .appendingPathComponent(tag, isDirectory: true)
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".jpg")
    }

    private func relativePath(_ url: URL) -> String {
        guard let root = sorter?.root.path else { return url.path }
        let p = url.standardizedFileURL.path
        return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : p
    }

    private func isOurJPG(_ url: URL) -> Bool {
        guard let root = sorter?.root.path else { return false }
        return url.standardizedFileURL.path.hasPrefix(root + "/Edited/") && url.pathExtension.lowercased() == "jpg"
    }

    private func moveJPG(_ from: URL, to: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
            try fm.moveItem(at: from, to: to)
            pruneEmptyFolders(from: from.deletingLastPathComponent())
            return true
        } catch {
            return false
        }
    }

    private func pruneEmptyFolders(from folder: URL) {
        guard let root = sorter?.root else { return }
        let edited = root.appendingPathComponent("Edited").standardizedFileURL.path
        var dir = folder.standardizedFileURL
        let fm = FileManager.default
        while dir.path.hasPrefix(edited + "/") {
            let contents = (try? fm.contentsOfDirectory(atPath: dir.path))?.filter { $0 != ".DS_Store" } ?? ["x"]
            guard contents.isEmpty else { return }
            try? fm.removeItem(at: dir)
            dir = dir.deletingLastPathComponent()
        }
    }

    @discardableResult
    private func saveJPG(key: String, url: URL, state: EditState, force: Bool) -> Bool {
        guard let s = sorter, let es = editStore, let target = editedURL(for: url) else { return false }
        let fm = FileManager.default
        let record = es.exportRecord(key)
        let oldURL = record.map { s.root.appendingPathComponent($0.path) }
        if state.isEmpty {
            if let old = oldURL, isOurJPG(old), fm.fileExists(atPath: old.path) {
                try? fm.removeItem(at: old)
                pruneEmptyFolders(from: old.deletingLastPathComponent())
                toast.show("Removed \(old.lastPathComponent) from Edited · no edits left", dot: nil)
            }
            if record != nil { es.setExportRecord(nil, for: key) }
            return false
        }
        let hdr = mode == .hdr
        let fp = EditStore.fingerprint(state, hdr: hdr)
        let rel = relativePath(target)
        if !force, let r = record, r.hash == fp, let old = oldURL, fm.fileExists(atPath: old.path) {
            if r.path != rel, moveJPG(old, to: target) {
                es.setExportRecord(ExportRecord(path: rel, hash: fp), for: key)
                toast.show("Moved edited JPG to \(rel)", dot: Theme.ok)
            }
            return false
        }
        let vision = visionCache[key]?.copy()
        let ctx = exportContext
        let rootPath = s.root
        pendingSaves += 1
        updateStatus()
        let started = Date()
        Exporter.queue.async { [weak self] in
            let v = Exporter.completeVision(vision, for: state, url: url)
            let result = Result { try Exporter.export(url: url, state: state, vision: v, hdr: hdr, to: target, context: ctx) }
            AppController.onMain {
                guard let self else { return }
                self.pendingSaves -= 1
                switch result {
                case .success:
                    if let old = oldURL, old.standardizedFileURL.path != target.standardizedFileURL.path,
                       old.standardizedFileURL.path.hasPrefix(rootPath.path + "/Edited/"), fm.fileExists(atPath: old.path) {
                        try? fm.removeItem(at: old)
                        self.pruneEmptyFolders(from: old.deletingLastPathComponent())
                    }
                    es.setExportRecord(ExportRecord(path: rel, hash: fp), for: key)
                    self.toast.show(String(format: "Saved %@%@ · %.1f s", rel, hdr ? " (HDR)" : "", Date().timeIntervalSince(started)), dot: Theme.ok)
                    if self.testMode { print("SAVED \(rel)") }
                case let .failure(error):
                    self.toast.show("Couldn't save JPG: \(error.localizedDescription)", dot: Theme.danger)
                }
                self.updateInfo()
                self.updateStatus()
                if self.terminating && self.pendingSaves == 0 {
                    self.terminating = false
                    es.flush()
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
        return true
    }

    private func leaveCurrentPhoto() {
        guard let key = editKey, let s = sorter, let i = editIndex, i >= 0, i < s.items.count else { return }
        saveJPG(key: key, url: s.items[i], state: edit, force: false)
    }

    private func jpgStatus() -> (String, NSColor?) {
        guard let key = editKey, let s = sorter, let url = s.current else { return ("—", nil) }
        if edit.isEmpty { return ("None · edit to make one", Theme.text3) }
        if let r = editStore?.exportRecord(key), r.hash == EditStore.fingerprint(edit, hdr: mode == .hdr),
           FileManager.default.fileExists(atPath: s.root.appendingPathComponent(r.path).path),
           r.path == editedURL(for: url).map({ relativePath($0) }) {
            return (r.path, Theme.ok)
        }
        return ("Saves when you leave this photo", Theme.warn)
    }

    @objc func openExports(_ sender: Any?) {
        guard let s = sorter else { return }
        let folder = s.root.appendingPathComponent("Edited", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    @objc func toggleMode(_ sender: Any?) { setMode(mode.other) }
    @objc func menuFit(_ sender: Any?) { photoView.zoomToFit() }
    @objc func menuActual(_ sender: Any?) { photoView.zoomToActual(at: nil) }
    @objc func menuSortMode(_ sender: Any?) { setAppMode(.sort) }
    @objc func menuEditMode(_ sender: Any?) { setAppMode(.edit) }

    @objc func toggleBefore(_ sender: Any?) {
        guard !edit.isEmpty else {
            toast.show("No edits on this photo yet", dot: nil)
            return
        }
        before.toggle()
        toast.show(before ? "Before · original" : "After · with edits", dot: nil)
        photoView.contentChanged(reset: false)
        photoView.refresh()
        scheduleHistogram()
        updateInfo()
        updateStatus()
    }

    @objc func modeSegChanged(_ sender: NSSegmentedControl) {
        setAppMode(sender.selectedSegment == 0 ? .sort : .edit)
    }

    @objc func hdrSegChanged(_ sender: NSSegmentedControl) {
        setMode(sender.selectedSegment == 0 ? .hdr : .sdr)
    }

    @objc func zoomSegChanged(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { photoView.zoomToFit() } else { photoView.zoomToActual(at: nil) }
        window.makeFirstResponder(root)
    }

    @objc func filterChanged(_ sender: NSPopUpButton) {
        filterIndex = max(0, sender.indexOfSelectedItem)
        if let s = sorter { open(root: s.root) }
        window.makeFirstResponder(root)
    }
}
