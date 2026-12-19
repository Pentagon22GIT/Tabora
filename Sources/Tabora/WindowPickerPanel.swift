import AppKit
import CoreGraphics

typealias PickerPreviewCaptureAuthorization = () -> Bool
typealias PickerPreviewProvider = (
    WindowServerSelectionSnapshot,
    @escaping PickerPreviewCaptureAuthorization
) -> CGImage?

enum PickerPreviewWorkPolicy {
    static let totalPreviewByteBudget = 32 * 1024 * 1024
    static let bytesPerPixel = 4
    static let maximumCaptureAttempts = 3

    static func perImageByteBudget(candidateCount: Int) -> Int {
        guard candidateCount > 0 else { return 0 }
        return totalPreviewByteBudget / candidateCount
    }

    static func retryDelay(afterFailedAttempt attempt: Int) -> TimeInterval? {
        let delays: [TimeInterval] = [0.18, 0.55]
        guard delays.indices.contains(attempt) else { return nil }
        return delays[attempt]
    }
}

private extension ManagedWindow {
    var previewSubject: WindowServerSelectionSnapshot? {
        cgWindowID.map { WindowServerSelectionSnapshot(pid: pid, windowID: $0) }
    }
}

private final class PreviewImageLoader {
    private static let maximumPreviewPixelSize = CGSize(width: 680, height: 420)
    var isEnabled = true
    private let provider: PickerPreviewProvider
    private var perImageByteBudget: Int
    private var candidateIDs: Set<WindowServerSelectionSnapshot>
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "dev.pent.Tabora.preview-loader"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    // Reuse the established interactive readiness budget. Preview is derived
    // state: a slow Window Server capture may continue off-main, but the picker
    // must fall back to its placeholder instead of waiting behind it.
    private let presentationTimeout: TimeInterval = 0.45
    private var cache: [WindowServerSelectionSnapshot: NSImage] = [:]
    private var completed: Set<WindowServerSelectionSnapshot> = []
    private var placeholderDelivered: Set<WindowServerSelectionSnapshot> = []
    private var pending: [WindowServerSelectionSnapshot: [(NSImage?) -> Void]] = [:]
    private var operations: [WindowServerSelectionSnapshot: Operation] = [:]
    private var generation: UInt64 = 0

    init(
        provider: @escaping PickerPreviewProvider,
        candidateIDs: Set<WindowServerSelectionSnapshot>
    ) {
        self.candidateIDs = candidateIDs
        self.provider = provider
        perImageByteBudget = PickerPreviewWorkPolicy.perImageByteBudget(
            candidateCount: candidateIDs.count
        )
    }

    func updateCandidates(_ ids: Set<WindowServerSelectionSnapshot>) {
        guard ids != candidateIDs else { return }
        cancel()
        candidateIDs = ids
        perImageByteBudget = PickerPreviewWorkPolicy.perImageByteBudget(candidateCount: ids.count)
    }

