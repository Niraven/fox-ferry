import AppKit
import Combine
import Carbon
import OSLog
import SwiftUI

@MainActor
final class LinkModel: ObservableObject {
    let inputPeerAddress = UserDefaults.standard.string(forKey: "initialLinuxPeer")
        .flatMap { PeerClient.validAddress($0) ? $0 : nil }
    @Published private(set) var status: InputStatus?
    @Published private(set) var hop = 0
    @Published private(set) var updating = false
    @Published private(set) var message: String?
    @Published private(set) var activity: CitadelActivity?
    @Published private(set) var activityLoading = false
    @Published private(set) var diagnostic: InputDiagnostic?
    @Published private(set) var layout: InputLayout?
    @Published private(set) var layoutFeedback: String?
    private var recovery = InputRecovery()
    private var reconnectBackoff = InputReconnectBackoff()
    private var kickstartFence = KickstartFence()
    private var loggedRecoveryUnavailable: String?
    private var checkingInput = false
    private var readingLayout = false
    private var savingLayout = false
    private var nextInputCheck: TimeInterval = 0
    private var nextInputRecovery: TimeInterval = 0
    private var displayRealignTask: Task<Void, Never>?
    private var alignmentSchedule = InputAlignmentSchedule()
    private var geometryProbe: Task<Void, Never>?
    private var lastGeometryAttempt: (mac: InputGeometry, linux: InputGeometry)?

    func refresh() async {
        guard !updating else { return }
        await update()
    }

    func setPaused(_ pause: Bool) async {
        guard !updating else { return }
        await update(pause: pause)
    }

    func reconnectInput() async {
        guard let inputPeerAddress, !updating else { return }
        updating = true
        _ = await recoverInput(on: inputPeerAddress, manual: true)
        updating = false
        await refresh()
    }

    /// One path for the menu action and the automatic stale check, so both share
    /// the cooldown, the escalating backoff, and the Mac-side restart fallback.
    @discardableResult
    private func recoverInput(on address: String, manual: Bool) async -> Bool {
        let marker = await Task.detached(priority: .utility) {
            InputService.acceptanceMarker()
        }.value
        beginReconnecting()
        let reconnected = await Task.detached(priority: .userInitiated) {
            InputService.reconnectLinux(on: address)
        }.value
        var verified = false
        if reconnected, let marker {
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(700))
                let accepted = await Task.detached(priority: .utility) {
                    InputService.acceptedSince(marker)
                }.value
                if accepted {
                    verified = true
                    break
                }
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        if reconnected, marker == nil {
            nextInputRecovery = now + 60
            message = "Reconnect requested; could not verify the new input session."
            return false
        }
        if reconnected, verified {
            reconnectBackoff.reset()
            nextInputRecovery = now + 60
            message = manual ? nil : "Reconnected keyboard sharing."
            return true
        }
        if reconnectBackoff.canAttempt {
            nextInputRecovery = now + reconnectBackoff.failed()
        } else {
            nextInputRecovery = .infinity
        }
        message = reconnected ? "Could not confirm a new input session."
                              : "Could not reconnect keyboard sharing."
        // A half-open TCP pair survives the Linux restart; only a fresh
        // Deskflow accept clears it.
        await kickstartFallback()
        return false
    }

    /// Show the repair in the menu and pause clipboard sync while it runs.
    private func beginReconnecting() {
        guard var current = status, !current.reconnecting else { return }
        current.reconnecting = true
        status = current
        diagnostic = nil
    }

    @discardableResult
    private func kickstartFallback() async -> Bool {
        guard kickstartFence.allow() else { return false }
        return await Task.detached(priority: .utility) { InputService.kickstartServer() }.value
    }

    private func publish(_ next: InputStatus) {
        if next.justConnected(after: status) { hop += 1 }
        if status != next {
            status = next
            diagnostic = nil
            nextInputCheck = 0
        }
    }

    /// Say once why automatic recovery cannot judge the session.
    private func noteRecoveryUnavailable(_ reason: String) {
        guard loggedRecoveryUnavailable != reason else { return }
        loggedRecoveryUnavailable = reason
        message = "Input recovery cannot read the Deskflow log. Use Reconnect keyboard sharing."
        Logger(subsystem: "io.github.niraven.handofffox", category: "Input")
            .info("Automatic input recovery is unavailable: \(reason)")
    }

    func didWake() {
        geometryProbe?.cancel()
        alignmentSchedule = InputAlignmentSchedule()
        recovery.requestRestart()
        nextInputCheck = 0
        nextInputRecovery = 0
    }

    func loadLayout() async {
        guard !readingLayout, !savingLayout else { return }
        readingLayout = true
        defer { readingLayout = false }
        do {
            layout = try await Task.detached(priority: .utility) { try InputService.layout() }.value
            layoutFeedback = nil
        } catch {
            layout = nil
            layoutFeedback = (error as? InputLayout.LayoutError)?.localizedDescription
                ?? "Couldn’t read the mouse layout."
        }
    }

