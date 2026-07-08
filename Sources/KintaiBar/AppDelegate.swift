import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let webViewController = WebViewController()
    private let scraper = HistoryScraper()
    private let scheduler = ReminderScheduler()
    private var minuteTimer: Timer?
    private var lastScrapeAt: Date?
    private var lastRawHistoryText = ""

    private(set) var currentState: WorkState = .unknown
    private(set) var currentPunches = TodayPunches()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        Notifier.shared.requestAuth()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = WorkState.unknown.statusIcon
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        popover.contentViewController = webViewController
        popover.contentSize = NSSize(width: 420, height: 640)
        popover.behavior = .transient
        popover.delegate = self

        // ポップオーバー内で打刻ボタンが押されたら、すぐ状態に反映して30秒後に履歴で裏取りする
        webViewController.onPunchButtonClicked = { [weak self] label in
            guard let self else { return }
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm"
            // タイムカード(JST)と表示を揃える。30秒後のスクレイプで正値に上書きされる。
            fmt.timeZone = TimeZone(identifier: "Asia/Tokyo")
            for type in PunchType.allCases where type.labels.contains(label) {
                self.currentPunches.add(type, time: fmt.string(from: Date()))
            }
            self.applyState(WorkState.derive(from: self.currentPunches))
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self.startScrape() }
        }

        scraper.onResult = { [weak self] result in self?.handleScrape(result) }

        minuteTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.tick()
        }
        minuteTimer?.tolerance = 5

        startScrape()
    }

    /// メニューバー常駐（accessory）アプリはメインメニューを持たないため、
    /// Edit メニューを裏で設定しておかないと Cmd+C/V/X などがWebViewに届かない。
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "KintaiBar を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - 定期処理

    private func tick() {
        let interval = TimeInterval(Settings.shared.checkIntervalMinutes * 60)
        if lastScrapeAt == nil || Date().timeIntervalSince(lastScrapeAt!) >= interval {
            startScrape()
        }
        scheduler.tick(state: currentState, punches: currentPunches)
        // 勤務時間の表示を毎分更新する（再スクレイプ不要、メニューバー文字列とバナーのみ）
        refreshDisplay()
    }

    private func startScrape() {
        lastScrapeAt = Date()
        scraper.refresh()
    }

    private func handleScrape(_ result: ScrapeResult) {
        switch result {
        case .ok(let payload):
            let rowsText = payload.rows.map { $0.joined(separator: " | ") }.joined(separator: "\n")
            lastRawHistoryText = "［テーブル行］\n\(rowsText)\n\n［ページ全文］\n\(payload.text)"
            currentPunches = HistoryParser.parse(payload: payload)
            applyState(WorkState.derive(from: currentPunches))
            // 状態が変わった直後に通知判定もしておく
            scheduler.tick(state: currentState, punches: currentPunches)
        case .needsLogin:
            applyState(.needsLogin)
            scheduler.tick(state: currentState, punches: currentPunches)
        case .error:
            // 一時的な失敗は前回の状態を保つ
            break
        }
    }

    private func applyState(_ state: WorkState) {
        currentState = state
        refreshDisplay()
    }

    /// メニューバーの表示・ツールチップ・ポップオーバー内バナーを現在値で更新する
    private func refreshDisplay() {
        statusItem.button?.title = menuBarTitle()
        let detail = currentPunches.summary.isEmpty ? "今日の打刻はまだありません" : currentPunches.summary
        statusItem.button?.toolTip = "\(currentState.statusTitle)\n\(detail)"
        webViewController.updatePunches(currentPunches)
    }

    /// メニューバーに出す文字列。設定がONで出勤済みなら「アイコン 勤務時間(H:MM)」を出す。
    private func menuBarTitle() -> String {
        let icon = currentState.statusIcon
        guard Settings.shared.showWorkedTimeInMenuBar,
              currentPunches.has(.clockIn),
              let r = currentPunches.workedAndBreakMinutes() else { return icon }
        switch currentState {
        case .working, .onBreak, .clockedOut:
            return "\(icon) \(r.worked / 60):\(String(format: "%02d", r.worked % 60))"
        default:
            return icon
        }
    }

    /// ポップオーバーを閉じたら（ログインや打刻の直後の可能性が高いので）すぐ状態を取り直す
    func popoverDidClose(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.startScrape()
        }
    }

    // MARK: - メニューバー操作

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = statusItem.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func showMenu() {
        let menu = NSMenu()

        let stateItem = NSMenuItem(title: "状態: \(currentState.statusTitle)", action: nil, keyEquivalent: "")
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        if !currentPunches.summary.isEmpty {
            let punchItem = NSMenuItem(title: currentPunches.summary, action: nil, keyEquivalent: "")
            punchItem.isEnabled = false
            menu.addItem(punchItem)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "今すぐチェック", action: #selector(checkNow), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "打刻ページを開き直す", action: #selector(reloadPage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "タイムカード（勤務表）を開く", action: #selector(openMonthly), keyEquivalent: "").target = self
        menu.addItem(withTitle: "設定…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "ログイン時に起動", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())
        menu.addItem(withTitle: "履歴テキストを保存（デバッグ）", action: #selector(dumpHistory), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "終了", action: #selector(quit), keyEquivalent: "q").target = self

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func checkNow() {
        startScrape()
    }

    @objc private func reloadPage() {
        webViewController.reload()
    }

    @objc private func openMonthly() {
        if !popover.isShown { togglePopover() }
        // ポップオーバーが開いてページが見えてから「タイムカード」をクリックする
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.webViewController.openTimecard()
        }
    }

    @objc private func openSettings() {
        SettingsWindowController.show()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "ログイン時起動の設定に失敗しました"
            alert.informativeText = "アプリを /Applications に置いてから再度お試しください。\n\(error.localizedDescription)"
            alert.runModal()
        }
    }

    @objc private func dumpHistory() {
        let path = NSString("~/Desktop/kintai-history-dump.txt").expandingTildeInPath
        let content = lastRawHistoryText.isEmpty ? "（まだ履歴を取得できていません。今すぐチェックを実行してから再度お試しください）" : lastRawHistoryText
        try? content.write(toFile: path, atomically: true, encoding: .utf8)
        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