    func request(_ window: ManagedWindow, completion: @escaping (NSImage?) -> Void) {
        guard isEnabled else { return }
        guard let key = window.previewSubject else { completion(nil); return }
        if completed.contains(key) {
            completion(cache[key])
            return
        }
        if pending[key] != nil {
            pending[key]?.append(completion)
            return
        }
        pending[key] = [completion]
        let timeout = presentationTimeout
        let requestGeneration = generation

        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.deliverTimeoutPlaceholder(key: key, generation: requestGeneration)
        }
        startCapture(
            key: key,
            generation: requestGeneration,
            attempt: 0
        )
    }

    private func startCapture(
        key: WindowServerSelectionSnapshot,
        generation: UInt64,
        attempt: Int
    ) {
        guard self.generation == generation, pending[key] != nil else { return }
        let provider = self.provider
        let byteBudget = perImageByteBudget
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard self != nil, let operation,
                  !operation.isCancelled else { return }
            let captureIsAuthorized: PickerPreviewCaptureAuthorization = {
                [weak operation] in
                operation?.isCancelled == false
            }
            let source = provider(key, captureIsAuthorized)
            // Picker cancellation invalidates presentation immediately. A
            // request that was waiting for the shared capture slot must not
            // become a late WindowServer capture or a retry after cancellation.
            guard captureIsAuthorized() else { return }
            let imageRef = source.flatMap { source in
                Self.makePreviewImage(
                    from: source,
                    byteBudget: byteBudget
                )
            }
            guard captureIsAuthorized() else { return }
            DispatchQueue.main.async { [weak self] in
                self?.finishRequest(
                    key: key,
                    imageRef: imageRef,
                    generation: generation,
                    attempt: attempt
                )
            }
        }
        operations[key] = operation
        Self.queue.addOperation(operation)
    }

    func cancel() {
        generation &+= 1
        operations.values.forEach { $0.cancel() }
        operations.removeAll()
        cache.removeAll()
        completed.removeAll()
        placeholderDelivered.removeAll()
        pending.removeAll()
    }

    private func deliverTimeoutPlaceholder(key: WindowServerSelectionSnapshot, generation: UInt64) {
        guard self.generation == generation,
              !completed.contains(key),
              placeholderDelivered.insert(key).inserted else { return }
        // The timeout is presentation-only. Keep subscribers until the actual
        // derived capture finishes so a late image can replace the placeholder
        // without rebuilding the picker or its transaction.
        let callbacks = pending[key] ?? []
        callbacks.forEach { $0(nil) }
    }

    private func finishRequest(
        key: WindowServerSelectionSnapshot,
        imageRef: CGImage?,
        generation: UInt64,
        attempt: Int
    ) {
        guard self.generation == generation else { return }
        operations.removeValue(forKey: key)
        if imageRef == nil,
           attempt + 1 < PickerPreviewWorkPolicy.maximumCaptureAttempts,
           let retryDelay = PickerPreviewWorkPolicy.retryDelay(
               afterFailedAttempt: attempt
           ) {
            DispatchQueue.main.asyncAfter(
                deadline: .now() + retryDelay
            ) { [weak self] in
                self?.startCapture(
                    key: key,
                    generation: generation,
                    attempt: attempt + 1
                )
            }
            return
        }
        let image = imageRef.map { NSImage(cgImage: $0, size: .zero) }
        if let image { cache[key] = image }
        guard completed.insert(key).inserted else { return }
        placeholderDelivered.remove(key)
        let callbacks = pending.removeValue(forKey: key) ?? []
        callbacks.forEach { $0(image) }
    }

    private static func makePreviewImage(
        from source: CGImage,
        byteBudget: Int
    ) -> CGImage? {
        let sourceSize = CGSize(
            width: CGFloat(source.width),
            height: CGFloat(source.height)
        )
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }

        let dimensionScale = min(min(
            maximumPreviewPixelSize.width / sourceSize.width,
            maximumPreviewPixelSize.height / sourceSize.height
        ), 1)
        var width = max(
            Int((sourceSize.width * dimensionScale).rounded(.down)),
            1
        )
        var height = max(
            Int((sourceSize.height * dimensionScale).rounded(.down)),
            1
        )
        guard byteBudget >= PickerPreviewWorkPolicy.bytesPerPixel else {
            return nil
        }
        let sourceCost = max(
            source.bytesPerRow * source.height,
            source.width * source.height
                * PickerPreviewWorkPolicy.bytesPerPixel
        )
        if dimensionScale == 1, sourceCost <= byteBudget {
            return source
        }
        let estimatedCost = width * height
            * PickerPreviewWorkPolicy.bytesPerPixel
        if estimatedCost > byteBudget {
            let budgetScale = sqrt(
                Double(byteBudget) / Double(estimatedCost)
            )
            width = max(
                Int((Double(width) * budgetScale).rounded(.down)),
                1
            )
            height = max(
                Int((Double(height) * budgetScale).rounded(.down)),
                1
            )
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
        )
        for _ in 0..<8 {
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else { return nil }
            let actualCost = max(
                context.bytesPerRow * height,
                width * height * PickerPreviewWorkPolicy.bytesPerPixel
            )
            if actualCost > byteBudget {
                let scale = min(
                    sqrt(Double(byteBudget) / Double(actualCost)) * 0.98,
                    0.98
                )
                width = max(Int((Double(width) * scale).rounded(.down)), 1)
                height = max(Int((Double(height) * scale).rounded(.down)), 1)
                continue
            }
            context.interpolationQuality = .high
            context.draw(
                source,
                in: CGRect(x: 0, y: 0, width: width, height: height)
            )
            guard let image = context.makeImage() else { return nil }
            let imageCost = max(
                image.bytesPerRow * image.height,
                image.width * image.height
                    * PickerPreviewWorkPolicy.bytesPerPixel
            )
            if imageCost <= byteBudget { return image }
            let scale = min(
                sqrt(Double(byteBudget) / Double(imageCost)) * 0.98,
                0.98
            )
            width = max(Int((Double(width) * scale).rounded(.down)), 1)
            height = max(Int((Double(height) * scale).rounded(.down)), 1)
        }
        return nil
    }
}

