import SwiftUI

@main
struct CivoCloudManagerApp: App {
    @State private var appState = AppState()
    @State private var kubernetesVM = KubernetesViewModel()
    @Environment(\.openWindow) private var openWindow

    init() {
        StoreManager.shared.startListening()
        // Start as menu-bar-only (no Dock icon) — windows promote to .regular when opened
        // NSApp may be nil during init, so defer activation policy to first run loop cycle
        DispatchQueue.main.async {
            if DemoMode.isActive {
                // Demo mode stays a regular app from the start; the accessory detour keeps it out of the foreground.
                DemoMode.presentAsRegularApp()
            } else {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(state: appState)
                .task {
                    StoreManager.shared.startListening()
                    NotificationService.shared.requestPermission()
                }
        } label: {
            Image(systemName: appState.menuBarIcon)
                .renderingMode(.template)
                .task {
                    // Demo mode only: the menu bar label renders at launch, so it opens the captured main window.
                    if DemoMode.isActive { openWindow(id: "main") }
                }
        }
        .menuBarExtraStyle(.window)

        Window("Civo Cloud Manager Setup", id: "onboarding") {
            OnboardingView(state: appState)
                .onDisappear { hideFromDockIfNoWindows() }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Civo Cloud Manager", id: "main") {
            MainWindowView(kubernetesVM: kubernetesVM)
                .environment(appState.firewallClosures)
                .onDisappear { hideFromDockIfNoWindows() }
        }
        .defaultSize(width: 1100, height: 700)
        .defaultPosition(.center)
        .defaultLaunchBehavior(DemoMode.isActive ? .presented : .automatic)
        .commands {
            CommandGroup(replacing: .help) {
                Button("Civo Cloud Manager Help") {
                    NSApp.activate()
                    openWindow(id: "help")
                }
                .keyboardShortcut("?", modifiers: .command)
            }
        }

        WindowGroup("Container Logs", id: "pod-logs", for: PodLogWindowTarget.self) { $window in
            if let window {
                Group {
                    if StoreManager.shared.isFullAccessUnlocked {
                        K8sPodDetailView(target: window.pod, vm: kubernetesVM, window: window)
                    } else { PaywallView() }
                }
                .onDisappear { hideFromDockIfNoWindows() }
            }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 780, height: 520)

        // Restoration is disabled so a relaunch never silently starts a console session.
        WindowGroup("Console", id: "console", for: ConsoleTarget.self) { $target in
            if let target {
                InstanceConsoleView(target: target)
                    .onDisappear { hideFromDockIfNoWindows() }
            }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 1024, height: 768)
        .defaultPosition(.center)

        Window("Civo Cloud Manager Help", id: "help") {
            HelpView()
                .onDisappear { hideFromDockIfNoWindows() }
        }
        .defaultSize(width: 650, height: 700)
        .defaultPosition(.center)

        Window("Legal", id: "legal") {
            LegalView()
                .onDisappear { hideFromDockIfNoWindows() }
        }
        .defaultSize(width: 720, height: 720)
        .defaultPosition(.center)
    }

    private func hideFromDockIfNoWindows() {
        // Delay slightly to let SwiftUI finish closing the window
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let hasVisibleWindow = NSApp.windows.contains { window in
                window.isVisible && !window.className.contains("StatusBar")
                    && !window.className.contains("MenuBarExtra")
            }
            if !hasVisibleWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
