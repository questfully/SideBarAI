import AppKit
import Observation
import SwiftUI

enum SidebarFramePlacement {
    static func isAttached(
        _ frame: CGRect,
        to visibleFrame: CGRect,
        threshold: CGFloat,
        edge: SidebarEdge = .right
    ) -> Bool {
        edgeDistance(for: frame, to: visibleFrame, edge: edge) <= threshold
    }

    /// `current` is the edge the panel was attached to before it was dragged.
    static func nearestEdge(
        for frame: CGRect,
        to visibleFrame: CGRect,
        threshold: CGFloat,
        current: SidebarEdge? = nil
    ) -> SidebarEdge? {
        // A panel about as long as the screen is always near both ends, so those say nothing about where it was dropped.
        let fillsWidth = visibleFrame.width - frame.width < threshold * 2
        let fillsHeight = visibleFrame.height - frame.height < threshold * 2
        let candidates = SidebarEdge.allCases.filter {
            $0 == current || !($0.isHorizontal ? fillsHeight : fillsWidth)
        }
        guard let edge = candidates.min(by: { first, second in
            edgeDistance(for: frame, to: visibleFrame, edge: first)
                < edgeDistance(for: frame, to: visibleFrame, edge: second)
        }),
        isAttached(frame, to: visibleFrame, threshold: threshold, edge: edge) else {
            return nil
        }
        return edge
    }

    static func attachedFrame(
        _ frame: CGRect,
        size: CGSize,
        to visibleFrame: CGRect,
        edge: SidebarEdge,
        preservingPosition: CGFloat? = nil
    ) -> CGRect {
        let maximumX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
        let maximumY = max(visibleFrame.minY, visibleFrame.maxY - size.height)
        let centeredX = visibleFrame.midX - size.width / 2
        let centeredY = visibleFrame.midY - size.height / 2

        var result = frame
        result.size = size
        switch edge {
        case .left:
            result.origin.x = visibleFrame.minX
            result.origin.y = min(
                max(preservingPosition ?? centeredY, visibleFrame.minY),
                maximumY
            )
        case .right:
            result.origin.x = maximumX
            result.origin.y = min(
                max(preservingPosition ?? centeredY, visibleFrame.minY),
                maximumY
            )
        case .top:
            result.origin.x = min(
                max(preservingPosition ?? centeredX, visibleFrame.minX),
                maximumX
            )
            result.origin.y = maximumY
        case .bottom:
            result.origin.x = min(
                max(preservingPosition ?? centeredX, visibleFrame.minX),
                maximumX
            )
            result.origin.y = visibleFrame.minY
        }
        return result
    }

    static func clamped(_ frame: CGRect, to visibleFrame: CGRect) -> CGRect {
        var result = frame
        let maximumX = max(visibleFrame.minX, visibleFrame.maxX - result.width)
        let maximumY = max(visibleFrame.minY, visibleFrame.maxY - result.height)
        result.origin.x = min(max(result.origin.x, visibleFrame.minX), maximumX)
        result.origin.y = min(max(result.origin.y, visibleFrame.minY), maximumY)
        return result
    }

    static func nearestVisibleFrame(
        to frame: CGRect,
        among visibleFrames: [CGRect]
    ) -> CGRect? {
        visibleFrames
            .filter { !$0.isEmpty }
            .min { distanceSquared(from: frame, to: $0) < distanceSquared(from: frame, to: $1) }
    }

    /// Index of the display the rail belongs on: the saved one while it is connected, otherwise the main one.
    static func displayIndex(for saved: RailPosition?, among displays: [String]) -> Int? {
        displays.firstIndex { $0 == saved?.display } ?? displays.indices.first
    }

    /// How far along the edge a point lies: 0 = left or bottom, 1 = right or top.
    static func fraction(of center: CGPoint, along edge: SidebarEdge, in visibleFrame: CGRect) -> CGFloat {
        let fraction = edge.isHorizontal
            ? (center.x - visibleFrame.minX) / visibleFrame.width
            : (center.y - visibleFrame.minY) / visibleFrame.height
        return fraction.isFinite ? min(max(fraction, 0), 1) : 0.5
    }