final class WindowPickerPanel: NSObject {
    private var panels: [NSPanel] = []
    private var onSelect: ((ManagedWindow, SnapZone) -> Void)?
    private var onCancel: (() -> Void)?
    private var previewLoader: PreviewImageLoader?
    private var selectionPending = false
    private let keyboard = PickerKeyMonitor()
    private var keyboardPointer: CGPoint?
    private weak var hoveredCard: WindowCardButton?
    private var regions: [PickerZoneView] = []
    private(set) var cursor: PickerGrid.Position?
    private var selectedCard: WindowCardButton? {
        guard let cursor, regions.indices.contains(cursor.region),
              regions[cursor.region].cards.indices.contains(cursor.index) else { return nil }
        return regions[cursor.region].cards[cursor.index]
    }

    func enableKeyboard(accepts: @escaping (Int, CGEventFlags, pid_t) -> PickerKey?) {
        guard !regions.isEmpty else { return }
        let generation = presentationGeneration
        keyboard.begin(onInterruption: { [weak self] in
            self?.keyboardInterrupted(generation: generation)
        }) { [weak self] code, flags, pid in
            guard let self, generation == self.presentationGeneration else { return false }
            guard let key = accepts(code, flags, pid) else {
                // Ordinary typing, app switching and foreign shortcuts belong to their original owner.
                self.relinquishKeyboard()
                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == self.presentationGeneration, !self.selectionPending else { return }
                    self.hide(notifyCancel: true)
                }
                return false
            }
            if key == .cancel || key == .confirm {
                // Leave the event callback before starting an AX readiness check.
                guard key == .cancel || self.selectedCard != nil else { return false }
                if key == .confirm && (self.selectionPending || self.queuedConfirm) { return true }
                self.queuedConfirm = key == .confirm
                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == self.presentationGeneration else { return }
                    if key == .cancel { self.hide(notifyCancel: true) }
                    else if self.queuedConfirm {
                        self.queuedConfirm = false
                        guard accepts(code, flags, pid) == .confirm else {
                            self.hide(notifyCancel: true)
                            return
                        }
                        self.moveOrConfirm(.confirm, validateReturn: { accepts(code, flags, pid) == .confirm })
                    }
                }
                return true
            }
            if self.queuedConfirm || self.selectionPending { return self.cursor != nil }
            return self.moveOrConfirm(key)
        }
    }

    private var queuedConfirm = false
    private var validatePendingReturn: (() -> Bool)?
    var hasPendingReturn: Bool { validatePendingReturn != nil }
    var pendingReturnIsValid: Bool {
        guard let validatePendingReturn else { return true } // mouse or direct selection
        return cursor != nil && validatePendingReturn()
    }

    func keyboardInterrupted(generation: UInt64) {
        guard generation == presentationGeneration else { return }
        // The tap is gone. Disarm Return immediately, keeping mouse input available.
        queuedConfirm = false
        clearCursor()
    }

    func relinquishKeyboard() {
        queuedConfirm = false
        keyboard.end()
        clearCursor()
    }

    private func clearCursor() {
        keyboardPointer = nil
        selectedCard?.highlightSelection(false)
        cursor = nil
    }

    @discardableResult
    func moveOrConfirm(_ key: PickerKey, validateReturn: (() -> Bool)? = nil) -> Bool {
        guard !selectionPending, !regions.isEmpty else { return false }
        if key == .confirm {
            guard let card = selectedCard else { return false }
            validatePendingReturn = validateReturn
            card.confirmSelection()
            return true
        }
        let source = selectedCard?.managedWindow
        guard let next = PickerGrid.move(key, from: cursor, in: regions.map(\.grid), matchingIndex: { r in
            source.flatMap { regions[r].index(of: $0) }
        }) else { return false }
        if next != cursor { focus(next) }
        return true
    }

    private func focus(_ position: PickerGrid.Position) {
        selectedCard?.highlightSelection(false)
        cursor = position
        guard let card = selectedCard else { clearCursor(); return }
        keyboardPointer = NSEvent.mouseLocation
        hoveredCard?.clearHover()
        hoveredCard = nil
        card.highlightSelection(true)
        card.scrollToVisible(card.bounds)
    }

    // Only a deliberate Option toggle can carry a selection across presentations.
    // Never leave Return armed on a replacement window.
    private func restoreFocus(of window: ManagedWindow, from zone: SnapZone) {
        let source = PickerGrid.cells(zone)
        let matches = regions.indices.compactMap { r -> PickerGrid.Position? in
            guard let i = regions[r].index(of: window) else { return nil }
            return .init(region: r, index: i)
        }
        if let next = matches.first(where: { regions[$0.region].zone == zone })
            ?? matches.first(where: { !source.intersection(PickerGrid.cells(regions[$0.region].zone)).isEmpty })
            ?? matches.first {
            focus(next)
        }
    }

    private(set) var presentationGeneration: UInt64 = 0
    var isVisible: Bool { !panels.isEmpty }

    func containsScreenPoint(_ point: CGPoint) -> Bool {
        panels.contains { NSMouseInRect(point, $0.frame, false) }
    }

    func show(
        windowsByZone: [SnapZone: [ManagedWindow]],
        zoneFrames: [SnapZone: CGRect],
        backdropFrames: [CGRect] = [],
        previewCandidates: [ManagedWindow]? = nil,
        previewsEnabled: Bool = true,
        previewProvider: @escaping PickerPreviewProvider,
        onCancel: @escaping () -> Void,
        onSelect: @escaping (ManagedWindow, SnapZone) -> Void
    ) {
        hide(notifyCancel: false)
        guard windowsByZone.values.contains(where: { !$0.isEmpty }),
              !zoneFrames.isEmpty else { return }
        self.onSelect = onSelect
        self.onCancel = onCancel
        let candidates = previewCandidates ?? windowsByZone.values.flatMap { $0 }
        let previewLoader = PreviewImageLoader(
            provider: previewProvider,
            candidateIDs: Set(candidates.compactMap(\.previewSubject))
        )
        previewLoader.isEnabled = previewsEnabled
        self.previewLoader = previewLoader

        buildPanels(
            windowsByZone: windowsByZone,
            zoneFrames: zoneFrames,
            backdropFrames: backdropFrames,
            previewLoader: previewLoader
        )
    }

    /// Rebuilds only picker geometry and selection ownership. The existing
    /// bounded loader/cache remains alive so a 3 / 4 layout toggle cannot
    /// recapture every candidate or briefly replace images with placeholders.
    @discardableResult
    func updateLayout(
        preservingOptionSelection: Bool = false,
        windowsByZone: [SnapZone: [ManagedWindow]],
        zoneFrames: [SnapZone: CGRect],
        backdropFrames: [CGRect] = [],
        previewCandidates: [ManagedWindow]? = nil,
        onCancel: @escaping () -> Void,
        onSelect: @escaping (ManagedWindow, SnapZone) -> Void
    ) -> Bool {
        guard let previewLoader,
              windowsByZone.values.contains(where: { !$0.isEmpty }),
              !zoneFrames.isEmpty else { return false }
        let candidates = previewCandidates ?? windowsByZone.values.flatMap { $0 }
        previewLoader.updateCandidates(Set(candidates.compactMap(\.previewSubject)))
        let prior = preservingOptionSelection && !selectionPending && !queuedConfirm
            ? selectedCard.map { ($0.managedWindow, $0.zone) } : nil
        relinquishKeyboard()
        regions.removeAll()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        self.onSelect = onSelect
        self.onCancel = onCancel
        allowAnotherSelection()
        buildPanels(
            windowsByZone: windowsByZone,
            zoneFrames: zoneFrames,
            backdropFrames: backdropFrames,
            previewLoader: previewLoader
        )
        if let (window, zone) = prior { restoreFocus(of: window, from: zone) }
        return !panels.isEmpty
    }

    private func buildPanels(
        windowsByZone: [SnapZone: [ManagedWindow]],
        zoneFrames: [SnapZone: CGRect],
        backdropFrames: [CGRect],
        previewLoader: PreviewImageLoader
    ) {

        presentationGeneration &+= 1
        let generation = presentationGeneration
        let cancel: () -> Void = { [weak self] in
            guard let self, self.presentationGeneration == generation else { return }
            self.hide(notifyCancel: true)
        }
        for frame in backdropFrames where frame.width > 1 && frame.height > 1 {
            let panel = makePanel(frame: frame)
            panel.contentView = PickerBackdropView(onCancel: cancel)
            panel.orderFrontRegardless()
            panels.append(panel)
        }

        for zone in SnapZone.allCases {
            guard let frame = zoneFrames[zone],
                  frame.width >= 80,
                  frame.height >= 80,
                  let windows = windowsByZone[zone],
                  !windows.isEmpty else { continue }
            let panel = makePanel(frame: frame)
            let content = PickerZoneView(
                windows: windows,
                zone: zone,
                previewLoader: previewLoader,
                selection: { [weak self] window, selectedZone in
                    guard let self, self.presentationGeneration == generation, !self.selectionPending else { return }
                    self.selectionPending = true
                    self.onSelect?(window, selectedZone)
                },
                onCancel: cancel
            )
            panel.contentView = content
            panel.orderFrontRegardless()
            content.layoutSubtreeIfNeeded()
            for card in content.cards {
                card.permitsHover = { [weak self] card in
                    guard let self, generation == self.presentationGeneration else { return false }
                    // Scrolling content under a stationary pointer also generates mouseEntered.
                    if let pointer = self.keyboardPointer {
                        guard NSEvent.mouseLocation != pointer, !self.queuedConfirm, !self.selectionPending else { return false }
                        self.clearCursor()
                    }
                    self.hoveredCard = card
                    return true
                }
            }
            regions.append(content)
            panels.append(panel)
        }
        regions.sort { PickerGrid.precedes($0.zone, $1.zone) }
        if panels.isEmpty {
            hide(notifyCancel: true)
        }
    }

    func setPreviewAccess(_ enabled: Bool) {
        previewLoader?.isEnabled = enabled
        previewLoader?.cancel()
        for panel in panels {
            (panel.contentView as? PickerZoneView)?.resetPreviews(enabled: enabled)
        }
    }

    func allowAnotherSelection() {
        validatePendingReturn = nil
        selectionPending = false
    }

    func hide(notifyCancel: Bool = false) {
        relinquishKeyboard()
        regions.removeAll()
        presentationGeneration &+= 1
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        let cancel = onCancel
        onSelect = nil
        onCancel = nil
        previewLoader?.cancel()
        previewLoader = nil
        allowAnotherSelection()
        if notifyCancel { cancel?() }
    }

    private func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        return panel
    }
}

