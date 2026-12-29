import BackgroundTasks
import SwiftUI

@main
struct StoreApp: App {
    @Environment(\.scenePhase) private var scene
    @StateObject private var vault = Vault()
    @StateObject private var catalog = Catalog()
    @State private var asked: Date? // the last time the versions were asked for
    @StateObject private var installer = Installer()
    @StateObject private var draft = CertificateDraft()
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = Brand.palette[0]
    private static let check = "com.pulsebt.store.check"

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(vault)
                .environmentObject(catalog)
                .environmentObject(installer)
                .environmentObject(draft)
                .environment(\.brand, Brand(hex: accent))
                .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
                .task {
                    await vault.check()
                    await catalog.lookForUpdates(notify: false)
                }
        }
        .onChange(of: scene) { phase in
            if phase == .active {
                installer.look()
                // The store can stay in memory for days, so every return asks again, but not more than once in five minutes
                if let last = asked, Date().timeIntervalSince(last) < 300 { return }
                if asked != nil { Task { await catalog.lookForUpdates(notify: false) } } // the first time is asked below, by the task of the window
                asked = Date()
            }
            if phase == .background {
                let next = BGAppRefreshTaskRequest(identifier: Self.check)
                next.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
                try? BGTaskScheduler.shared.submit(next)
            }
        }
        .backgroundTask(.appRefresh(Self.check)) { await catalog.lookForUpdates(notify: true) }
    }
}

enum Tab: String, CaseIterable {
    case apps, certificates, settings
    var title: String { self == .apps ? "Приложения" : self == .certificates ? "Сертификаты" : "Настройки" }
    var icon: String { self == .apps ? "bag" : self == .certificates ? "key" : "slider.horizontal.3" }
}

enum Panels: String, Identifiable {
    case add, versions, sources, ownFile, appID, help, store
    var id: String { rawValue }
}

struct RootView: View {
    @State private var tab = Tab.apps
    @State private var panel: Panels?
    @EnvironmentObject private var installer: Installer
    @EnvironmentObject private var vault: Vault
    @EnvironmentObject private var draft: CertificateDraft
    @Environment(\.brand) private var brand

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                switch tab {
                case .apps: AppsView(source: .pulse, panel: $panel)
                case .certificates: CertificatesView(panel: $panel)
                case .settings: SettingsView(tab: $tab, panel: $panel)
                }
            }
            .padding(.horizontal, 18).padding(.top, 72).padding(.bottom, 96)
            .frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .id(tab)
        .background(Color.paper.ignoresSafeArea())
        .foregroundColor(.ink)
        .overlay(alignment: .top) { header }
        .overlay(alignment: .bottom) { tabs }
        .sheet(item: $panel) { panel in
            switch panel {
            case .add: AddCertificateView()
            case .versions: VersionsView(source: .pulse)
            case .sources: SourcesView()
            case .ownFile: OwnFileView()
            case .appID: AppIDView()
            case .help: HelpView()
            case .store: SourceAppView(source: .store)
            }
        }
        .alert("Не получилось", isPresented: Binding(get: { installer.problem != nil && panel == nil }, set: { if !$0 { installer.problem = nil } })) {
            Button("Понятно") {}
        } message: { Text(installer.problem ?? "") }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            if url.pathExtension.lowercased() == "ipa" {
                panel = .ownFile
                installer.installFile(url, vault: vault)
            } else {
                draft.take(url)
                panel = .add
            }
        }
        .onAppear {
            #if DEBUG
            // Screenshots in the automatic build
            let settings = UserDefaults.standard
            tab = settings.string(forKey: "shotTab").flatMap(Tab.init) ?? .apps
            panel = settings.string(forKey: "shotPanel").flatMap(Panels.init)
            #endif
        }
    }

    private var header: some View {
        HStack {
            Text(tab == .apps ? "Pulse Store" : tab.title).font(.title3.weight(.semibold))
                .padding(.horizontal, 19).frame(height: 46).glass(Capsule())
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if tab != .settings {
                Button { panel = tab == .apps ? .sources : .add } label: {
                    Image(systemName: tab == .apps ? "link" : "plus").font(.system(size: 17, weight: .medium))
                        .frame(width: 46, height: 46).contentShape(Circle()).glass(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab == .apps ? "Источники" : "Добавить сертификат")
            }
        }
        .foregroundColor(.ink).padding(.horizontal, 14).padding(.top, 6)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.icon).font(.system(size: 19)).frame(height: 24)
                        Text(item.title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(minWidth: 98, minHeight: 50)
                    .foregroundColor(tab == item ? brand.text : .quiet)
                    .background { if tab == item { Capsule().fill(brand.text.opacity(0.14)) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(5).glass(Capsule()).padding(.bottom, 6)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}