    /// Attached to the edge, centred on the fraction as far as the screen allows.
    static func attachedFrame(
        size: CGSize,
        centeredAt fraction: CGFloat,
        along edge: SidebarEdge,
        in visibleFrame: CGRect
    ) -> CGRect {
        attachedFrame(
            .zero,
            size: size,
            to: visibleFrame,
            edge: edge,
            preservingPosition: edge.isHorizontal
                ? visibleFrame.minX + visibleFrame.width * fraction - size.width / 2
                : visibleFrame.minY + visibleFrame.height * fraction - size.height / 2
        )
    }

    static func panelSize(
        for mode: SidebarModel.Mode,
        metrics: RailMetrics,
        dashboardHeight: CGFloat,
        in visibleFrame: CGRect
    ) -> CGSize {
        var size: CGSize
        switch mode {
        case .tucked:
            size = metrics.size
            if metrics.isHorizontal {
                size.height = RailMetrics.tuckedThickness
            } else {
                size.width = RailMetrics.tuckedThickness
            }
        case .rail:
            size = metrics.size
        case .dashboard:
            let wanted = dashboardHeight > 0 ? ceil(dashboardHeight) : 560
            size = CGSize(width: RailMetrics.dashboardWidth, height: min(max(wanted, 240), visibleFrame.height - 24))
        }
        return CGSize(width: min(size.width, visibleFrame.width), height: min(size.height, visibleFrame.height))
    }

    /// The same panel with a new height. The header stays where it is, except on the bottom edge.
    static func resized(_ frame: CGRect, height: CGFloat, keepingBottom: Bool, in visibleFrame: CGRect) -> CGRect {
        var result = frame
        result.size.height = height
        if !keepingBottom { result.origin.y = frame.maxY - height }
        return clamped(result, to: visibleFrame)
    }

    static func peekOrigin(
        for frame: CGRect,
        peekSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat
    ) -> CGFloat {
        horizontalPeekOrigin(
            for: frame,
            peekSize: peekSize,
            visibleFrame: visibleFrame,
            gap: gap,
            preferLeft: true
        )
    }

    static func peekFrame(
        for frame: CGRect,
        peekSize: CGSize,
        visibleFrame: CGRect,
        edge: SidebarEdge?,
        gap: CGFloat
    ) -> CGRect {
        var result = CGRect(origin: .zero, size: peekSize)
        let minimumX = visibleFrame.minX
        let maximumX = max(minimumX, visibleFrame.maxX - peekSize.width)
        let minimumY = visibleFrame.minY
        let maximumY = max(minimumY, visibleFrame.maxY - peekSize.height)

        switch edge {
        case .left:
            result.origin.x = horizontalPeekOrigin(
                for: frame,
                peekSize: peekSize,
                visibleFrame: visibleFrame,
                gap: gap,
                preferLeft: false
            )
            result.origin.y = min(max(frame.midY - peekSize.height / 2, minimumY), maximumY)
        case .right, nil:
            result.origin.x = peekOrigin(
                for: frame,
                peekSize: peekSize,
                visibleFrame: visibleFrame,
                gap: gap
            )
            result.origin.y = min(max(frame.midY - peekSize.height / 2, minimumY), maximumY)
        case .top:
            result.origin.x = min(max(frame.midX - peekSize.width / 2, minimumX), maximumX)
            result.origin.y = verticalPeekOrigin(
                for: frame,
                peekSize: peekSize,
                visibleFrame: visibleFrame,
                gap: gap,
                preferBelow: true
            )
        case .bottom:
            result.origin.x = min(max(frame.midX - peekSize.width / 2, minimumX), maximumX)
            result.origin.y = verticalPeekOrigin(
                for: frame,
                peekSize: peekSize,
                visibleFrame: visibleFrame,
                gap: gap,
                preferBelow: false
            )
        }
        return result
    }

    /// The bubble side facing the rail. AppKit's y axis points up, SwiftUI's down.
    static func peekTailEdge(peek: CGRect, panel: CGRect) -> Edge {
        if peek.minX >= panel.maxX { return .leading }
        if peek.maxX <= panel.minX { return .trailing }
        return peek.minY >= panel.maxY ? .bottom : .top
    }