private final class PickerMaterialView: NSVisualEffectView {
    init() {
        super.init(frame: .zero)
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        updateMaterial()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMaterial()
    }

    private func updateMaterial() {
        material = InterfacePalette.pickerMaterial(for: effectiveAppearance)
        layer?.backgroundColor = layerColor(InterfacePalette.pickerTint)
    }
}

private final class PickerBackdropView: NSView {
    private let effectView = PickerMaterialView()
    private let onCancel: () -> Void

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(effectView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        effectView.frame = bounds
    }

    override func mouseDown(with event: NSEvent) {
        onCancel()
    }
}

private final class PickerZoneView: NSView {
    private let previewLoader: PreviewImageLoader
    private let onCancel: () -> Void
    private let effectView = PickerMaterialView()
    private let scrollView = NSScrollView()
    private let canvas = CenteredCardCanvas()
    var cards: [WindowCardButton] { canvas.cards }
    let zone: SnapZone
    var grid: PickerGrid {
        PickerGrid(zone: zone, count: cards.count)
    }

    func index(of target: ManagedWindow) -> Int? {
        cards.firstIndex {
            let candidate = $0.managedWindow
            return candidate.pid == target.pid && candidate.cgWindowID == target.cgWindowID
                && CFEqual(candidate.element, target.element)
        }
    }
    private var scrollObserver: NSObjectProtocol?
    private var lastPreviewScrollOrigin = CGPoint.zero

