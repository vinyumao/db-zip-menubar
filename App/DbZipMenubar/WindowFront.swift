import AppKit
import SwiftUI

@MainActor
enum WindowFront {
    static func activateApp() {
        NSApp.activate()
    }

    /// 关闭「待处理」窗口（若当前已打开）。
    static func closePendingWindow() {
        for window in NSApp.windows where isPendingWindow(window) {
            window.close()
        }
    }

    /// 关闭 Wizard 窗口（若当前已打开）。
    static func closeWizardWindow() {
        for window in NSApp.windows where isWizardWindow(window) {
            window.close()
        }
    }

    private static func isPendingWindow(_ window: NSWindow) -> Bool {
        if let id = window.identifier?.rawValue.lowercased(), id.contains("pending") {
            return true
        }
        return window.title.contains("待处理")
    }

    private static func isWizardWindow(_ window: NSWindow) -> Bool {
        if let id = window.identifier?.rawValue.lowercased(), id.contains("wizard") {
            return true
        }
        let title = window.title
        return title.localizedCaseInsensitiveContains("wizard")
            || title == "DB Zip Wizard"
    }

    static func configureFloating(_ window: NSWindow, level: NSWindow.Level) {
        window.level = level
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        window.isMovableByWindowBackground = true
    }
}

extension OpenWindowAction {
    @MainActor
    func openAndActivate(id: String) {
        self(id: id)
        WindowFront.activateApp()
    }
}

struct FloatingWindowAccessor: NSViewRepresentable {
    enum Role {
        case pending, history, wizard, settings

        var level: NSWindow.Level {
            switch self {
            case .pending, .history: return .floating
            // 向导和设置高于列表，仍低于系统模态面板。
            case .wizard, .settings: return NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            }
        }
    }

    let role: Role

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.role = role
        return view
    }
    func updateNSView(_ nsView: ObserverView, context: Context) {}

    final class ObserverView: NSView {
        private enum Placement {
            case pending
            case automatic
            case manual
        }

        private static let visibleViews = NSHashTable<ObserverView>.weakObjects()
        var role: Role = .wizard
        private var placement = Placement.pending
        private var visibility: NSKeyValueObservation?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            resetPlacement()
            visibility = nil
            if let window {
                NotificationCenter.default.removeObserver(self, name: nil, object: window)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            placement = .pending
            guard let window else { return }
            WindowFront.configureFloating(window, level: role.level)

            func observe(_ name: Notification.Name, _ selector: Selector) {
                NotificationCenter.default.addObserver(self, selector: selector, name: name, object: window)
            }
            observe(NSWindow.willCloseNotification, #selector(resetPlacement))
            observe(NSWindow.didResizeNotification, #selector(adjustAfterResize))
            observe(NSWindow.willMoveNotification, #selector(stopCentering))
            observe(NSWindow.willStartLiveResizeNotification, #selector(stopCentering))
            // 菜单栏应用的窗口有时先显示，稍后才获得键盘焦点。
            visibility = window.observe(\.isVisible, options: [.initial, .new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    if window.isVisible { self?.present() }
                }
            }
        }

        @objc private func resetPlacement() {
            guard placement != .pending else { return }
            placement = .pending
            Self.visibleViews.remove(self)
            Self.arrange(on: window?.screen)
        }
        @objc private func stopCentering() { placement = .manual }

        private func present() {
            guard placement == .pending else { return }
            placement = .automatic
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) }
            guard let screen = screen ?? window?.screen ?? NSScreen.main else { return }
            Self.visibleViews.add(self)
            Self.arrange(on: screen, opening: self)
        }

        // 向导随步骤改变高度。手动拖动后仅在超出屏幕时调整，直到关闭。
        @objc private func adjustAfterResize() {
            guard placement != .pending, let window, !window.inLiveResize else { return }
            if placement == .manual {
                position(on: window.screen, x: window.frame.minX)
            } else {
                Self.arrange(on: window.screen)
            }
        }

        // 单窗居中。向导和列表同时打开时，优先让向导居中，空间不足时只偏移必要的距离。
        private static func arrange(on screen: NSScreen?, opening: ObserverView? = nil) {
            guard let screen else { return }
            let area = screen.visibleFrame
            let views = visibleViews.allObjects.filter {
                $0.placement == .automatic && ($0 === opening || $0.window?.screen == screen)
            }
            func width(_ role: Role) -> CGFloat {
                views.first { $0.role == role }?.window?.frame.width ?? 0
            }
            let gap: CGFloat = 16
            let wizard = width(.wizard)
            let left = width(.pending)
            let right = width(.history)
            let minX = area.minX + (left > 0 ? left + gap : 0)
            let maxX = area.maxX - wizard - (right > 0 ? right + gap : 0)
            let centerX = (area.midX - wizard / 2).rounded()
            let wizardX = minX <= maxX ? min(max(centerX, minX), maxX) : centerX
            for view in views {
                guard let window = view.window else { continue }
                let x: CGFloat
                switch view.role {
                case .wizard: x = wizardX
                case .pending where wizard > 0: x = max(area.minX, wizardX - gap - left)
                case .history where wizard > 0: x = min(area.maxX - right, wizardX + wizard + gap)
                default: x = (area.midX - window.frame.width / 2).rounded()
                }
                view.position(on: screen, x: x)
            }
        }

        private func position(on screen: NSScreen?, x: CGFloat) {
            guard let window, let screen, !window.styleMask.contains(.fullScreen) else { return }
            let area = screen.visibleFrame
            let frame = window.frame
            var origin = frame.origin
            if placement == .automatic {
                origin.x = x
                origin.y = (area.midY - frame.height / 2).rounded()
            }
            origin.y = min(max(origin.y, area.minY), area.maxY - frame.height)
            if frame.origin != origin { window.setFrameOrigin(origin) }
        }
    }
}