    /// Points at the tile, but never into the rounded corners of the bubble.
    static func peekTail(peek: CGRect, tile: CGRect) -> PeekTail {
        let edge = peekTailEdge(peek: peek, panel: tile)
        let isBesideTile = edge == .leading || edge == .trailing
        let length = max(isBesideTile ? peek.height : peek.width, 1)
        let offset = isBesideTile ? peek.maxY - tile.midY : tile.midX - peek.minX
        let margin = min(28, length / 2)
        return PeekTail(edge: edge, position: min(max(offset, margin), length - margin) / length)
    }

    /// Negative past the edge: a panel dropped half outside belongs to that edge most of all.
    private static func edgeDistance(
        for frame: CGRect,
        to visibleFrame: CGRect,
        edge: SidebarEdge
    ) -> CGFloat {
        switch edge {
        case .left:
            frame.minX - visibleFrame.minX
        case .right:
            visibleFrame.maxX - frame.maxX
        case .top:
            visibleFrame.maxY - frame.maxY
        case .bottom:
            frame.minY - visibleFrame.minY
        }
    }

    private static func distanceSquared(from frame: CGRect, to visibleFrame: CGRect) -> CGFloat {
        let horizontalDistance: CGFloat
        if frame.maxX < visibleFrame.minX {
            horizontalDistance = visibleFrame.minX - frame.maxX
        } else if visibleFrame.maxX < frame.minX {
            horizontalDistance = frame.minX - visibleFrame.maxX
        } else {
            horizontalDistance = 0
        }

        let verticalDistance: CGFloat
        if frame.maxY < visibleFrame.minY {
            verticalDistance = visibleFrame.minY - frame.maxY
        } else if visibleFrame.maxY < frame.minY {
            verticalDistance = frame.minY - visibleFrame.maxY
        } else {
            verticalDistance = 0
        }

        return horizontalDistance * horizontalDistance + verticalDistance * verticalDistance
    }

    private static func horizontalPeekOrigin(
        for frame: CGRect,
        peekSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat,
        preferLeft: Bool
    ) -> CGFloat {
        let leftOrigin = frame.minX - gap - peekSize.width
        let rightOrigin = frame.maxX + gap
        let minimumX = visibleFrame.minX
        let maximumX = max(minimumX, visibleFrame.maxX - peekSize.width)
        let leftFits = leftOrigin >= minimumX
        let rightFits = rightOrigin <= maximumX
        let origin: CGFloat

        if preferLeft {
            origin = leftFits || !rightFits ? leftOrigin : rightOrigin
        } else {
            origin = rightFits || !leftFits ? rightOrigin : leftOrigin
        }
        return min(max(origin, minimumX), maximumX)
    }

    private static func verticalPeekOrigin(
        for frame: CGRect,
        peekSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat,
        preferBelow: Bool
    ) -> CGFloat {
        let belowOrigin = frame.minY - gap - peekSize.height
        let aboveOrigin = frame.maxY + gap
        let minimumY = visibleFrame.minY
        let maximumY = max(minimumY, visibleFrame.maxY - peekSize.height)
        let belowFits = belowOrigin >= minimumY
        let aboveFits = aboveOrigin <= maximumY
        let origin: CGFloat

        if preferBelow {
            origin = belowFits || !aboveFits ? belowOrigin : aboveOrigin
        } else {
            origin = aboveFits || !belowFits ? aboveOrigin : belowOrigin
        }
        return min(max(origin, minimumY), maximumY)
    }
}

struct PanelLifecycleState: Equatable {
    private(set) var isDragging = false
    private(set) var isShutdown = false

    mutating func beginDragging() {
        guard !isShutdown else { return }
        isDragging = true
    }

    mutating func finishDragging() {
        isDragging = false
    }

    mutating func resetForHide() {
        isDragging = false
    }

    mutating func shutdown() {
        isDragging = false
        isShutdown = true
    }
}

/// Places the sidebar and the peek bubble, and decides what the sidebar shows.
@MainActor
final class EdgePanelController: NSObject, NSWindowDelegate {
    private enum Metrics {
        static let peekWidth: CGFloat = 300
        static let peekGap: CGFloat = 10
        static let attachmentThreshold: CGFloat = 72
        /// Less than this is a click on the grip, not a move.
        static let dragThreshold: CGFloat = 3
    }