    init(
        windows: [ManagedWindow],
        zone: SnapZone,
        previewLoader: PreviewImageLoader,
        selection: @escaping (ManagedWindow, SnapZone) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.zone = zone
        self.previewLoader = previewLoader
        self.onCancel = onCancel
        super.init(frame: .zero)
        build(windows: windows, zone: zone, selection: selection)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
    }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        scrollView.frame = bounds
        canvas.viewportSize = bounds.size
        canvas.frame.size.width = bounds.width
        canvas.relayout()
        // Large displays can expose more than the historical first 12 cards.
        // Request the actual visible range after geometry settles so an
        // on-screen candidate never waits for a synthetic scroll event.
        canvas.loadPreviews(
            near: scrollView.contentView.bounds,
            prefetchCount: 6,
            using: previewLoader
        )
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !containsCard(at: point) else { return }
        onCancel()
    }

    private func containsCard(at point: CGPoint) -> Bool {
        guard let hit = hitTest(point) else { return false }
        var current: NSView? = hit
        while let view = current {
            if view is WindowCardButton { return true }
            current = view.superview
        }
        return false
    }

    private func build(
        windows: [ManagedWindow],
        zone: SnapZone,
        selection: @escaping (ManagedWindow, SnapZone) -> Void
    ) {
        wantsLayer = true

        addSubview(effectView)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = canvas
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)

        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.handlePreviewScroll()
        }

        canvas.onBackgroundClick = { [weak self] in self?.onCancel() }
        for window in windows {
            let card = WindowCardButton(window: window, zone: zone, actionHandler: selection)
            canvas.addCard(card)
        }
        canvas.loadInitialPreviews(count: 12, using: previewLoader)
    }

    func resetPreviews(enabled: Bool) {
        canvas.clearPreviews()
        if enabled {
            canvas.loadPreviews(near: scrollView.contentView.bounds, prefetchCount: 6, using: previewLoader)
        }
    }

    private func handlePreviewScroll() {
        let origin = scrollView.contentView.bounds.origin
        guard origin != lastPreviewScrollOrigin else { return }
        lastPreviewScrollOrigin = origin
        canvas.loadPreviews(
            near: scrollView.contentView.bounds,
            prefetchCount: 6,
            using: previewLoader
        )
    }
}