    func setLayout(_ edge: InputEdge) async {
        guard !updating, !readingLayout, !savingLayout else { return }
        let address = inputPeerAddress
        updating = true
        savingLayout = true
        layoutFeedback = "Applying mouse layout…"
        geometryProbe?.cancel()
        lastGeometryAttempt = nil
        let mac = InputGeometry(macFrames: NSScreen.screens.map(\.frame))
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try InputService.setLayout(edge, on: address, mac: mac)
            }.value
            layout = result.layout
            layoutFeedback = nil
            if result.restartedServer {
                recovery = InputRecovery()
                kickstartFence.record()
            }
        } catch {
            layoutFeedback = (error as? InputLayout.LayoutError)?.localizedDescription
                ?? "Couldn’t read or save the mouse layout."
        }
        savingLayout = false
        updating = false
        await refresh()
    }

    func displayParametersChanged() {
        guard inputPeerAddress != nil, status?.usable == true else { return }
        let delay = alignmentSchedule.displayChanged(now: ProcessInfo.processInfo.systemUptime)
        displayRealignTask?.cancel()
        if delay == 0 {
            checkGeometry()
            return
        }
        displayRealignTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.checkGeometry()
        }
    }

    private var layoutBusy: Bool {
        updating || savingLayout || readingLayout || kickstartFence.isQuiet()
    }

    /// Only one read-only probe may be in flight. Keep pause and direction
    /// controls responsive while waiting for Linux, even on a slow connection.
    private func checkGeometry() {
        guard let address = inputPeerAddress else { return }
        let connected = status?.usable == true
        if !connected {
            geometryProbe?.cancel()
            lastGeometryAttempt = nil
        }
        let busy = layoutBusy || geometryProbe != nil
        guard alignmentSchedule.begin(now: ProcessInfo.processInfo.systemUptime,
                                      connected: connected, busy: busy) else { return }
        geometryProbe = Task { [weak self] in
            guard let self else { return }
            defer { self.geometryProbe = nil }
            func sample() async -> InputGeometry? {
                await Task.detached(priority: .utility) { InputService.inputGeometry(on: address) }.value
            }
            guard let linux = await sample(), !Task.isCancelled else { return }
            if linux != lastGeometryAttempt?.linux {
                // A dock can briefly report an intermediate, valid monitor set.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, await sample() == linux else { return }
            }
            guard !Task.isCancelled, status?.usable == true, !layoutBusy,
                  !alignmentSchedule.isSettling(now: ProcessInfo.processInfo.systemUptime),
                  let mac = InputGeometry(macFrames: NSScreen.screens.map(\.frame)),
                  mac != lastGeometryAttempt?.mac || linux != lastGeometryAttempt?.linux else { return }
            await applyGeometry(mac: mac, linux: linux)
        }
    }

    private func applyGeometry(mac: InputGeometry, linux: InputGeometry) async {
        updating = true
        savingLayout = true
        defer {
            savingLayout = false
            updating = false
        }
        do {
            let result = try await Task.detached(priority: .utility) {
                try InputService.realign(mac: mac, linux: linux)
            }.value
            lastGeometryAttempt = (mac, linux)
            layout = result.layout
            layoutFeedback = nil
            if result.restartedServer {
                recovery = InputRecovery()
                kickstartFence.record()
            }
        } catch InputLayout.LayoutError.reloadFailed {
            // The previous file was restored. Don't retry a rejected layout on every poll.
            lastGeometryAttempt = (mac, linux)
            kickstartFence.record()
            layoutFeedback = InputLayout.LayoutError.reloadFailed.localizedDescription
        } catch {
            layoutFeedback = "Couldn’t read or save the mouse layout."
        }
    }

    private func update(pause: Bool? = nil) async {
        updating = true
        if let pause {
            geometryProbe?.cancel()
            recovery = InputRecovery()
            message = await Task.detached(priority: .userInitiated) {
                pause ? InputService.pause() : InputService.resume()
            }.value
        }
        let link = await Task.detached(priority: .utility) { InputService.link() }.value
        var next = link.status
        let previous = status
        if inputPeerAddress != nil, recovery.shouldRestart(for: link) {
            let now = ProcessInfo.processInfo.systemUptime
            if savingLayout || readingLayout || kickstartFence.isQuiet(now: now) {
                recovery.deferRestart()
            } else {
                let result = await Task.detached(priority: .utility) {
                    let restarted = InputService.restartAfterReconnect(link)
                    if restarted {
                        Logger(subsystem: "io.github.niraven.handofffox", category: "Input")
                            .info("Restarted the mouse server after wake or reconnect")
                    }
                    return (restarted: restarted, status: InputService.link().status)
                }.value
                if result.restarted {
                    kickstartFence.record()
                } else {
                    recovery.restartFailed()
                }
                next = result.status
            }
        }
        // A fresh accepted client clears the automatic retry budget.
        if next.justConnected(after: previous) {
            reconnectBackoff.reset()
            if nextInputRecovery == .infinity { nextInputRecovery = 0 }
        }
        publish(next)
        let now = ProcessInfo.processInfo.systemUptime
        if next.connected, let inputPeerAddress, now >= nextInputRecovery,
           !savingLayout, !readingLayout, !kickstartFence.isQuiet(now: now),
           reconnectBackoff.canAttempt {
            let staleness = await Task.detached(priority: .utility) {
                InputService.sessionStaleness()
            }.value
            switch staleness {
            case .stale:
                loggedRecoveryUnavailable = nil
                _ = await recoverInput(on: inputPeerAddress, manual: false)
                next = await Task.detached(priority: .utility) { InputService.link().status }.value
                publish(next)
            case .unknown(let reason):
                noteRecoveryUnavailable(reason)
            case .fresh:
                loggedRecoveryUnavailable = nil
            }
        }
        updateDiagnostic(for: next)
        updating = false
        checkGeometry()
    }

    private func updateDiagnostic(for status: InputStatus) {
        guard let inputPeerAddress else { return }
        if status.connected {
            if diagnostic != .connected { diagnostic = .connected }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard !checkingInput, now >= nextInputCheck else { return }
        nextInputCheck = now + 15
        checkingInput = true
        Task {
            let result = await Task.detached(priority: .utility) {
                InputDiagnostics.check(address: inputPeerAddress, status: status)
            }.value
            checkingInput = false
            if self.status == status { diagnostic = result }
        }
    }

    func open(_ target: Shortcut) async {
        guard let inputPeerAddress else { return }
        message = await Task.detached(priority: .userInitiated) { InputService.open(target, on: inputPeerAddress) }.value
    }

    func loadActivity() async {
        guard let inputPeerAddress, !activityLoading else { return }
        activityLoading = true
        activity = await Task.detached(priority: .utility) { InputService.activity(on: inputPeerAddress) }.value
        activityLoading = false
    }
}

