import SwiftUI

@main
struct PulseApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var mesh = MeshManager()
    @StateObject private var updater = UpdateChecker()
    @StateObject private var auth = AuthManager()
    @AppStorage("pulse_theme") private var theme = "system"

    var body: some Scene {
        WindowGroup {
            Group {
                if auth.isAuthenticated || auth.isOfflineGuest {
                    RootView()
                } else {
                    AuthView()
                }
            }
            .environmentObject(mesh)
            .environmentObject(updater)
            .environmentObject(auth)
            .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
            .onAppear {
                updater.checkSilently()
                PushManager.shared.onWake = { mesh.onlineRelay.reconnectIfNeeded() }
                mesh.onlineRelay.onSessionEnded = {
                    mesh.signOut()
                    auth.logout()
                    auth.statusMessage = "Сессия закончилась, войди снова"
                }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    mesh.onlineRelay.reconnectIfNeeded()
                    PushManager.clearPlaceholders()
                    if let chat = mesh.activeChatId { mesh.markRead(chat) }
                } else if phase == .background {
                    mesh.saveHistory(now: true)
                }
            }
            .alert(
                "Доступно обновление \(updater.availableVersion ?? "")",
                isPresented: Binding(
                    get: { updater.availableVersion != nil },
                    set: { if !$0 { updater.availableVersion = nil } }
                )
            ) {
                if let url = updater.releaseURL {
                    Button("Скачать") {
                        UIApplication.shared.open(url)
                    }
                }
                Button("Позже", role: .cancel) {}
            } message: {
                Text("Вышла новая версия Pulse на GitHub Releases.")
            }
        }
    }
}