/// Top-left coordinates shared by the actual panel and the miniature desktop.
struct PickerCardLayout {
    let columns: Int
    let size: CGSize
    private let origin: CGPoint
    private let cardSize: CGSize
    private let horizontalPadding: CGFloat = 34
    private let verticalPadding: CGFloat = 34
    private let spacingX: CGFloat = 22
    private let spacingY: CGFloat = 26

    init(viewportSize: CGSize, count: Int) {
        let effectiveHorizontalPadding = min(horizontalPadding, max(viewportSize.width * 0.08, 8))
        let effectiveVerticalPadding = min(verticalPadding, max(viewportSize.height * 0.08, 8))
        let available = max(viewportSize.width - effectiveHorizontalPadding * 2, 1)
        let preferredWidth = min(max(available * 0.34, 180), 340)
        columns = max(1, Int((available + spacingX) / (preferredWidth + spacingX)))
        let cardWidth = min(340, max(64, (available - CGFloat(max(columns - 1, 0)) * spacingX) / CGFloat(columns)))
        let previewHeight = cardWidth < 160 ? min(cardWidth, 88) : cardWidth * 0.60
        let cardHeight = min(max(64, viewportSize.height - 2*effectiveVerticalPadding), previewHeight + (cardWidth < 120 ? 0 : 34))
        let rows = max(1, Int(ceil(Double(count) / Double(columns))))
        let contentHeight = CGFloat(rows) * cardHeight + CGFloat(max(rows - 1, 0)) * spacingY
        let canvasHeight = max(viewportSize.height, contentHeight + effectiveVerticalPadding * 2)
        size = CGSize(width: viewportSize.width, height: canvasHeight)

        let totalWidth = CGFloat(columns) * cardWidth + CGFloat(max(columns - 1, 0)) * spacingX
        let startX = max((viewportSize.width - totalWidth) / 2, effectiveHorizontalPadding)
        let startY = max((canvasHeight - contentHeight) / 2, effectiveVerticalPadding)

        origin = CGPoint(x: startX, y: startY)
        cardSize = CGSize(width: cardWidth, height: cardHeight)
    }

