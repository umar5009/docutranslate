import SwiftUI

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var reviewPrompt = ReviewPromptService.shared
    @ObservedObject private var reminders = DocumentReminderService.shared

    var body: some View {
        TabView(selection: $appState.currentTab) {
            HomeView()
                .tabItem {
                    Label("Home", systemImage: "house.fill")
                }
                .tag(AppState.Tab.home)

            ScanView()
                .tabItem {
                    Label("Scan", systemImage: "camera.viewfinder")
                }
                .tag(AppState.Tab.scan)

            ConvertView()
                .tabItem {
                    Label("Convert", systemImage: "arrow.triangle.2.circlepath")
                }
                .tag(AppState.Tab.convert)

            TranslateView()
                .tabItem {
                    Label("Translate", systemImage: "globe")
                }
                .tag(AppState.Tab.translate)

            HistoryView()
                .tabItem {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .tag(AppState.Tab.history)

            RemindersView()
                .tabItem {
                    Label("Reminders", systemImage: "bell.fill")
                }
                .tag(AppState.Tab.reminders)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(AppState.Tab.settings)
        }
        .accentColor(.blue)
        .sheet(item: $appState.documentToPreview) { request in
            HistoryDocumentViewer(
                document: request.document,
                images: appState.images(for: request.document)
            )
            .id(request.id)
        }
        .sheet(item: $appState.pendingSave) { pending in
            ConfidentialSaveSheet(fileName: pending.document.fileName) { choice in
                Task { await appState.finishPendingSave(choice) }
            }
            .interactiveDismissDisabled()
        }
        .alert("Couldn’t lock the document", isPresented: .init(
            get: { appState.saveGateError != nil },
            set: { if !$0 { appState.saveGateError = nil } }
        )) {
            Button("OK", role: .cancel) { appState.saveGateError = nil }
        } message: {
            Text(appState.saveGateError ?? "")
        }
        .onAppear {
            let appearance = UITabBarAppearance()
            appearance.configureWithDefaultBackground()
            UITabBar.appearance().standardAppearance = appearance
            UITabBar.appearance().scrollEdgeAppearance = appearance
            AppAnalytics.screen(appState.currentTab.rawValue)
        }
        .onChange(of: appState.currentTab) { tab in
            AppAnalytics.screen(tab.rawValue)
            AppAnalytics.tap("tab_selected", ["tab": tab.rawValue])
        }
        .onReceive(NotificationCenter.default.publisher(for: .openHistoryTab)) { _ in
            appState.currentTab = .history
        }
        .onReceive(NotificationCenter.default.publisher(for: .openRemindersTab)) { _ in
            appState.currentTab = .reminders
        }
        .fullScreenCover(item: $reminders.prepared) { item in
            ReminderPreparedView(item: item)
        }
        .sheet(item: $reminders.delivery) { item in
            ReminderDeliverySheet(item: item)
        }
        .alert("Reminder", isPresented: Binding(
            get: { reminders.deliveryError != nil },
            set: { if !$0 { reminders.deliveryError = nil } }
        )) {
            Button("OK", role: .cancel) { reminders.deliveryError = nil }
        } message: {
            Text(reminders.deliveryError ?? "")
        }
        .alert("Enjoying DocuTranslate?", isPresented: $reviewPrompt.showAlert) {
            Button("Rate App") {
                AppAnalytics.tap("review_rate_app")
                reviewPrompt.rateNow()
            }
            Button("Not Now", role: .cancel) {
                AppAnalytics.tap("review_not_now")
                reviewPrompt.dismiss()
            }
        } message: {
            Text("If signing, stamping, and processing documents is working well, a quick App Store review would help others find the app.")
        }
    }
}
