import AppKit
import GMSDaemonCore
import SharedProtocol
import SwiftUI

/// Manages the ephemeral Control Center window for the standalone GUI process.
/// There is intentionally no menu bar status item; closing the window terminates the GUI process.
@MainActor
final class ControlCenterWindowController: NSObject, NSMenuItemValidation, NSWindowDelegate {
    private let model: ControlCenterModel
    private var controlWindow: NSWindow?
    private var didInstallMainMenu = false
    private var bypassClosePrompt = false
    private var didConfirmClose = false

    init(model: ControlCenterModel) {
        self.model = model
        super.init()
    }

    func openControlCenter(tab: ControlCenterTab? = nil) {
        if let tab {
            model.selectTab(tab)
        }

        if let window = controlWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            Task { [weak self] in
                await self?.model.refresh(forceDesktopProbe: true)
            }
            return
        }

        installMainMenuIfNeeded()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "GMS"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 860, height: 590)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.delegate = self

        let hostingController = NSHostingController(rootView: ControlCenterRootView(model: model))
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        window.setContentSize(NSSize(width: 920, height: 640))
        window.center()

        controlWindow = window
        didConfirmClose = false
        bypassClosePrompt = false
        model.startLiveUpdates()

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Programmatic close when a remote lease starts so the GUI exits without obstructing the privacy curtain.
    func closeForRemoteLeaseAndExit() {
        bypassClosePrompt = true
        didConfirmClose = true
        model.stopLiveUpdates()
        if let window = controlWindow {
            controlWindow = nil
            window.delegate = nil
            window.orderOut(nil)
            window.contentViewController = nil
            window.close()
        }
        NSApp.terminate(nil)
    }

    /// Prompts before quitting via Cmd+Q if unsaved black-screen copy edits exist.
    func confirmTerminateIfNeeded() -> Bool {
        guard !bypassClosePrompt, !didConfirmClose, controlWindow != nil, model.hasUnsavedCurtainChanges else {
            return true
        }
        return runUnsavedCurtainConfirmation()
    }

    private func runUnsavedCurtainConfirmation() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "黑屏文案有未保存的修改"
        alert.informativeText = "是否在关闭控制中心前保存你编辑的黑屏文案草稿？"
        alert.addButton(withTitle: "保存并关闭")
        alert.addButton(withTitle: "丢弃修改并关闭")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            model.saveCurtainCopy()
            didConfirmClose = true
            return true
        case .alertSecondButtonReturn:
            model.discardUnsavedCurtainChanges(clearHistory: true)
            didConfirmClose = true
            return true
        default:
            return false
        }
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === controlWindow, !bypassClosePrompt, !didConfirmClose, model.hasUnsavedCurtainChanges else {
            return true
        }
        return runUnsavedCurtainConfirmation()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === controlWindow else { return }
        controlWindow = nil
        model.stopLiveUpdates()
        closed.contentViewController = nil
    }

    // MARK: - Main Menu & Keyboard Shortcuts

    private func installMainMenuIfNeeded() {
        guard !didInstallMainMenu else { return }
        didInstallMainMenu = true

        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "GMS")
        appMenu.addItem(makeActionItem("状态总览", action: #selector(openOverviewAction), keyEquivalent: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        appMenu.addItem(NSMenuItem(title: "退出 GMS 控制中心", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(makeActionItem("撤销", action: #selector(undoMenuAction), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "页面")
        viewMenu.addItem(makeActionItem("状态总览", action: #selector(openOverviewAction), keyEquivalent: "1"))
        viewMenu.addItem(makeActionItem("黑屏文案", action: #selector(openCurtainAction), keyEquivalent: "2"))
        viewMenu.addItem(makeActionItem("权限与密码", action: #selector(openSecurityAction), keyEquivalent: "3"))
        viewMenu.addItem(makeActionItem("AI 助手接入", action: #selector(openSkillsAction), keyEquivalent: "4"))
        viewMenu.addItem(makeActionItem("后台服务", action: #selector(openServiceAction), keyEquivalent: "5"))
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func makeActionItem(_ title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undoMenuAction) {
            if model.selectedTab == .curtain && model.canUndoCurtainStep {
                return true
            }
            if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                return textView.undoManager?.canUndo == true
            }
            return false
        }
        return true
    }

    @objc private func undoMenuAction() {
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
            return
        }
        if model.selectedTab == .curtain && model.canUndoCurtainStep {
            model.undoCurtainStep()
            return
        }
        NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
    }

    @objc private func openOverviewAction() {
        openControlCenter(tab: .overview)
    }

    @objc private func openCurtainAction() {
        openControlCenter(tab: .curtain)
    }

    @objc private func openSecurityAction() {
        openControlCenter(tab: .security)
    }

    @objc private func openSkillsAction() {
        openControlCenter(tab: .skills)
    }

    @objc private func openServiceAction() {
        openControlCenter(tab: .service)
    }
}