@main
@MainActor
enum DesktopLink {
    static func main() {
        PreferenceMigration.run()
        let controller = LinkController()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class LinkController: NSObject, NSApplicationDelegate {
    let model = LinkModel()
    private let art = Bundle.main.url(forResource: "TrayFox", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    private let popover = NSPopover()
    private lazy var workbenchModel = WorkbenchModel(inbox: inbox)
    private let clipboardSync = ClipboardSync(
        address: UserDefaults.standard.string(forKey: "initialLinuxPeer"),
        enabled: UserDefaults.standard.bool(forKey: "automaticClipboard"),
        defaults: .standard
    )
    private var workbenchWindow: NSWindow?
    private var quickWindow: NSPanel?
    private let inbox = HandoffInbox()
    private let notifier = FoxNotifier()
    private var edgeDropShelf: EdgeDropShelfController?
    private var announcedJobs = Set<String>()
    private let desktop = RemoteDesktop()
    private var hotkey: EventHotKeyRef?
    private var hotkeyHandler: EventHandlerRef?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private lazy var menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var refreshLoop: Task<Void, Never>?
    private var observations = Set<AnyCancellable>()
    private var warning = false
    private var unreadError = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuItem.autosaveName = "DesktopLinkFox"
        popover.behavior = .transient
        let panel = NSHostingController(rootView: LinkPanel(
            model: model,
            devices: workbenchModel,
            clipboardSync: clipboardSync,
            desktop: desktop,
            inbox: inbox,
            portForwards: inbox.portForwards,
            close: { [weak self] in self?.popover.close() },
            workbench: { [weak self] in self?.showWorkbench() }
        ))
        panel.sizingOptions = [.preferredContentSize]
        popover.contentViewController = panel
        // A Finder drop must not present a popover over the active app.
        let backgroundDrop: @MainActor ([URL]) -> Bool = { [weak self] urls in
            self?.workbenchModel.acceptFileDrop(urls) ?? false
        }
        if let button = menuItem.button {
            button.setAccessibilityLabel("Fox Ferry")
            button.target = self
            button.action = #selector(toggle)
            button.addSubview(StatusBarDropOverlay(button: button, onDrop: backgroundDrop))
        }
        redraw()
        edgeDropShelf = EdgeDropShelfController(
            onDrop: backgroundDrop,
            targetName: { [weak self] in self?.workbenchModel.selectedName ?? "Linux" }
        )
        updateEdgeShelf(selected: workbenchModel.selected, layout: model.layout)
        if model.inputPeerAddress != nil { Task { await model.loadLayout() } }
        model.$status.sink { [weak self] value in
            guard let self else { return }
            self.menuItem.button?.toolTip = self.model.inputPeerAddress.flatMap { _ in value?.title } ?? "Fox Ferry"
            self.updateClipboard(inputConnected: value?.usable == true, desktopHost: self.desktop.activeHost,
                                 selected: self.workbenchModel.selected)
        }.store(in: &observations)
        model.$diagnostic.compactMap { $0 }.sink { [weak self] value in
            self?.menuItem.button?.toolTip = value.title
        }.store(in: &observations)
        desktop.$activeHost.sink { [weak self] address in
            guard let self else { return }
            self.updateClipboard(inputConnected: self.model.status?.usable == true, desktopHost: address,
                                 selected: self.workbenchModel.selected)
        }.store(in: &observations)
        workbenchModel.$selected.removeDuplicates().sink { [weak self] address in
            guard let self else { return }
            self.updateClipboard(inputConnected: self.model.status?.usable == true, desktopHost: self.desktop.activeHost,
                                 selected: address)
        }.store(in: &observations)
        workbenchModel.$selected.removeDuplicates().sink { [weak self] address in
            guard let self else { return }
            self.updateEdgeShelf(selected: address, layout: self.model.layout)
        }.store(in: &observations)
        model.$layout.sink { [weak self] layout in
            guard let self else { return }
            self.updateEdgeShelf(selected: self.workbenchModel.selected, layout: layout)
        }.store(in: &observations)
        workbenchModel.$selected.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.inbox.portForwards.stopAll()
        }.store(in: &observations)
        workbenchModel.$receivingPeer.removeDuplicates().sink { [weak self] address in
            self?.startInbox(for: address)
        }.store(in: &observations)
        workbenchModel.$error.sink { [weak self] error in
            guard let self else { return }
            self.unreadError = error != nil && !self.popover.isShown && self.quickWindow?.isVisible != true
        }.store(in: &observations)
        model.$activity.combineLatest(workbenchModel.$error)
            .map { activity, error in activity?.needsAttention == true || error != nil }
            .removeDuplicates().sink { [weak self] warning in
                self?.warning = warning
                self?.redraw()
            }.store(in: &observations)
        workbenchModel.$reachability.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.redraw()
            self.updateClipboard(inputConnected: self.model.status?.usable == true,
                                 desktopHost: self.desktop.activeHost, selected: self.workbenchModel.selected)
        }.store(in: &observations)
        workbenchModel.$clipboardModes.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.updateClipboard(inputConnected: self.model.status?.usable == true,
                                 desktopHost: self.desktop.activeHost, selected: self.workbenchModel.selected)
        }.store(in: &observations)
        model.$hop.dropFirst().sink { [weak self] _ in
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            self?.redraw(lift: 2)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(170))
                self?.redraw()
            }
        }.store(in: &observations)
        refreshLoop = Task { [weak self, model] in
            var nextActivity = Date.distantPast
            while !Task.isCancelled {
                guard self != nil else { return }
                await model.refresh()
                if Date() >= nextActivity {
                    nextActivity = Date().addingTimeInterval(120)
                    Task { await model.loadActivity() }
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
        notifier.prepare()
        inbox.fileDeliveries.sink { [weak self] transfer in
            guard let self, self.notificationsEnabled else { return }
            self.notifier.post("Delivered", "\(transfer.title) landed on \(self.workbenchModel.deviceName(transfer.address)).")
        }.store(in: &observations)
        inbox.$lastReceived.compactMap { $0 }.sink { [weak self] message in
            guard let self, self.notificationsEnabled else { return }
            self.notifier.post("Received", message)
        }.store(in: &observations)
        workbenchModel.$jobs.sink { [weak self] jobs in
            guard let self, self.notificationsEnabled else { return }
            for job in jobs where !job.state.isActive && !self.announcedJobs.contains(job.id) {
                self.announcedJobs.insert(job.id)
                self.notifier.post(job.title, job.state == .succeeded ? "Finished" : "Ended: \(job.state.label)")
            }
        }.store(in: &observations)
        registerHotkey()
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        sleepObserver = workspaceNotifications.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismissPanels()
                self?.desktop.prepareForSleep()
            }
        }
        wakeObserver = workspaceNotifications.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.clipboardSync.setTarget(self.workbenchModel.selected, connected: false)
                self.model.didWake()
                await self.model.refresh()
                self.updateClipboard(inputConnected: self.model.status?.usable == true,
                                     desktopHost: self.desktop.activeHost, selected: self.workbenchModel.selected)
                self.startInbox(for: self.workbenchModel.receivingPeer)
                await self.desktop.recoverAfterWake()
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.model.displayParametersChanged()
            }
        }
        if CommandLine.arguments.contains("--workbench") { showWorkbench() }
        if CommandLine.arguments.contains("--quick-actions") { showQuickActions() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && !popover.isShown { toggle() }
        return false
    }

    func applicationDidResignActive(_ notification: Notification) {
        dismissPanels()
    }

    private func dismissPanels() {
        popover.close()
        quickWindow?.orderOut(nil)
    }

    @objc func toggle() {
        if popover.isShown {
            popover.close()
            return
        }
        guard let button = menuItem.button else { return }
        quickWindow?.orderOut(nil)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        Task { await model.loadActivity() }
        preparePanel()
    }

    private func preparePanel() {
        // Prewarming clears the last action's error. Show a background failure
        // once before the next automatic refresh, even if it has no receipt.
        if unreadError {
            unreadError = false
            return
        }
        Task { await workbenchModel.prewarm() }
    }

    private func updateClipboard(inputConnected: Bool, desktopHost: String?, selected: String?) {
        let sameInput = selected != nil && selected == model.inputPeerAddress && inputConnected
        let sameDesktop = selected != nil && selected == desktopHost
        let headlessReachable = selected.map { address in
            workbenchModel.clipboardModes[address] == "headless" && workbenchModel.reachability(for: address) == .reachable
        } ?? false
        clipboardSync.setTarget(selected, connected: sameInput || sameDesktop || headlessReachable)
    }

    /// Keep the edge drop shelf on the edge the mouse layout already crosses.
    /// Without a configured layout it still offers the right edge, and it stays
    /// off entirely while no Linux device is paired.
    private func updateEdgeShelf(selected: String?, layout: InputLayout?) {
        guard let shelf = edgeDropShelf else { return }
        guard selected != nil else {
            shelf.activeEdge = nil
            return
        }
        shelf.activeEdge = layout?.edge == .left ? .left : .right
    }

    private func startInbox(for address: String?) {
        inbox.start(address: address, openProjects: { [weak self] in
            self?.showWorkbench()
        }, openDesktop: { [weak self] host in
            guard let self, self.workbenchModel.receivingPeer == host else { return }
            Task {
                guard self.workbenchModel.receivingPeer == host else { return }
                await self.desktop.showOrOpen(host: host)
            }
        })
    }

    private var notificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: "foxNotifications") as? Bool ?? true
    }

    private func registerHotkey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let controller = Unmanaged<LinkController>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in controller.showQuickActions() }
            return noErr
        }, 1, &spec, context, &hotkeyHandler)
        guard installed == noErr else { return }
        let identifier = EventHotKeyID(signature: 0x48414E44, id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_J), UInt32(controlKey | optionKey),
                                       identifier, GetApplicationEventTarget(), 0, &hotkey)
        Logger(subsystem: "io.github.niraven.handofffox", category: "Handoff")
            .info("Handoff Control-Option-J registration status: \(status)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        inbox.portForwards.stopAll()
        edgeDropShelf?.stop()
        desktop.disconnect()
        refreshLoop?.cancel()
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let hotkeyHandler { RemoveEventHandler(hotkeyHandler) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    private func showWorkbench() {
        dismissPanels()
        if workbenchWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 580, height: 450),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "Fox Ferry"
            window.contentMinSize = NSSize(width: 530, height: 410)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: Workbench(model: workbenchModel, clipboardSync: clipboardSync, inbox: inbox, desktop: desktop, input: model))
            window.center()
            workbenchWindow = window
        }
        NSApp.activate()
        workbenchWindow?.makeKeyAndOrderFront(nil)
    }

    private func showQuickActions() {
        popover.close()
        if let quickWindow, quickWindow.isVisible {
            quickWindow.orderOut(nil)
            return
        }
        if quickWindow == nil {
            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 332, height: 198),
                                 styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
            window.title = "Fox Ferry Quick Actions"
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isFloatingPanel = false
            window.level = .normal
            window.hidesOnDeactivate = true
            let view = NSHostingController(rootView: QuickActions(model: workbenchModel, clipboardSync: clipboardSync, desktop: desktop, inbox: inbox,
                input: model,
                close: { [weak window] in window?.orderOut(nil) },
                workbench: { [weak self] in self?.showWorkbench() }))
            view.sizingOptions = [.preferredContentSize]
            window.contentViewController = view
            window.center()
            quickWindow = window
        }
        NSApp.activate()
        quickWindow?.makeKeyAndOrderFront(nil)
        preparePanel()
    }

    private func redraw(lift: CGFloat = 0) {
        guard let art else {
            menuItem.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
            return
        }
        let reachability = workbenchModel.reachability(for: workbenchModel.selected)
        let dimmed = reachability.isUnreachable
        let needsAttention = warning
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            NSGraphicsContext.current?.imageInterpolation = .none
            art.draw(in: NSRect(x: 1, y: lift, width: 18, height: 18),
                     from: .zero, operation: .sourceOver, fraction: dimmed ? 0.45 : 1)
            if needsAttention {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: 15, y: 14, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = true
        menuItem.button?.image = image
        menuItem.button?.toolTip = workbenchModel.selected == nil
            ? "Fox Ferry"
            : "\(workbenchModel.selectedName) · \(reachability.summary)"
        menuItem.button?.setAccessibilityValue(reachability.summary)
    }
}


