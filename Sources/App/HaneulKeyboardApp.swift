import SwiftUI
import AppKit
import Carbon
import OnePercent

/// 시작하는 자리는 `HaneulKeyboardMain`이다.
struct HaneulKeyboardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // (메뉴바 좌상단 버그 수정) SwiftUI MenuBarExtra → AppKit NSStatusItem 전환.
        // MenuBarExtra의 커스텀/동적 label에서 메뉴가 화면 좌상단(0,0)에 뜨던 문제를
        // NSStatusItem + NSMenu(팝업 위치가 OS 표준이라 견고)로 근본 해결한다.
        // 2026-11-13 (#227, 리뷰 app-ui-F-7·F-11 정정): 설정 창도 시작하기와 같이 AppDelegate가 NSWindow로 연다(`showSettings`).
        // 예전 주석은 "설정 화면은 SwiftUI Settings로 그대로 둔다"였지만 macOS 26에서 그 장면을 여는 길이 동작하지 않아 바꾼 지 오래다.
        // SwiftUI App에는 장면이 하나 있어야 해서 Settings 장면은 빈 채로 남기고, 그 장면을 여는 ⌘,(앱 설정 명령)는
        // 우리 설정 창을 열게 바꾼다 — 예전엔 ⌘,가 AppDelegate가 모르는 두 번째 설정 창(따로 노는 상태)을 열 수 있었다.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(MenuBarMenuItem.settingsTitle) { appDelegate.openSettingsFromCommand() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    /// 2026-11-07 (#176): 입력기 갱신은 옮기기 판단 뒤에 한다(`applicationWillFinishLaunching`).
    let core = AppCore(activateIMEOnLaunch: false)
    /// 2026-11-06 (#154): 설정에서 아이콘을 끄면 nil이다.
    private var statusItem: NSStatusItem?
    private var launchedAsLoginItem = false
    private var launch = AppLaunchCompletion()
    private var bundleWatcher: AppBundleWatcher?
    private var onboardingWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var supportWindow: NSWindow?
    private var updateNoticeWindow: NSWindow?
    /// 2026-11-06 (#156): 닫으면 설정 창을 놓아주므로 다시 열 때 이어 줄 값만 따로 둔다(앱이 떠 있는 동안만).
    private var settingsFrame: NSRect?
    private var lastSettingsTab = SettingsTab.automatic

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 응용 프로그램 폴더 밖이면 옮긴다(App Translocation 방지) — 메뉴바 생성보다 먼저.
        // (#32) 옮기기 판단이 끝난 뒤에야 "내가 여기 있다"를 IME에 기록한다 — 옮겨서 재실행되면
        // 새 인스턴스가 다시 기록하고, 옮기지 않고 종료하면 여기까지 오지 않는다.
        // 2026-11-07 (#176, 리뷰 install-update-F-9): 입력기 갱신·활성화도 옮기기 판단 뒤로 옮겼다. 예전엔 코어를 만들 때 예약돼, 옮기기 창이
        // 떠 있는 동안 곧 버려질 복사본이 설치된 입력기를 교체할 수 있었다. 곧 끝나는 인스턴스는 건드리지 않고 새 인스턴스에 맡긴다.
        let outcome = AppLaunchSequence.run(
            moveApp: { AppMover.moveToApplicationsIfNeeded(onOpenFailed: { [weak self] in self?.note(.handOffFailed) }) },
            recordAppPath: { AppCore.recordMainAppPathForIME() },
            activateIME: { core.ensureIMEActive() })
        note(.moveDecided(outcome))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        noteLaunchEvent()
        note(.didFinishLaunching)
    }

    private func note(_ event: AppLaunchCompletion.Event) {
        if launch.note(event) { finishLaunching() }
    }

    /// 시작의 나머지. 2026-12-30 (#286, 리뷰 36): 옮긴 앱이나 기존 최신본을 열고 끝날 인스턴스는 하지 않는다(판단은 `AppLaunchCompletion`).
    private func finishLaunching() {
        // 2026-11-06 (#157): 앱을 옮기는 판단(WillFinish)이 끝난 뒤의 경로를 지켜본다.
        let watcher = AppBundleWatcher(
            path: Bundle.main.bundlePath,
            isBusy: { [weak self] in
                guard let self else { return true }
                return self.core.isRemovingProduct || self.core.updater.phase == .installing
            },
            onGone: { [weak self] in
                self?.leaveLoginItems()
                NSApp.terminate(nil)
            })
        watcher.start()
        bundleWatcher = watcher
        // 2026-11-18 (#273): 업데이트 직후의 첫 실행인지 자동 확인(아래 `startAutomaticChecks`)이 최신 버전 기록을 바꾸기 전에 판단한다.
        let onboardingDone = UserDefaults.standard.bool(forKey: HaneulDefaultsKey.hasCompletedOnboarding)
        let justUpdated = HaneulUpdate.noteLaunch(core.updater, onboardingDone: onboardingDone) != nil
        // (멀티모니터 좌상단 버그 — 근본 수정) status item 생성을 다음 런루프로 지연한다.
        // 재부팅 직후 메뉴바 레이아웃이 끝나기 전에 status item을 만들면 button의 window
        // 좌표가 (0,0)으로 잡혀 statusItem.menu 자동 팝업이 메뉴를 화면 좌상단에 띄웠다.
        // 메뉴바가 준비된 뒤 생성하면 좌표가 정상이라, 기본 메뉴바 앱과 동일한 자동 팝업
        // 으로 메뉴가 아이콘 바로 아래에 정확히 뜬다(수동 popUp의 위치 오차·메뉴바 침범도
        // 사라진다).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyMenuBarIconPreference()
            self.registerLoginItemIfNeeded()
            switch MenuBarIconDecision.launchWindow(
                onboardingDone: onboardingDone,
                iconVisible: self.menuBarIconVisible,
                launchedAsLoginItem: self.launchedAsLoginItem,
                justUpdated: justUpdated,
                imeMissing: IMEInstaller.isMissingFromDisk()) {
            case .onboarding: self.showOnboarding()
            case .settings: self.showSettings(tab: .appManagement)
            case .updateDone, .installIME: self.showSettings(tab: .update)
            case .none: self.openSettingsIfIconHidden()
            }
        }

        // 2026-11-06 (#154): 메뉴바 아이콘을 꺼도 메뉴에 있던 일은 설정에서 할 수 있어야 한다.
        NotificationCenter.default.addObserver(self, selector: #selector(applyMenuBarIconPreference),
                                               name: .haneulMenuBarIconChanged, object: nil)
        // 2026-11-08 (#209): 앱 관리의 `시작하기 다시 보기` 버튼을 빼서 그 알림도 지웠다. 안내는 메뉴바 메뉴에서 연다.

        core.updater.onUpdateAvailable = { [weak self] update in
            self?.showUpdateNotice(update)
        }
        // 실행 시/정기 틱에 확인할 때가 됐는지(매월 1일 기준, 2026-11-08 #201)와 OFF 설정을 확인한다.
        // 토글 OFF면 네트워크에 나가지 않는다. 결과는 표시만 — 설치는 사용자 클릭.
        core.updater.startAutomaticChecks()

        // 입력 소스 변경 알림은 메뉴바 도움말·접근성 설명과 실제 상태 갱신에만 사용한다.
        // 2026-12-30 (#345, 리뷰 77): 앱이 앞에 왔다가 물러난 뒤에는 macOS가 이 알림을 붙잡아 두었다가 다음 알림이 올 때 준다.
        // 그래서 아이콘 설명이 입력 소스를 한 번씩 늦게 말했다. 바로 달라고 등록한다(블록으로 받는 등록에는 이 선택지가 없다).
        let inputSources = DistributedNotificationCenter.default()
        inputSources.addObserver(self, selector: #selector(selectedInputSourceChanged),
                                 name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                                 object: nil, suspensionBehavior: .deliverImmediately)
        // 2026-11-07 (#177, 리뷰 app-ui-F-1): 시스템 설정에서 하늘키보드를 켜고 끄는 알림과 앱 활성화는 안내 창에만 있었다.
        // 앱 전체가 받아 입력기 상태를 갱신한다 — 메뉴·설정(앱 관리)이 갱신 전 값으로 "미설치"를 말하지 않게.
        inputSources.addObserver(self, selector: #selector(enabledInputSourcesChanged),
                                 name: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
                                 object: nil, suspensionBehavior: .deliverImmediately)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidBecomeActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    /// 2026-11-13 (#227, 리뷰 app-ui-F-8): macOS 26은 시스템 설정 → 메뉴 막대에서 아이콘을 숨길 수 있고 앱에 따로 알리지 않는다.
    /// 앱 안 토글이 켜져 있어 창 없이 시작했는데 아이콘이 실제로 화면에 없으면, 직접 실행한 사람에게는 아무 일도 없는 것처럼 보인다.
    /// 메뉴 막대가 아이콘을 놓을 시간을 준 뒤 실제로 보이는지 확인하고, 안 보이면 설정 창을 연다(로그인 실행은 열지 않는다).
    /// 안 보이는 까닭은 `SettingsEntryDecision.iconPlacement`가 가린다(2026-12-30 #345) — 확인하지 못하면 아이콘이 없는 것으로 본다.
    private func openSettingsIfIconHidden() {
        guard !launchedAsLoginItem else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.settingsWindow == nil, self.onboardingWindow == nil else { return }
            if SettingsEntryDecision.shouldOpenSettingsAfterLaunch(
                launchedAsLoginItem: self.launchedAsLoginItem, iconPreferenceOn: self.menuBarIconVisible,
                icon: self.iconPlacement) {
                self.showSettings(tab: self.preferredSettingsTab)
            }
        }
    }

    private var iconPlacement: SettingsEntryDecision.IconPlacement {
        let window = statusItem?.button?.window
        return SettingsEntryDecision.iconPlacement(
            visible: window?.occlusionState.contains(.visible) == true, icon: window?.frame,
            screens: NSScreen.screens.map(\.frame), menuBars: Self.menuBarFrames())
    }

    /// 지금 화면에 나와 있는 메뉴 막대의 자리. 전체 화면이나 자동 가리기로 물러난 메뉴 막대는 창 목록에 없다.
    private static func menuBarFrames() -> [CGRect] {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return windows.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  window[kCGWindowOwnerName as String] as? String == "Window Server",
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  var frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            frame.origin.y = top - frame.maxY   // 창 목록은 화면 위에서, AppKit은 아래에서 잰다.
            return frame
        }
    }

    @objc private func appDidBecomeActive() {
        core.refreshIMEStatus()
    }

    /// 2026-11-05 (#142): 메뉴바 아이콘에 기대지 않는다(HIG "Avoid relying on the presence of menu bar extras").
    /// macOS 26부터 사용자가 시스템 설정 → 메뉴 막대에서 아이콘을 끌 수 있다. 실행 중에 앱을 다시 열면 설정으로 안내한다.
    /// 2026-11-06 (#154): 설정에서 아이콘을 꺼 둔 상태라면 다시 켜는 항목이 있는 앱 관리로 바로 간다.
    /// 2026-11-13 (#227, 리뷰 app-ui-F-4): 설치가 필요하면 「설치·업데이트」로 연다(`SettingsEntryDecision`, 아이콘을 껐으면 종전대로 앱 관리).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showSettings(tab: preferredSettingsTab) }
        return true
    }

    /// 2026-11-06 (#154): 로그인 항목으로 떴는지 시스템의 실행 이벤트로 본다. 실측: WillFinish에서는 이벤트가 비어 있고
    /// DidFinish 안에서만 읽힌다. 그래서 비동기 블록에 들어가기 전에 확인한다.
    private func noteLaunchEvent() {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication) else { return }
        let source = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        if source == OSType(keyAELaunchedAsLogInItem) { launchedAsLoginItem = true }
    }

    /// 2026-11-08 (#201): 아이콘을 꺼 둔 채면 등록하지 않는다 — 아이콘 토글 하나가 둘 다 정한다.
    /// 2026-12-30 (#286, 리뷰 40): 등록된 뒤에만 시도했다고 적는다. 예전엔(#160) 먼저 적고 오류를 버려, 한 번 실패하면 앱을 다시 열어도 등록하지 않았다.
    private func registerLoginItemIfNeeded() {
        let defaults = UserDefaults.standard
        guard LoginItemDecision.shouldAutoRegister(
            onboardingDone: defaults.bool(forKey: HaneulDefaultsKey.hasCompletedOnboarding),
            iconVisible: menuBarIconVisible,
            alreadyTried: defaults.bool(forKey: LoginItemDecision.autoRegisteredKey),
            bundlePath: Bundle.main.bundlePath) else { return }
        if LoginItem.state != .off || LoginItem.turnOn() { defaults.set(true, forKey: LoginItemDecision.autoRegisteredKey) }
    }

    /// 2026-12-30 (#345, 리뷰 72): 켜져 있는 채로 버려진 앱은 로그인 항목에서도 뺀다. 앱 파일이 없어진 뒤에는 뺄 수 없고, 시스템 설정의 목록에 줄이 남는다.
    /// Finder는 켜진 앱을 휴지통에 넣지 않으므로 정리 도구나 터미널로 옮긴 경우다. 앱을 끄고 버리면 뺄 앱이 없어 줄이 남는다(2026-12-31 가상 Mac 실측) — 전체 제거는 남기지 않는다.
    /// 켜져 있던 항목이면 등록했다는 기록도 지워, 앱을 되살려 열면 다시 등록한다. 사용자가 시스템 설정에서 꺼 둔 항목은 되살려도 다시 켜지 않는다.
    private func leaveLoginItems() {
        let state = LoginItem.state
        guard state != .off, (try? LoginItem.set(enabled: false)) != nil else { return }
        if state == .on { UserDefaults.standard.removeObject(forKey: LoginItemDecision.autoRegisteredKey) }
    }

    private var menuBarIconVisible: Bool {
        MenuBarIconDecision.isVisible(storedValue: UserDefaults.standard.object(forKey: MenuBarIconDecision.defaultsKey))
    }

    /// 2026-11-06 (#154): 아이콘을 끄면 항목 자체를 지운다. 켤 때는 메뉴바가 이미 준비된 뒤라 바로 만들어도 좌표가 정상이다.
    @objc private func applyMenuBarIconPreference() {
        if menuBarIconVisible {
            if statusItem == nil { setupStatusItem() }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func setupStatusItem() {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = statusItem
        if let button = statusItem.button {
            // 2026-10-09: 사용자 확정 처마/ㅎ. 안내 화면과 같은 템플릿을 쓴다.
            button.image = HaneulStatusIcon.image
            button.imagePosition = .imageOnly
            button.title = ""
            updateButtonDescription()
        }
        let menu = NSMenu()
        // Keep explicit busy-state disabling when AppKit updates the menu.
        menu.autoenablesItems = false
        menu.delegate = self          // 열 때마다 menuNeedsUpdate로 동적 재구성
        statusItem.menu = menu        // 기본 앱과 동일한 자동 팝업 — 아이콘 바로 아래에 정확히
    }

    deinit { DistributedNotificationCenter.default().removeObserver(self) }

    @objc private func selectedInputSourceChanged() { updateButtonDescription() }
    @objc private func enabledInputSourcesChanged() { core.refreshIMEStatus() }

    /// 2026-11-07 (#177, 리뷰 app-ui-F-7): 한국어/영어로만 말하지 않는다. 하늘키보드인지, 아니면 어떤 입력 소스인지를 사실대로 적는다.
    private func updateButtonDescription() {
        core.refreshInputSource()
        statusItem?.button?.toolTip = core.inputSource.toolTip
        statusItem?.button?.setAccessibilityLabel(core.inputSource.accessibilityLabel)
    }

    // MARK: - NSMenuDelegate (메뉴 열 때마다 현재 상태로 재구성)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        updateButtonDescription()
        let hasCompleted = UserDefaults.standard.bool(forKey: HaneulDefaultsKey.hasCompletedOnboarding)

        // 2026-11-08 오너(#201): 맨 위의 버전·현재 입력 소스 줄을 뺐다. 버전은 설정에 있고, 입력 소스는 여기서 볼 이유가 없다.
        // (입력 소스 설명은 아이콘의 도움말·접근성 설명에 그대로 남는다 — `updateButtonDescription`.)
        // 할 일이 있을 때만(입력기가 꺼졌거나 없을 때, 새 버전이 있을 때) 맨 위에 한 줄이 생긴다.
        var hasNotice = false
        // 2026-11-14 (#224 오너 결정, #246): 다른 앱이 켠 보안 입력 때문에 한글이 멈춘 동안이면 맨 위에 이유와 푸는 법(누를 수 없는 줄).
        // 메뉴를 열 때 한 번만 본다 — 평소 비용 0. 입력기의 보호 동작은 바꾸지 않는다.
        let secureLines = SecureInputNotice.menuLines(secureInputOn: IsSecureEventInputEnabled())
        for line in secureLines {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        if !secureLines.isEmpty { hasNotice = true }
        // 2026-11-05 오너(#142): "영어로 전환"을 뺐다. 한영 전환은 Caps Lock과 시스템 입력 메뉴가 맡는다.
        // 2026-11-07 (#177, 리뷰 app-ui-F-1): 입력기 상태는 비동기로 읽는다. 읽기 전·작업 중에는 틀린 말("미설치")을 하지 않는다. (#32) 꺼진 상태는 한 번에 되살린다.
        // 2026-11-08 (#201): 열려 있는 메뉴를 나중에 고치지 않는다. 오너가 첫 설치 때 메뉴가 화면 끝까지 길게 나온 것을 봤다.
        // 원인은 확인하지 못했지만(재현 못 함), 열린 메뉴의 줄을 숨기고 보이고 제목을 바꾸던 이 자리가 우리 코드의 유일한 의심 구조다.
        // 그래서 상태를 아직 모르면 줄을 아예 넣지 않고, 메뉴를 열 때 읽기만 새로 시작해 다음에 열 때 반영한다.
        let presentation = IMEStatusPresentation.resolve(
            statusKnown: core.imeStatusKnown, busy: core.isPreparingIME,
            installed: core.imeInstalled, disabled: core.imeDisabled)
        // 2026-11-13 (#227, 리뷰 app-ui-F-4): 미설치 줄도 누를 수 있다 — 설정의 「설치·업데이트」를 연다. 예전엔 회색 줄이라 막다른 길이었다.
        // 줄을 만들 때 동작만 다르게 준다(열린 메뉴는 고치지 않는다는 #201 원칙과 무관).
        if presentation != .checking, let title = presentation.menuTitle {
            switch presentation.menuAction {
            case .reenable: add(menu, title, #selector(reenableIME))
            case .openInstallSettings: add(menu, title, #selector(openInstallSettings))
            case .none:
                let item = add(menu, title, #selector(reenableIME))
                item.isEnabled = false
                item.action = nil
            }
            hasNotice = true
        }
        // 2026-10-24: 메뉴와 알림 모두 기존 버전·업데이트 화면으로 안내한다.
        // 2026-11-13 (#227, 리뷰 app-ui-F-2): 앱을 다시 켜 저장된 최신 번호만 남은 때도 같은 줄을 보인다(설정의 판단과 같다).
        if core.updater.screen.showsMenuNotice {
            let version: String? = if case .available(let available) = core.updater.phase { available.tag } else { core.updater.latestVersion }
            if let version {
                add(menu, MenuBarMenuItem.updateTitle(version: version), #selector(openUpdateSettings))
                hasNotice = true
            }
        }
        if hasNotice { menu.addItem(.separator()) }

        // 2026-11-14 오너(#246): 줄임표를 빼고 세 항목에 아이콘(책·톱니·하트)을 단다 — `MenuBarMenuItem`.
        add(menu, MenuBarMenuItem.onboardingTitle(hasCompleted: hasCompleted), #selector(showOnboarding), symbol: MenuBarMenuItem.onboardingSymbol)
        menu.addItem(.separator())
        add(menu, MenuBarMenuItem.settingsTitle, #selector(openSettings), symbol: MenuBarMenuItem.settingsSymbol)
        // 2026-11-05 오너(#142): "새 버전 확인…"을 뺐다. 설정 → 버전·업데이트의 「지금 확인」이 같은 일을 한다.
        add(menu, SupportView.title, #selector(openSupport), symbol: MenuBarMenuItem.supportSymbol)
        menu.addItem(.separator())
        // 2026-11-05 오너(#142): 종료의 뜻을 분명히 한다 — 메뉴바 앱만 꺼진다. 입력기는 별도 프로세스라 계속 동작한다.
        let quitItem = add(menu, MenuBarMenuItem.quitTitle, #selector(quit), key: "q")
        // 2026-11-07 (#177, 리뷰 app-ui-F-4): 제거가 메인 스레드 밖에서 도는 동안 앱을 끝내면 반쯤 지워진 채 남는다.
        quitItem.isEnabled = !core.isRemovalInProgress
        // 2026-11-09 오너(#216): 돌아오는 길을 설정 → 앱 관리 설명과 같은 말(`앱`에서 실행)로 맞춘다.
        quitItem.toolTip = "메뉴바 아이콘만 사라져요. 한글 입력과 영어 자동 변환은 그대로 돼요. 다시 켜려면 앱에서 하늘키보드를 실행해 주세요."
    }

    func menuWillOpen(_ menu: NSMenu) {
        // 2026-11-08 (#201): 다음에 열 때를 위해 읽기만 시작한다. 열린 메뉴는 고치지 않는다(위 menuNeedsUpdate 주석).
        core.refreshIMEStatus()
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "", symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            // 2026-11-15 오너(#246): macOS 27부터 AppKit이 메뉴 항목 이미지를 보통 숨긴다(SDK NSMenuItem.h `preferredImageVisibility` 설명) —
            // 후보 114에서 아이콘이 안 보였다. 27 이상에서만 항상 보이게 지정한다. 26 이하는 원래 이미지를 보이므로 그대로 둔다.
            if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
        }
        menu.addItem(item)
        return item
    }

    // MARK: - Actions

    @objc private func reenableIME() {
        Task { [weak self] in
            guard let self else { return }
            if let error = await core.reenableIME() {
                // 메뉴 항목은 결과를 보여 줄 곳이 없다 — 실패를 삼키지 않고 알린다(리뷰 M-3).
                let alert = NSAlert()
                alert.messageText = "한글 입력기를 다시 켜지 못했어요"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
            updateButtonDescription()
        }
    }

    @objc private func openSettings() {
        // 2026-11-13 (#227, 리뷰 app-ui-F-4): 설치가 필요하면 마지막 메뉴(처음엔 자동 변환) 대신 설치 버튼이 있는 곳으로 연다.
        showSettings(tab: preferredSettingsTab)
    }

    @objc private func openInstallSettings() {
        showSettings(tab: .update)
    }

    /// 2026-11-13 (#227, 리뷰 app-ui-F-7): ⌘,(앱 설정 명령)도 메뉴의 `설정…`과 같은 창을 연다.
    func openSettingsFromCommand() {
        openSettings()
    }

    /// 메뉴 `설정…`·앱 다시 열기에서 처음 보일 메뉴. nil이면 마지막으로 본 메뉴.
    private var preferredSettingsTab: SettingsTab? {
        SettingsEntryDecision.preferredTab(
            imeStatus: .resolve(statusKnown: core.imeStatusKnown, busy: core.isPreparingIME,
                                installed: core.imeInstalled, disabled: core.imeDisabled),
            refreshNeeded: core.imeRefreshNeeded, iconVisible: menuBarIconVisible)
    }

    @objc private func openUpdateSettings() {
        showSettings(tab: .update)
    }

    private func showUpdateNotice(_ update: AvailableUpdate) {
        updateNoticeWindow?.close()
        let window = UpdateNoticeWindow.make(version: update.tag, currentVersion: core.updater.currentVersion) { [weak self] in
            self?.showSettings(tab: .update)
        }
        window.delegate = self
        updateNoticeWindow = window
        // 2026-11-07 (#177, 리뷰 app-ui-F-2): 이 알림은 자동 확인(실행 시·1시간 틱)이 띄우므로 사용자가 다른 앱에 글을 치는 도중에 뜨기 쉽다.
        // 앱을 활성화하고 키 창으로 만들면 치던 글자가 이 창으로 새고 Return이 기본 버튼(‘버전·업데이트 열기’)을 눌러 설정 창이 뜬다.
        // 입력기 제품이라 글자가 다른 창으로 새는 쪽을 더 위험하게 본다 — 활성화하지 않고 창만 앞에 올린다.
        // 사용자가 직접 누르는 길(메뉴의 ‘새 버전’·창의 ‘버전·업데이트 열기’ 버튼)은 `showSettings`가 지금처럼 앞으로 가져온다.
        // 알림을 놓치지 않는지는 실기기로 본다(#177 — docs/manual-test-checklist.md의 「새 버전 안내창」 절).
        window.orderFrontRegardless()
    }

    /// 사용자가 연 창(설정·시작하기·응원하기)을 맨 앞에 보인다. 앱 활성화는 부르는 쪽이 먼저 한다.
    /// 2026-12-31 (#356): 다른 앱의 비밀번호 칸에 커서가 있으면 macOS가 활성화를 거절한다(보안 입력, 시스템 기록으로 확인).
    /// 그때 `makeKeyAndOrderFront`만 부르면 창이 그 앱 뒤에 떠 아무 일도 없는 것처럼 보였다. 창만 앞에 올리고 글자 입력은 비밀번호 칸에 둔다.
    private func showInFront(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func showSettings(tab: SettingsTab?) {
        // SwiftUI Settings scene을 selector(showSettingsWindow:)로 여는 방식이
        // macOS 26에서 동작하지 않아(메뉴 클릭 무반응), 설정도 onboarding과 동일하게
        // NSWindow + NSHostingController로 직접 띄운다.
        NSApp.activate(ignoringOtherApps: true)
        // 2026-11-07 (#177, 리뷰 app-ui-F-1): 이미 활성화된 앱에서 창을 열면 활성화 알림이 없다 — 앱 관리 탭이 최신 상태를 그리게 직접 읽는다.
        core.refreshIMEStatus()
        if let win = settingsWindow {
            showInFront(win)
            if let tab {
                NotificationCenter.default.post(name: .haneulSettingsTabRequested, object: tab)
            }
            return
        }
        let hosting = NSHostingController(rootView: SettingsView(
            core: core, initialTab: tab ?? lastSettingsTab,
            onTabChange: { [weak self] in self?.lastSettingsTab = $0 },
            onRemovalFinished: { [weak self] in self?.revealSettingsForRemovalResult() }))
        let win = NSWindow(contentViewController: hosting)
        // 2026-09-21 (#60): 제목 문구는 `SettingsView.windowTitle` 한 곳에서 정한다.
        win.title = SettingsView.windowTitle
        // 2026-11-05 (#135): 안내 창처럼 그림이 맨 위까지 올라간다. 제목은 띠 안에 적혀 있어 막대 글자는 숨긴다.
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.titleVisibility = .hidden
        win.isReleasedWhenClosed = false
        // 2026-12-30 (#330): 크기를 먼저 정하고 가운데에 둔다. 갓 만든 창은 높이가 0이라, 그대로 가운데에 두면 나타나면서 아래로 늘어난다.
        // 1470×956 화면에서는 창 아래쪽이 화면 밖으로 나가 있었다(앱을 켠 뒤 처음 열 때).
        win.setContentSize(hosting.view.fittingSize)
        // 위치만 옮기면 안 된다. 창 높이가 내용이 놓일 때 32pt 늘어 열 때마다 내려갔다(실측). 크기까지 통째로 되돌린다.
        if let settingsFrame { win.setFrame(settingsFrame, display: false) } else { win.center() }
        win.delegate = self
        settingsWindow = win
        showInFront(win)
    }

    @objc private func openSupport() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = supportWindow {
            showInFront(win)
            return
        }
        let win = SupportWindow.make()
        win.delegate = self
        supportWindow = win
        showInFront(win)
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    /// 2026-11-13 (#227, 리뷰 app-ui-F-6): 전체 제거가 도는 동안(다 지우고 종료를 기다리는 동안 포함)은 설정 창을 닫지 않는다.
    /// 결과 창(시트)이 이 창에 붙는다 — 닫힌 창에 붙은 결과는 보이지 않고, 다 지운 경우 `확인`을 누를 수 없어 앱이 끝나지 않았다.
    /// 닫기 버튼·⌘W 모두 여기를 지난다. 막을 때는 시스템 경고음만 낸다.
    /// 2026-11-15 (#252): 다 지우고 종료를 기다리는데 결과 창이 이미 없으면 막지 않고 앱을 끝낸다(안전망 — `RemovalWindowDecision.closeResponse`).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 2026-12-30 (#286, 리뷰 35): 안내를 마지막 버튼 대신 닫기 버튼·⌘W로 닫아도 입력기가 준비됐으면 끝낸 것으로 적는다.
        // 앱이 끝나며(종료·업데이트·앱을 옮기거나 지움) 닫히는 창은 `windowWillClose`만 지나고 여기는 지나지 않는다(실측). 그래서 여기서 적는다.
        if OnboardingCloseDecision.recordsCompletion(closingOnboarding: sender === onboardingWindow, imeReady: core.isIMEReady) {
            UserDefaults.standard.set(true, forKey: HaneulDefaultsKey.hasCompletedOnboarding)
            registerLoginItemIfNeeded()
        }
        guard sender === settingsWindow else { return true }
        switch RemovalWindowDecision.closeResponse(removingNow: core.operationGate.operation == .removingProduct,
                                                   finishedAwaitingExit: core.removalPendingExit,
                                                   resultSheetShowing: sender.attachedSheet != nil) {
        case .close:
            return true
        case .block:
            NSSound.beep()
            return false
        case .quitApp:
            NSApp.terminate(nil)
            return false
        }
    }

    /// 2026-12-30 (#286, 리뷰 34): 전체 제거가 도는 동안은 끝내지 않는다. 예전엔 메뉴의 종료 항목만 막혀 있어, 설정 창에서 ⌘Q를 누르면 반쯤 지워진 채 끝났다.
    /// 다 지운 뒤 스스로 끝나는 길(`removalPendingExit`)과 업데이트 뒤의 종료는 제거 중이 아니라 그대로 지나간다.
    /// 로그아웃·재시동·시스템 종료는 종료 이벤트에 까닭(`kAEQuitReason`, AERegistry.h)이 붙어 온다.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let event = NSAppleEventManager.shared().currentAppleEvent, reason = AEKeyword(kAEQuitReason)
        let endingSession = event?.eventID == AEEventID(kAEQuitApplication)
            && (event?.attributeDescriptor(forKeyword: reason) ?? event?.paramDescriptor(forKeyword: reason)) != nil
        switch RemovalWindowDecision.quitResponse(removingNow: core.isRemovalInProgress, endingSession: endingSession) {
        case .quit:
            return .terminateNow
        case .block:
            NSSound.beep()
            return .terminateCancel
        case .quitAfterRemoval:
            quitWhenRemovalEnds()
            return .terminateLater
        }
    }

    /// 제거가 끝나면 미뤄 둔 종료를 이어 간다. 답을 기다리는 동안 AppKit은 안쪽 고리를 돌므로 그 안에서도 도는 타이머로 본다.
    /// 30초가 지나도 안 끝나면 이번 종료를 취소한다 — 제거가 메인 스레드를 기다리는 중이면 이 기다림이 그 제거를 막고 있을 수 있다.
    private func quitWhenRemovalEnds() {
        let deadline = Date().addingTimeInterval(30)
        RunLoop.main.add(Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                let removing = self?.core.isRemovalInProgress ?? false
                guard !removing || Date() > deadline else { return }
                timer.invalidate()
                NSApp.reply(toApplicationShouldTerminate: !removing)
            }
        }, forMode: .common)
    }

    /// 2026-11-13 (#227, 리뷰 app-ui-F-6): 제거 결과가 나오면 설정 창을 앞에 올린다. 결과 창이 이 창에 붙는다.
    /// 다른 앱에 글을 치는 중일 수 있어 앱을 활성화하지 않고 창만 올린다(새 버전 안내창과 같은 원칙, #177).
    /// 2026-12-30 (#335): 창이 떠 있어도 올린다. 관리자 암호 창이 닫히면 macOS가 그 전에 쓰던 앱을 앞으로 가져와, 결과 창이 그 뒤에 숨었다(실측).
    private func revealSettingsForRemovalResult() {
        settingsWindow?.orderFrontRegardless()
    }

    /// 2026-12-30 (#335): 다른 앱이 앞일 때 시트가 붙으면 AppKit이 설정 창을 그 앱의 창 뒤로 도로 넣는다(실측: 위에서 올린 지 0.03초 뒤).
    /// 붙은 다음 차례에 한 번 더 올린다. 다른 시트는 이 창의 버튼을 눌러 열므로 이미 앞에 있다.
    func windowWillBeginSheet(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        DispatchQueue.main.async { window.orderFrontRegardless() }
    }

    /// 2026-11-06 (#156): 앱은 창 없이 뒤에 남으므로 닫은 창을 쥐고 있지 않는다. 닫는 도중에 놓지 않게 다음 차례로 미룬다.
    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        DispatchQueue.main.async { [weak self] in self?.releaseClosedWindow(closing) }
    }

    private func releaseClosedWindow(_ window: NSWindow) {
        // 전체 제거 중이면 결과 창이 이 창에 뜨고 앱 종료도 거기서 이어지므로 놓지 않는다.
        if window === settingsWindow, !core.isRemovingProduct {
            settingsFrame = window.frame
            settingsWindow = nil
        }
        if window === onboardingWindow { onboardingWindow = nil }
        if window === supportWindow { supportWindow = nil }
        if window === updateNoticeWindow { updateNoticeWindow = nil }
    }

    @objc private func showOnboarding() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = onboardingWindow, win.isVisible {
            showInFront(win)
            return
        }
        // (review-0712 P3-6) 온보딩 "완료"가 이 창을 실제로 닫도록 클로저를
        // 넘긴다. 수동 NSWindow라 SwiftUI dismiss()는 동작하지 않는다.
        // isReleasedWhenClosed = false라 close() 후에도 재사용할 수 있다.
        let win = OnboardingWindow.make(rootView: OnboardingView(
            core: core,
            onSettings: { [weak self] in self?.showSettings(tab: $0) },
            onSupport: { [weak self] in self?.openSupport() },
            onComplete: { [weak self] in
                self?.onboardingWindow?.close()
                self?.registerLoginItemIfNeeded()
            }))
        win.delegate = self
        onboardingWindow = win
        showInFront(win)
    }
}