    func frame(at index: Int) -> CGRect {
        CGRect(x: origin.x + CGFloat(index % columns) * (cardSize.width + spacingX),
               y: origin.y + CGFloat(index / columns) * (cardSize.height + spacingY),
               width: cardSize.width, height: cardSize.height)
    }
}

private final class CenteredCardCanvas: NSView {
    var viewportSize: CGSize = .zero
    var onBackgroundClick: (() -> Void)?
    private(set) var cards: [WindowCardButton] = []
    override var isFlipped: Bool { true }

    func addCard(_ card: WindowCardButton) {
        cards.append(card)
        addSubview(card)
    }

    func clearPreviews() { cards.forEach { $0.clearPreview() } }

    func loadInitialPreviews(count: Int, using loader: PreviewImageLoader) {
        cards.prefix(max(count, 0)).forEach { $0.loadPreview(using: loader) }
    }

    func loadPreviews(near visibleRect: CGRect, prefetchCount: Int, using loader: PreviewImageLoader) {
        let visibleIndices = cards.indices.filter { cards[$0].frame.intersects(visibleRect) }
        guard let first = visibleIndices.first, let last = visibleIndices.last else { return }
        let start = max(first - max(prefetchCount, 0), 0)
        let end = min(last + max(prefetchCount, 0), cards.count - 1)
        guard start <= end else { return }
        for index in start...end {
            cards[index].loadPreview(using: loader)
        }
    }

