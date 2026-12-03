import Combine
import AppKit

/// 在菜单栏窗口和主窗口之间传递一次性操作请求。
@MainActor
final class AppActionCoordinator: ObservableObject {
    enum DeviceDetailPage: String, CaseIterable, Sendable {
        case cpu, memory, connections, storage, battery
    }
    static let shared = AppActionCoordinator()

    @Published private(set) var overviewScanRequest = 0
    @Published private(set) var deepScanRequest = 0
    @Published private(set) var deviceInfoRequest = 0
    @Published private(set) var deviceDetailRequest = 0
    private var pendingDeviceDetail: DeviceDetailPage?
    @Published private(set) var trashReviewRequest = 0
    @Published private(set) var mainWindowRequest = 0
    private var hasPendingOverviewScan = false
    private var hasPendingDeepScan = false
    private var hasPendingDeviceInfo = false
    private var hasPendingTrashReview = false
    private var hasPendingMainWindow = false
    private weak var mainWindow: NSWindow?
    private var mainWindowCloseObserver: NSObjectProtocol?
    private var windowOpener: (() -> Void)?
    private var awaitingWindowPresentation = false
    private var startupPresentationTask: Task<Void, Never>?

    deinit { startupPresentationTask?.cancel() }

    /// 登录启动可能在 SwiftUI 场景及系统恢复窗口之前完成；等待真实窗口可见。
    func presentMainWindowOnStartup() {
        startupPresentationTask?.cancel()
        startupPresentationTask = Task { @MainActor [weak self] in
            // 将首次打开移到 didFinishLaunching 和本轮场景更新之后。
            await Task.yield()
            for _ in 0..<20 {
                guard !Task.isCancelled, let self else { return }
                self.requestMainWindow()
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                if self.mainWindow?.isVisible == true && NSApp.isHidden == false { return }
            }
        }
    }

    init() {}

    var isMainWindowReadyForBackgroundScan: Bool {
        NSApp.isActive && mainWindow?.isVisible == true && mainWindow?.isKeyWindow == true
    }

    func registerMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        if let mainWindowCloseObserver {
            NotificationCenter.default.removeObserver(mainWindowCloseObserver)
        }
        mainWindow = window
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        let closingWindowID = ObjectIdentifier(window)
        mainWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            // 在主窗口关闭的同一轮事件中隐藏 Dock，避免异步切换时与重新打开竞争。
            MainActor.assumeIsolated {
                guard let self else { return }
                if let mainWindow = self.mainWindow,
                   ObjectIdentifier(mainWindow) != closingWindowID { return }
                self.startupPresentationTask?.cancel()
                self.awaitingWindowPresentation = false
                self.mainWindow = nil
                NSApp.setActivationPolicy(.accessory)
            }
        }
        if awaitingWindowPresentation {
            // SwiftUI 将 NSView 挂到窗口时，窗口可能尚未完成配置；下一轮再显示。
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.mainWindow === window,
                      self.awaitingWindowPresentation else { return }
                self.awaitingWindowPresentation = false
                self.bringMainWindowForward(window)
            }
        }
    }

    private func bringMainWindowForward(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.unhide(nil)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showMainWindow(openWindow: () -> Void) {
        NSApp.setActivationPolicy(.regular)
        if let mainWindow {
            awaitingWindowPresentation = false
            bringMainWindowForward(mainWindow)
        } else {
            awaitingWindowPresentation = true
            openWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func requestOverviewScan() {
        hasPendingOverviewScan = true
        overviewScanRequest += 1
    }

    func consumeOverviewScanRequest() -> Bool {
        guard hasPendingOverviewScan else { return false }
        hasPendingOverviewScan = false
        return true
    }

    func requestDeepScan() {
        hasPendingDeepScan = true
        deepScanRequest += 1
    }

    func consumeDeepScanRequest() -> Bool {
        guard hasPendingDeepScan else { return false }
        hasPendingDeepScan = false
        return true
    }

    func requestDeviceInfo() {
        hasPendingDeviceInfo = true
        deviceInfoRequest += 1
    }

    func consumeDeviceInfoRequest() -> Bool {
        guard hasPendingDeviceInfo else { return false }
        hasPendingDeviceInfo = false
        return true
    }

    func requestDeviceDetail(_ page: DeviceDetailPage) {
        hasPendingDeviceInfo = false
        hasPendingTrashReview = false
        pendingDeviceDetail = page
        deviceDetailRequest += 1
    }

    func consumeDeviceDetailRequest() -> DeviceDetailPage? {
        defer { pendingDeviceDetail = nil }
        return pendingDeviceDetail
    }

    func requestTrashReview() {
        hasPendingTrashReview = true
        trashReviewRequest += 1
    }

    func consumeTrashReviewRequest() -> Bool {
        guard hasPendingTrashReview else { return false }
        hasPendingTrashReview = false
        return true
    }

    func registerWindowOpener(_ opener: @escaping () -> Void) {
        windowOpener = opener
        if consumeMainWindowRequest() { showMainWindow(openWindow: opener) }
    }

    func requestMainWindow() {
        // 即使菜单命令尚未建立，也先激活应用以促成场景和命令初始化。
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        hasPendingMainWindow = true
        mainWindowRequest += 1
        if let windowOpener, consumeMainWindowRequest() { showMainWindow(openWindow: windowOpener) }
    }

    func consumeMainWindowRequest() -> Bool {
        guard hasPendingMainWindow else { return false }
        hasPendingMainWindow = false
        return true
    }
}