    private static let pointerEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown]

    private let store: UsageStore
    private let settings: AppSettings
    private let model: SidebarModel
    private let panel: EdgePanel
    private let peekPanel: EdgePanel
    private let hostingView: NSHostingView<SidebarRootView>
    private var peekHost: NSHostingController<PeekView>?

    /// What the panel shows or is on its way to; `model.mode` follows once an exit has finished.
    /// `.tucked` also stands for a hidden panel.
    private var target = SidebarModel.Mode.tucked {
        didSet { updateGlobalPointerMonitor() }
    }
    /// Makes the end of an outdated exit do nothing.
    private var generation = 0
    private var lifecycleState = PanelLifecycleState() {
        didSet { updateGlobalPointerMonitor() }
    }
    private var peekedRecordID: String? {
        didSet { updateGlobalPointerMonitor() }
    }
    private var autoHide: Bool {
        didSet { updateGlobalPointerMonitor() }
    }
    /// Centre of a panel that is not attached to an edge; an attached one follows `settings.railPosition`.
    private var detachedCenter: CGPoint? {
        didSet {
            model.isDetached = detachedCenter != nil
            updateGlobalPointerMonitor()
        }
    }

    /// Closing arms only after the pointer reaches the dashboard, so opening it from the menu or at startup is not
    /// undone by the next mouse move elsewhere.
    private var pointerWasInside = false
    private var pendingPeekID: String?
    private var peekPointer = CGPoint.zero
    private var openedAt = Date.distantPast
    private var dragOrigin: CGPoint?
    private var isPositioningPanel = false

    private var peekTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?

    init(store: UsageStore, showSettings: @escaping () -> Void, showInsights: @escaping () -> Void) {
        let settings = store.settings
        let model = SidebarModel(edge: settings.edge)
        self.store = store
        self.settings = settings
        self.model = model
        panel = EdgePanel(size: NSSize(width: 64, height: 140))
        peekPanel = EdgePanel(size: NSSize(width: Metrics.peekWidth, height: 240))
        hostingView = NSHostingView(rootView: SidebarRootView(store: store, model: model))
        autoHide = settings.autoHide
        super.init()

        let contentView = PointerTrackingView(frame: NSRect(origin: .zero, size: panel.frame.size))
        contentView.onCrossing = { [weak self] in self?.pointerMoved() }
        // The controller decides the size, not the content.
        hostingView.sizingOptions = []
        hostingView.frame = contentView.bounds
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)
        panel.contentView = contentView
        panel.delegate = self
        panel.isMovableByWindowBackground = true
        panel.onEscape = { [weak self] in self?.close() }

        model.open = { [weak self] recordID in self?.open(recordID) }
        model.close = { [weak self] in self?.close() }
        model.hide = { [weak self] in self?.hide() }
        model.peek = { [weak self] recordID, isHovering in self?.hoverTile(recordID, isHovering: isHovering) }
        model.showSettings = showSettings
        model.showInsights = showInsights

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        // AppKit delivers monitor events on the main thread.
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.pointerEvents) { [weak self] event in
            let isMouseUp = event.type == .leftMouseUp
            MainActor.assumeIsolated { self?.handlePointerEvent(isMouseUp: isMouseUp) }
            return event
        }
        observeChanges()
    }

    func shutdown() {
        lifecycleState.shutdown()
        hide()
        if let localEventMonitor { NSEvent.removeMonitor(localEventMonitor) }
        localEventMonitor = nil
        NotificationCenter.default.removeObserver(self)
    }

    var isVisible: Bool { panel.isVisible }

    var isExpanded: Bool { target == .dashboard }

    /// nil while the panel floats free.
    var attachedEdge: SidebarEdge? { model.isDetached ? nil : model.edge }

    func show() {
        guard !lifecycleState.isShutdown, !panel.isVisible else { return }
        present(restingMode)
    }

    func hide() {
        lifecycleState.resetForHide()
        cancelCollapse()
        dismissPeek()
        generation &+= 1
        target = .tucked
        panel.acceptsKey = false
        panel.orderOut(nil)
    }

    func toggleVisibility() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    /// Shows the sidebar if needed. Only `withKeyboard` takes the keyboard from the app in use.
    func open(_ recordID: String? = nil, withKeyboard: Bool = false) {
        guard !lifecycleState.isShutdown, !lifecycleState.isDragging else { return }
        cancelCollapse()
        dismissPeek()
        model.focusedRecordID = recordID
        if target != .dashboard {
            pointerWasInside = false
            openedAt = Date()
        }
        if panel.isVisible {
            transition(to: .dashboard)
        } else {
            present(.dashboard)
        }
        if withKeyboard {
            panel.acceptsKey = true
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(hostingView)
        }
    }

    func close() {
        guard target == .dashboard else { return }
        cancelCollapse()
        transition(to: restingMode)
    }

    func toggleDashboard() {
        if isExpanded {
            close()
        } else {
            open(withKeyboard: true)
        }
    }

    func attach(to edge: SidebarEdge) {
        cancelCollapse()
        dismissPeek()
        lifecycleState.finishDragging()
        if let center = detachedCenter {
            savePosition(center: center, along: edge)
            detachedCenter = nil
        }
        settings.edge = edge
        model.edge = edge
        layout()
        settle()
    }

    /// What the sidebar shows while nobody uses it.
    private var restingMode: SidebarModel.Mode {
        guard autoHide, !model.isDetached else { return .rail }
        let isPointerOnRail = panel.isVisible && (frame(for: .rail)?.contains(NSEvent.mouseLocation) ?? false)
        return isPointerOnRail ? .rail : .tucked
    }

    private func settle() {
        if target != .dashboard { transition(to: restingMode) }
    }

    private func transition(to mode: SidebarModel.Mode) {
        guard panel.isVisible, target != mode else { return }
        target = mode
        if mode == model.mode {
            // Its exit was still running: turn it around.
            generation &+= 1
            withAnimation(entrance) { model.isPresented = true }
        } else if mode == .dashboard || model.mode == .tucked {
            present(mode)
        } else {
            generation &+= 1
            let current = generation
            withAnimation(exit) {
                model.isPresented = false
            } completion: { [weak self] in
                guard let self, self.generation == current else { return }
                self.present(mode)
            }
        }
    }

    private func present(_ mode: SidebarModel.Mode) {
        generation &+= 1
        target = mode
        model.isPresented = false
        // The frame first: content laid out at the old width would report the wrong height.
        layout(for: mode)
        model.mode = mode
        // Draws the hidden state at the final size, so the animation has somewhere to start.
        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
        if mode != .dashboard, panel.acceptsKey {
            panel.acceptsKey = false
            // Only leaving the screen gives the keyboard back to the app in use.
            panel.orderOut(nil)
        }
        panel.orderFrontRegardless()
        withAnimation(entrance) { model.isPresented = true }
    }

    private var entrance: Animation { reducesMotion ? .linear(duration: 0.15) : .snappy(duration: 0.2) }

    private var exit: Animation { reducesMotion ? .linear(duration: 0.15) : .snappy(duration: 0.14) }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func observeChanges() {
        guard !lifecycleState.isShutdown else { return }
        withObservationTracking {
            _ = store.readings
            _ = store.history
            _ = settings.edge
            _ = settings.slimRail
            _ = settings.autoHide
            _ = model.dashboardHeight
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.applyChanges()
                self?.observeChanges()
            }
        }
    }

    private func applyChanges() {
        guard !lifecycleState.isShutdown else { return }
        if model.edge != settings.edge { attach(to: settings.edge) }
        if model.mode == .dashboard {
            fitDashboard()
        } else {
            layout()
        }
        if autoHide != settings.autoHide {
            autoHide = settings.autoHide
            settle()
        }
        updatePeek()
    }

    @objc
    private func screenParametersDidChange(_ notification: Notification) {
        layout()
        updatePeek()
    }

    private var metrics: RailMetrics {
        RailMetrics(isSlim: settings.slimRail, isHorizontal: model.edge.isHorizontal, tiles: store.readings.count)
    }

    private var screen: NSScreen? {
        let screens = NSScreen.screens
        if let detachedCenter { return Self.screen(nearestTo: detachedCenter) }
        return SidebarFramePlacement.displayIndex(for: settings.railPosition, among: screens.map(\.displayID))
            .map { screens[$0] }
    }

    private static func screen(nearestTo point: CGPoint) -> NSScreen? {
        let nearest = SidebarFramePlacement.nearestVisibleFrame(
            to: CGRect(origin: point, size: .zero),
            among: NSScreen.screens.map(\.visibleFrame)
        )
        return NSScreen.screens.first { $0.visibleFrame == nearest }
    }

    private func savePosition(center: CGPoint, along edge: SidebarEdge) {
        guard let screen = Self.screen(nearestTo: center) else { return }
        let fraction = SidebarFramePlacement.fraction(of: center, along: edge, in: screen.visibleFrame)
        settings.railPosition = RailPosition(display: screen.displayID, fraction: Double(fraction))
    }

    private func frame(for mode: SidebarModel.Mode) -> CGRect? {
        guard let visibleFrame = screen?.visibleFrame, !visibleFrame.isEmpty else { return nil }
        let size = SidebarFramePlacement.panelSize(
            for: mode, metrics: metrics, dashboardHeight: model.dashboardHeight, in: visibleFrame
        )
        if let detachedCenter {
            let origin = CGPoint(x: detachedCenter.x - size.width / 2, y: detachedCenter.y - size.height / 2)
            return SidebarFramePlacement.clamped(CGRect(origin: origin, size: size), to: visibleFrame)
        }
        return SidebarFramePlacement.attachedFrame(
            size: size,
            centeredAt: CGFloat(settings.railPosition?.fraction ?? 0.5),
            along: model.edge,
            in: visibleFrame
        )
    }

    private func layout(for mode: SidebarModel.Mode? = nil) {
        guard !lifecycleState.isDragging, !lifecycleState.isShutdown,
              let frame = frame(for: mode ?? model.mode) else { return }
        setPanelFrame(frame)
    }

    private func fitDashboard() {
        guard target == .dashboard, !lifecycleState.isDragging,
              let visibleFrame = screen?.visibleFrame,
              let height = frame(for: .dashboard)?.height,
              abs(height - panel.frame.height) >= 1 else { return }
        // The first measurement belongs to the opening; later ones come from the user or new data.
        guard Date().timeIntervalSince(openedAt) > 0.3 else {
            layout()
            return
        }
        setPanelFrame(SidebarFramePlacement.resized(
            panel.frame, height: height, keepingBottom: attachedEdge == .bottom, in: visibleFrame
        ))
    }

    private func setPanelFrame(_ frame: NSRect) {
        guard frame != panel.frame else { return }
        isPositioningPanel = true
        defer { isPositioningPanel = false }
        panel.setFrame(frame, display: true)
    }

    /// Called by the grip in the rail and the dashboard.
    func dragPanel(with event: NSEvent) {
        guard !lifecycleState.isShutdown else { return }
        beginPanelDrag()
        defer { finishPanelDrag() }
        let initialOrigin = panel.frame.origin
        let initialPointer = panel.convertPoint(toScreen: event.locationInWindow)
        while let nextEvent = NSApp.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp],
            until: .distantFuture,
            inMode: .eventTracking,
            dequeue: true
        ) {
            let pointer = NSEvent.mouseLocation
            var frame = panel.frame
            frame.origin = NSPoint(
                x: initialOrigin.x + pointer.x - initialPointer.x,
                y: initialOrigin.y + pointer.y - initialPointer.y
            )
            setPanelFrame(frame)
            if nextEvent.type == .leftMouseUp { break }
        }
    }

    private func beginPanelDrag() {
        guard !lifecycleState.isDragging, !lifecycleState.isShutdown else { return }
        // Keeps what is under the pointer if it was just leaving.
        transition(to: model.mode)
        lifecycleState.beginDragging()
        dragOrigin = panel.frame.origin
        cancelCollapse()
        dismissPeek()
    }

    private func finishPanelDrag() {
        guard lifecycleState.isDragging else { return }
        lifecycleState.finishDragging()
        defer {
            dragOrigin = nil
            layout()
        }

        let frame = panel.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let dragOrigin,
           hypot(frame.minX - dragOrigin.x, frame.minY - dragOrigin.y) < Metrics.dragThreshold { return }
        guard let visibleFrame = Self.screen(nearestTo: center)?.visibleFrame else { return }

        guard let edge = SidebarFramePlacement.nearestEdge(
            for: frame,
            to: visibleFrame,
            threshold: Metrics.attachmentThreshold,
            current: attachedEdge
        ) else {
            let clamped = SidebarFramePlacement.clamped(frame, to: visibleFrame)
            detachedCenter = CGPoint(x: clamped.midX, y: clamped.midY)
            return
        }
        savePosition(center: center, along: edge)
        detachedCenter = nil
        settings.edge = edge
        model.edge = edge
    }

    // macOS also moves the panel itself (display unplugged, resolution change); only a move
    // with the left button down is a user drag.
    private var isLeftMouseDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    func windowWillMove(_ notification: Notification) {
        guard !isPositioningPanel, isLeftMouseDown else { return }
        beginPanelDrag()
    }

    func windowDidMove(_ notification: Notification) {
        guard !isPositioningPanel, !lifecycleState.isDragging else { return }
        if isLeftMouseDown {
            beginPanelDrag()
        } else {
            layout()
        }
    }

    private func hoverTile(_ recordID: String?, isHovering: Bool) {
        guard isHovering, let recordID else {
            if recordID == nil || recordID == pendingPeekID { cancelPendingPeek() }
            if peekedRecordID != nil, recordID == nil || recordID == peekedRecordID { scheduleCollapse() }
            return
        }
        guard target == .rail, !lifecycleState.isDragging else { return }
        cancelCollapse()
        cancelPendingPeek()
        guard recordID != peekedRecordID else { return }
        guard peekedRecordID == nil else {
            showPeek(recordID)
            return
        }
        pendingPeekID = recordID
        peekTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.showPeek(recordID)
        }
    }

    private func showPeek(_ recordID: String) {
        cancelPendingPeek()
        guard panel.isVisible, target == .rail, !lifecycleState.isDragging else { return }
        peekedRecordID = recordID
        peekPointer = NSEvent.mouseLocation
        updatePeek()
    }

    private func updatePeek() {
        guard let peekedRecordID else { return }
        guard let index = store.readings.firstIndex(where: { $0.id == peekedRecordID }),
              let rail = frame(for: .rail), let visibleFrame = screen?.visibleFrame else {
            dismissPeek()
            return
        }

        let metrics = metrics
        var tile = metrics.tileFrame(at: index, in: rail)
        if metrics.length > max(rail.width, rail.height) {
            // The tiles scroll, so only the pointer knows where this one is.
            if metrics.isHorizontal {
                tile.origin.x = peekPointer.x - tile.width / 2
            } else {
                tile.origin.y = peekPointer.y - tile.height / 2
            }
        }

        func bubble(height: CGFloat) -> CGRect {
            SidebarFramePlacement.peekFrame(
                for: tile,
                peekSize: CGSize(width: min(Metrics.peekWidth, visibleFrame.width), height: height),
                visibleFrame: visibleFrame,
                // A free vertical rail takes whichever side has room.
                edge: model.isDetached && !model.edge.isHorizontal ? nil : model.edge,
                gap: Metrics.peekGap
            )
        }
        func content(tail: PeekTail) -> PeekView {
            PeekView(
                store: store,
                recordID: peekedRecordID,
                tail: tail,
                onOpen: { [weak self] in self?.open(peekedRecordID) },
                onHover: { [weak self] isHovering in self?.hoverPeek(isHovering) }
            )
        }

        // The side of the tail changes the height, but the height never changes the side.
        let measured = content(tail: SidebarFramePlacement.peekTail(peek: bubble(height: 1), tile: tile))
        let host = peekHost ?? makePeekHost(measured)
        host.rootView = measured
        let wanted = host.sizeThatFits(in: CGSize(width: Metrics.peekWidth, height: visibleFrame.height)).height
        let frame = bubble(height: min(ceil(wanted), visibleFrame.height))
        host.rootView = content(tail: SidebarFramePlacement.peekTail(peek: frame, tile: tile))
        peekPanel.setFrame(frame, display: true)
        peekPanel.orderFrontRegardless()
    }

    private func makePeekHost(_ content: PeekView) -> NSHostingController<PeekView> {
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        let contentView = NSView(frame: NSRect(origin: .zero, size: peekPanel.frame.size))
        host.view.frame = contentView.bounds
        host.view.autoresizingMask = [.width, .height]
        contentView.addSubview(host.view)
        peekPanel.contentView = contentView
        peekHost = host
        return host
    }

    private func hoverPeek(_ isHovering: Bool) {
        guard peekedRecordID != nil else { return }
        if isHovering {
            cancelCollapse()
        } else {
            scheduleCollapse()
        }
    }

    private func cancelPendingPeek() {
        peekTask?.cancel()
        peekTask = nil
        pendingPeekID = nil
    }

    private func dismissPeek() {
        cancelPendingPeek()
        guard peekedRecordID != nil else { return }
        cancelCollapse()
        peekedRecordID = nil
        peekPanel.orderOut(nil)
    }

    /// Whether the pointer leaving closes something: the dashboard, a peek, or a rail that hides itself.
    private var canCollapse: Bool {
        target == .dashboard || peekedRecordID != nil || (target == .rail && autoHide && !model.isDetached)
    }

    /// Events in other apps only matter while something can close or a drag can end.
    private func updateGlobalPointerMonitor() {
        let isNeeded = !lifecycleState.isShutdown && (canCollapse || lifecycleState.isDragging)
        if isNeeded, globalEventMonitor == nil {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.pointerEvents) { [weak self] event in
                let isMouseUp = event.type == .leftMouseUp
                MainActor.assumeIsolated { self?.handlePointerEvent(isMouseUp: isMouseUp) }
            }
        } else if !isNeeded, let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
    }

    private func handlePointerEvent(isMouseUp: Bool) {
        if isMouseUp {
            finishPanelDrag()
        } else {
            pointerMoved()
        }
    }

    private func pointerMoved() {
        guard panel.isVisible, !lifecycleState.isDragging else { return }
        if target == .tucked {
            // A closing dashboard still covers more than the strip it is about to become.
            let strip = model.mode == .tucked ? panel.frame : frame(for: model.mode == .rail ? .rail : .tucked)
            if strip?.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) == true { transition(to: .rail) }
            return
        }
        guard canCollapse else { return }
        if isPointerInside {
            pointerWasInside = true
            cancelCollapse()
        } else if target != .dashboard || pointerWasInside, collapseTask == nil {
            scheduleCollapse()
        }
    }

    private var isPointerInside: Bool {
        let area = peekedRecordID == nil ? panel.frame : panel.frame.union(peekPanel.frame)
        return area.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation)
    }

    private func scheduleCollapse() {
        guard !lifecycleState.isDragging, !lifecycleState.isShutdown else { return }
        collapseTask?.cancel()
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            self?.collapse()
        }
    }

    private func collapse() {
        collapseTask = nil
        guard canCollapse, !isPointerInside else { return }
        // An open menu belongs to what would close under it.
        guard RunLoop.main.currentMode != .eventTracking else {
            scheduleCollapse()
            return
        }
        if target == .dashboard {
            close()
        } else {
            dismissPeek()
            settle()
        }
    }

    private func cancelCollapse() {
        collapseTask?.cancel()
        collapseTask = nil
    }
}

private final class EdgePanel: NSPanel {
    /// Off unless the user opened the dashboard with the keyboard or the menu.
    var acceptsKey = false
    var onEscape: (() -> Void)?

    init(size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { acceptsKey }

    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        // 53 is the Escape key.
        if event.type == .keyDown, event.keyCode == 53, let onEscape {
            onEscape()
        } else {
            super.sendEvent(event)
        }
    }
}

/// Reports the pointer entering and leaving, also while another app is active.
private final class PointerTrackingView: NSView {
    var onCrossing: (() -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        onCrossing?()
    }

    override func mouseExited(with event: NSEvent) {
        onCrossing?()
    }
}

private extension NSScreen {
    /// Survives restarts and other ports, unlike the display number.
    var displayID: String {
        let number = (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return String(number) }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