    func relayout() {
        guard viewportSize.width > 0 else { return }

        let layout = PickerCardLayout(viewportSize: viewportSize, count: cards.count)
        frame.size = layout.size
        for (index, card) in cards.enumerated() {
            card.frame = layout.frame(at: index)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard cards.allSatisfy({ !$0.frame.contains(point) }) else { return }
        onBackgroundClick?()
    }
}

private final class WindowCardButton: NSButton {
    let managedWindow: ManagedWindow
    let zone: SnapZone
    private let actionHandler: (ManagedWindow, SnapZone) -> Void
    private let previewView = NSImageView()
    private let placeholderIconView = NSImageView()
    private let titleField = NSTextField.primaryLabel("")
    private var tracking: NSTrackingArea?
    private var didRequestPreview = false

    init(window: ManagedWindow, zone: SnapZone, actionHandler: @escaping (ManagedWindow, SnapZone) -> Void) {
        self.managedWindow = window
        self.zone = zone
        self.actionHandler = actionHandler
        super.init(frame: .zero)
        target = self
        action = #selector(selectWindow)
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        build(window)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let iconOnly = bounds.width < 120 || bounds.height < 100
        let compact = bounds.width < 160
        let titleHeight: CGFloat = 24
        titleField.isHidden = iconOnly
        previewView.isHidden = compact
        placeholderIconView.isHidden = previewView.image != nil && !compact
        previewView.frame = CGRect(x: 0, y: titleHeight + 8, width: bounds.width, height: max(bounds.height - titleHeight - 8, 0))
        let iconSide = min(iconOnly ? 52 : 64, max(min(bounds.width, bounds.height) - 16, 24))
        placeholderIconView.frame = CGRect(
            x: bounds.midX - iconSide / 2,
            y: (iconOnly ? bounds.midY : previewView.frame.midY) - iconSide / 2,
            width: iconSide,
            height: iconSide
        )
        titleField.frame = CGRect(x: 9, y: 6, width: max(bounds.width - 18, 0), height: titleHeight)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    private func build(_ window: ManagedWindow) {
        previewView.imageScaling = .scaleProportionallyUpOrDown
        previewView.wantsLayer = true
        previewView.layer?.cornerRadius = 6
        previewView.layer?.masksToBounds = true
        previewView.layer?.borderWidth = 0
        updateThumbnailColors()

        placeholderIconView.image = window.appIcon
        placeholderIconView.imageScaling = .scaleProportionallyDown

        titleField.stringValue = window.title
        titleField.font = .systemFont(ofSize: 13, weight: .medium)
        titleField.alignment = .left
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.textColor = InterfacePalette.primaryText

        addSubview(previewView)
        addSubview(placeholderIconView)
        addSubview(titleField)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateThumbnailColors()
    }

    private func updateThumbnailColors() {
        layer?.borderColor = layerColor(.controlAccentColor)
        layer?.cornerRadius = 8
        previewView.layer?.borderColor = layerColor(.controlAccentColor)
        previewView.layer?.backgroundColor = layerColor(InterfacePalette.thumbnailFill)
    }

    func clearPreview() {
        didRequestPreview = false
        previewView.image = nil
        placeholderIconView.isHidden = false
    }

    func loadPreview(using loader: PreviewImageLoader) {
        guard !didRequestPreview else { return }
        didRequestPreview = true
        loader.request(managedWindow) { [weak self] image in
            guard let self, let image else { return }
            self.previewView.image = image
            self.placeholderIconView.isHidden = !self.previewView.isHidden
        }
    }

    var permitsHover: ((WindowCardButton) -> Bool)?

    func clearHover() {
        previewView.layer?.borderWidth = 0
    }

    override func mouseEntered(with event: NSEvent) {
        guard permitsHover?(self) != false else { return }
        previewView.layer?.borderWidth = 3
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func highlightSelection(_ selected: Bool) {
        layer?.borderWidth = selected ? 3 : 0
        if selected { previewView.layer?.borderWidth = 0 }
    }

    func confirmSelection() { selectWindow() }

    @objc private func selectWindow() {
        actionHandler(managedWindow, zone)
    }
}
