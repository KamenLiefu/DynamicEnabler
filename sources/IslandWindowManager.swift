import AppKit
import SwiftUI

final class IslandTransitionState: ObservableObject {
    @Published var entered = false
    @Published var flash = false
    @Published var iconPopped = false
    @Published var jellyProgress: CGFloat = 1
}

final class WindowSpecStore: ObservableObject {
    @Published var spec: WindowSpec
    @Published var controlFrames: [ControlID: CGRect] = [:]
    @Published var hoveredControl: ControlID? = nil
    let transition = IslandTransitionState()

    init(spec: WindowSpec) {
        self.spec = spec
    }
}

final class IslandPanel: NSPanel {
    var mouseEventHandler: ((NSEvent) -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect) {
        super.init(contentRect: frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        ignoresMouseEvents = false
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // 必须在 isFloatingPanel 之后设置，否则 NSPanel 会把窗口层级重置为 3（悬浮窗）
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        level = NSWindow.Level(rawValue: statusLevel + 2)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            mouseEventHandler?(event)
        default:
            break
        }
        super.sendEvent(event)
    }
}

final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class IslandWindowManager {
    var onMouseEvent: ((NSEvent) -> Void)?
    private let model: IslandModel
    private var panels: [CGDirectDisplayID: IslandPanel] = [:]
    private var stores: [CGDirectDisplayID: WindowSpecStore] = [:]
    private var lastFrames: [CGDirectDisplayID: CGRect] = [:]

    init(model: IslandModel) {
        self.model = model
    }

    func apply(specs: [CGDirectDisplayID: WindowSpec], animate: Bool = true) {
        let newIDs = Set(specs.keys)
        for id in panels.keys where !newIDs.contains(id) {
            panels[id]?.orderOut(nil)
            panels.removeValue(forKey: id)
            stores.removeValue(forKey: id)
            lastFrames.removeValue(forKey: id)
        }
        for (id, spec) in specs {
            if let panel = panels[id], let store = stores[id] {
                if store.spec != spec {
                    let oldFrame = lastFrames[id] ?? panel.frame
                    store.spec = spec
                    if oldFrame != spec.frame {
                        if animate && panel.isVisible && oldFrame.width > 0 {
                            NSAnimationContext.runAnimationGroup { context in
                                context.duration = 0.26
                                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                                panel.animator().setFrame(spec.frame, display: true)
                            }
                        } else {
                            panel.setFrame(spec.frame, display: true)
                        }
                        lastFrames[id] = spec.frame
                    }
                }
                if !panel.isVisible {
                    panel.orderFrontRegardless()
                }
            } else {
                let store = WindowSpecStore(spec: spec)
                let panel = IslandPanel(frame: spec.frame)
                panel.mouseEventHandler = { [weak self] event in
                    self?.onMouseEvent?(event)
                }
                let hosting = IslandHostingView(rootView: IslandView(model: model, store: store))
                hosting.wantsLayer = true
                hosting.layer?.backgroundColor = NSColor.clear.cgColor
                hosting.autoresizingMask = [.width, .height]
                panel.contentView = hosting
                panel.setFrame(spec.frame, display: false)
                if animate {
                    panel.alphaValue = 0
                }
                panel.orderFrontRegardless()
                if animate {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.26
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().alphaValue = 1
                    }
                }
                panels[id] = panel
                stores[id] = store
                lastFrames[id] = spec.frame
                Log.write("窗口显示: screen=\(id) frame=\(Int(spec.frame.minX)),\(Int(spec.frame.minY)) \(Int(spec.frame.width))×\(Int(spec.frame.height)) level=\(panel.level.rawValue) layout=\(spec.effectiveLayout) kind=\(spec.expandedKind?.rawValue ?? "-")")
            }
        }
    }

    func orderOutAll() {
        for panel in panels.values { panel.orderOut(nil) }
        panels.removeAll()
        stores.removeAll()
        lastFrames.removeAll()
    }

    var visiblePanels: [(id: CGDirectDisplayID, panel: IslandPanel, store: WindowSpecStore)] {
        panels.compactMap { id, panel in
            guard let store = stores[id], panel.isVisible else { return nil }
            return (id, panel, store)
        }
    }

    func hitTest(point: CGPoint) -> (panel: IslandPanel, store: WindowSpecStore, localTopLeft: CGPoint)? {
        for (_, panel, store) in visiblePanels {
            let frame = panel.frame
            if frame.contains(point) {
                let local = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
                return (panel, store, local)
            }
        }
        return nil
    }
}