struct LinkPanel: View {
    @ObservedObject var model: LinkModel
    @ObservedObject var devices: WorkbenchModel
    @ObservedObject var clipboardSync: ClipboardSync
    @ObservedObject var desktop: RemoteDesktop
    @ObservedObject var inbox: HandoffInbox
    @ObservedObject var portForwards: PortForwardManager
    let close: () -> Void
    let workbench: () -> Void

    @AppStorage("foxShowsJobs") private var showsJobs = false
    @AppStorage("foxShowsAgents") private var showsAgents = false
    @State private var targetingFile = false
    @State private var reaction = 0
    @State private var jobsReachable: Bool?
    @State private var pairingAddress = ""
    @State private var pairing = false
    @State private var discoveredPeers: [PeerDiscovery.Candidate] = []
    @State private var enteringLink = false
    @State private var showsInputLayout = false
    @State private var link = ""
    @FocusState private var pairFocused: Bool
    @FocusState private var linkFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var palette: FoxPalette { FoxPalette(scheme: scheme) }
    private var reachability: PeerReachability { devices.reachability(for: devices.selected) }
    private var showsInput: Bool {
        model.inputPeerAddress != nil && model.inputPeerAddress == devices.selected
    }
    private var trimmedPair: String {
        pairingAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var noticeLine: (text: String, symbol: String, tone: Color)? {
        if let error = devices.error { return (error, "exclamationmark.circle", palette.danger) }
        if let running = devices.running { return (running, "hourglass", palette.textSecondary) }
        if let message = desktop.message { return (message, "display.trianglebadge.exclamationmark", palette.warning) }
        if let feedback = devices.clipboardFeedback { return (feedback, "clipboard", palette.textSecondary) }
        if let notice = devices.notice { return (notice, "checkmark.circle", palette.textSecondary) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            if devices.selected == nil {
                firstRun
            } else {
                OpenDesktopMenu(desktop: desktop, address: devices.selected)
                if reachability.isUnreachable { recovery }
                sendRow
                if enteringLink { linkRow }
                FoxTransferFeedback(inbox: inbox, address: devices.selected, device: devices.selectedName,
                                    busy: devices.running != nil)
                if showsInput { inputLayoutControl }
                lastProject
                if showsJobs { jobActivity }
                if showsAgents, !devices.agentsUnavailable { agentRow }
            }
            activeForwardRows
            if let line = noticeLine {
                Label(line.text, systemImage: line.symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(line.tone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(15)
        .frame(width: 318, alignment: .leading)
        .background(palette.panel)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand(perform: close)
        .task(id: showsJobs ? devices.selected : nil) {
            jobsReachable = nil
            guard showsJobs, let host = devices.selected else { return }
            await devices.loadSelectedIfNeeded(host)
            while !Task.isCancelled {
                let ready = await devices.refreshJobs()
                guard !Task.isCancelled, devices.selected == host else { return }
                jobsReachable = ready
                try? await Task.sleep(for: .seconds(devices.jobs.contains { $0.state.isActive } ? 3 : 10))
            }
        }
        .onChange(of: model.hop) { _, _ in
            if showsInput { reaction += 1 }
        }
        .onChange(of: devices.jobs) { previous, current in
            guard showsJobs else { return }
            let running = Set(previous.filter { $0.state.isActive }.map(\.id))
            if current.contains(where: { $0.state == .succeeded && running.contains($0.id) }) { reaction += 1 }
        }
        .onReceive(inbox.fileDeliveries) { file in
            if inbox.latestOutgoingFile(to: devices.selected)?.id == file.id { reaction += 1 }
        }
        .onChange(of: devices.selected) { _, _ in
            enteringLink = false
            showsInputLayout = false
            link = ""
        }
        .task(id: showsAgents ? devices.selected : nil) {
            guard showsAgents else { return }
            await devices.loadAgents()
        }
        .onDisappear {
            targetingFile = false
            showsInputLayout = false
            enteringLink = false
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            FoxCompanion(attentive: targetingFile, reaction: reaction)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(devices.selected == nil ? "Fox Ferry" : devices.selectedName)
                    .help(devices.selected ?? "Fox Ferry")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showsInput {
                    HStack(spacing: 5) {
                        Circle().fill(model.status?.usable == true ? palette.success : palette.textTertiary)
                            .frame(width: 7, height: 7)
                        Text(model.diagnostic?.title ?? model.status?.title ?? "Checking input…")
                    }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(model.diagnostic?.detail ?? "Checking the mouse and keyboard connection.")
                } else if devices.selected != nil {
                    FoxStatusLine(reachability: reachability)
                } else {
                    Text("No Linux computer paired")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.textTertiary)
                }
                if targetingFile, devices.selected != nil {
                    Text("Drop to send to \(devices.selectedName)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            optionsMenu
        }
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { items, _ in
            guard devices.acceptFileDrop(items) else { return false }
            close()
            return true
        } isTargeted: { value in
            targetingFile = value && devices.selected != nil && devices.running == nil
        }
    }

    private var inputLayoutControl: some View {
        DisclosureGroup(isExpanded: $showsInputLayout) {
            InputLayoutPanel(layout: model.layout, busy: model.updating, feedback: model.layoutFeedback,
                             peerName: devices.selectedName) { edge in
                Task { await model.setLayout(edge) }
            }
            if showsInputLayout, let address = devices.selected {
                ProtectedTyping(address: address).id(address)
            }
            if model.status?.connected != true, let detail = model.diagnostic?.detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } label: {
            Label("Mouse & keyboard", systemImage: "keyboard")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.textPrimary)
        }
        .padding(.vertical, 6)
        .task(id: showsInputLayout) {
            if showsInputLayout { await model.loadLayout() }
        }
    }

    private var optionsMenu: some View {
        Menu {
            if devices.selected != nil {
                Button("Send a link…") {
                    enteringLink = true
                    linkFocused = true
                }
                Button("Send a screenshot…") { close(); devices.chooseFile(imagesOnly: true) }
                Button("Choose receive folder…") { close(); devices.chooseReceiveFolder() }
                Divider()
                Toggle("Show Linux jobs", isOn: $showsJobs)
                Toggle("Show Linux agents", isOn: $showsAgents)
                Button("Check connection") {
                    workbench()
                    Task { await devices.diagnose() }
                }
            }
            if showsInput, let status = model.status {
                Button(status.serverRunning ? "Pause keyboard sharing" : "Resume keyboard sharing") {
                    Task { await model.setPaused(status.serverRunning) }
                }
                .disabled(model.updating)
                if status.serverRunning {
                    Button("Reconnect keyboard sharing") {
                        Task { await model.reconnectInput() }
                    }
                    .disabled(model.updating)
                }
            }
            Divider()
            Button("All controls…", action: workbench)
            Button("Quit Fox Ferry") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("More actions")
        .help("More actions")
    }

    private var firstRun: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter the same address you use to sign in to Linux with an SSH key.")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("user@host or SSH alias", text: $pairingAddress)
                .textFieldStyle(.roundedBorder)
                .focused($pairFocused)
                .accessibilityLabel("SSH address")
                .onSubmit(pair)
                .onChange(of: pairingAddress) { _, _ in devices.clearPairingError() }
            discoveredPeerRows
            Button(pairing ? "Pairing…" : "Pair Linux") { pair() }
                .buttonStyle(FoxPrimaryButtonStyle())
                .disabled(pairing || !PeerClient.validAddress(trimmedPair))
            if PeerClient.validAddress(trimmedPair) {
                Button(devices.checkingPreflight ? "Checking…" : "Check this address first") {
                    Task { await devices.preflightCheck(trimmedPair) }
                }
                .buttonStyle(FoxSecondaryButtonStyle(compact: true))
                .disabled(devices.checkingPreflight)
            }
            if let check = devices.preflight, devices.preflightAddress == trimmedPair {
                FoxChecklist(steps: check.steps)
                    .padding(.top, 1)
            }
            Text("Check it first: ssh \(trimmedPair.isEmpty ? "user@host" : trimmedPair) should sign in without a password.")
                .font(.system(size: 10))
                .foregroundStyle(palette.textTertiary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let error = devices.pairingError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                if devices.needsHostVerification { hostKeyPrompt }
            }
        }
        .padding(11)
        .foxCard()
        .onAppear { pairFocused = true }
        .task {
            let candidates = await PeerDiscovery.discover()
            if !Task.isCancelled { discoveredPeers = candidates }
        }
    }

    @ViewBuilder private var discoveredPeerRows: some View {
        if !discoveredPeers.isEmpty {
            Text("Discovered SSH addresses")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.textSecondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(discoveredPeers) { peer in
                        Button {
                            pairingAddress = peer.address
                            pairFocused = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "desktopcomputer")
                                Text(peer.name).lineLimit(1)
                                if peer.address != peer.name {
                                    Text(peer.address)
                                        .foregroundStyle(palette.textTertiary)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(FoxSecondaryButtonStyle(compact: true))
                        .help("Use \(peer.address) as the SSH address")
                    }
                }
            }
            .frame(height: CGFloat(min(discoveredPeers.count, 3)) * 27)
            .disabled(pairing)
        }
    }

    @ViewBuilder private var activeForwardRows: some View {
        if !portForwards.activeForwards.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Label("Forwarded Linux ports", systemImage: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(portForwards.activeForwards) { forward in
                            HStack(spacing: 6) {
                                Text("\(devices.deviceName(forward.address)) · :\(forward.remotePort)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                                    .help("127.0.0.1:\(forward.localPort) on this Mac")
                                Spacer(minLength: 0)
                                Button("Stop") { portForwards.stop(forward.id) }
                                    .buttonStyle(FoxSecondaryButtonStyle(compact: true))
                                    .accessibilityLabel("Stop forwarding Linux port \(forward.remotePort)")
                            }
                        }
                    }
                }
                .frame(height: CGFloat(min(portForwards.activeForwards.count, 3)) * 28)
            }
            .padding(9)
            .foxCard(raised: false, radius: 10)
        }
    }

    @ViewBuilder private var hostKeyPrompt: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let error = devices.hostKeyError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if devices.loadingHostKeys {
                Text("Reading the host key…")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textTertiary)
            } else if devices.hostKeys.isEmpty {
                Button("Copy verification command") {
                    devices.copyHostVerificationCommand(for: trimmedPair)
                }
                .buttonStyle(FoxSecondaryButtonStyle(compact: true))
            } else {
                Text("Compare each fingerprint with the corresponding host key on Linux before trusting this computer.")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)
                ForEach(devices.hostKeys) { key in
                    Text("\(key.type) \(key.fingerprint)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                HStack(spacing: 6) {
                    Button("Trust and pair") {
                        Task {
                            if await devices.trustHost(trimmedPair) { pair() }
                        }
                    }
                    .buttonStyle(FoxSecondaryButtonStyle(compact: true))
                    Button("Copy command") {
                        devices.copyHostVerificationCommand(for: trimmedPair)
                    }
                    .buttonStyle(FoxSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("\(devices.selectedName) is not answering. Wake it, or check that its SSH address still resolves.")
                .font(.system(size: 11))
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Try again") {
                    guard let address = devices.selected else { return }
                    Task { await devices.select(address) }
                }
                .buttonStyle(FoxPrimaryButtonStyle(compact: true))
                Button("Check connection") {
                    workbench()
                    Task { await devices.diagnose() }
                }
                .buttonStyle(FoxSecondaryButtonStyle(compact: true))
            }
        }
        .padding(10)
        .foxCard(raised: false)
    }

    private var sendRow: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Send to Linux")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                destinationMenu
            }
            SendActions(model: devices, sync: clipboardSync, close: close) {
                enteringLink.toggle()
                linkFocused = enteringLink
            }
        }
    }

    private var destinationMenu: some View {
        Menu {
            ForEach(devices.volumes) { disk in
                Button {
                    devices.setSendVolume(disk.id)
                } label: {
                    if disk.id == devices.sendVolume {
                        Label(disk.name, systemImage: "checkmark")
                    } else {
                        Text(disk.name)
                    }
                }
            }
            Divider()
            Button("Choose receive folder…") { close(); devices.chooseReceiveFolder() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "internaldrive")
                Text(devices.volumeName(devices.sendVolume)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, 8)
            .frame(maxWidth: 158, minHeight: 26, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .help("Where files land on Linux")
        .accessibilityLabel("Destination, \(devices.volumeName(devices.sendVolume))")
    }

    private var linkRow: some View {
        HStack(spacing: 6) {
            TextField("https://…", text: $link)
                .textFieldStyle(.roundedBorder)
                .focused($linkFocused)
                .accessibilityLabel("Link to open on Linux")
                .onSubmit(sendLink)
            Button("Open", action: sendLink)
                .buttonStyle(FoxPrimaryButtonStyle(compact: true))
                .disabled(FileHandoff.browserURL(link.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
        }
    }

    @ViewBuilder private var lastProject: some View {
        if let address = devices.selected, let project = devices.lastProjects[address] {
            Button {
                Task { await devices.open(project) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(palette.textSecondary)
                    Text("Open \(project.name)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foxCard(radius: 10)
            .disabled(devices.running != nil)
        }
    }

    @ViewBuilder private var agentRow: some View {
        if devices.agents.isEmpty {
            Label("No agent sessions on Linux", systemImage: "terminal")
                .font(.system(size: 11))
                .foregroundStyle(palette.textTertiary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(devices.agents.prefix(3)) { agent in
                    HStack(spacing: 6) {
                        Circle().fill(palette.success).frame(width: 5, height: 5)
                        Text(agent.agent)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Text(agent.session)
                            .font(.system(size: 10))
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
                if devices.agents.count > 3 {
                    Text("+\(devices.agents.count - 3) more")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.textTertiary)
                }
            }
            .padding(9)
            .foxCard(raised: false, radius: 10)
        }
    }

    @ViewBuilder private var jobActivity: some View {
        if jobsReachable == true, let job = devices.jobs.first(where: { $0.state.isActive }) ?? devices.jobs.first {
            Button {
                let host = devices.selected
                workbench()
                Task {
                    if host == devices.selected { await devices.inspectJob(job) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: job.state.isActive ? "hourglass" :
                            job.state == .succeeded ? "checkmark.circle" :
                            job.state == .failed ? "exclamationmark.circle" : "minus.circle")
                        .foregroundStyle(job.state == .failed ? palette.warning : palette.success)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.title).lineLimit(1).foregroundStyle(palette.textPrimary)
                        Text(job.state.label).font(.system(size: 10)).foregroundStyle(palette.textTertiary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foxCard(raised: false, radius: 10)
            .help("Open this job in Fox Ferry")
        } else {
            Label(jobsReachable == nil ? "Checking Linux jobs…" :
                    jobsReachable == true ? "No recent Linux jobs" : "Linux job status unavailable",
                  systemImage: "terminal")
                .font(.system(size: 11))
                .foregroundStyle(palette.textTertiary)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: workbench) {
                Label("All controls", systemImage: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            if devices.selected != nil, case .unreachable = reachability,
               let seen = devices.lastSeen[devices.selected ?? ""] {
                Text("Last seen \(seen.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textTertiary)
            }
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(FoxIconButtonStyle())
                .accessibilityLabel("Close menu")
                .help("Close menu (Esc)")
        }
    }

    private func pair() {
        guard PeerClient.validAddress(trimmedPair), !pairing else { return }
        pairing = true
        Task {
            await devices.pair(trimmedPair)
            pairing = false
            if devices.pairingError == nil {
                pairingAddress = ""
                pairFocused = false
            }
        }
    }

    private func sendLink() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileHandoff.browserURL(text) != nil else { return }
        Task {
            await devices.openLink(text)
            if devices.error == nil {
                link = ""
                enteringLink = false
            }
        }
    }
}
