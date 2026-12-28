import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Binding var tab: Tab
    @Binding var panel: Panels?
    @EnvironmentObject private var vault: Vault
    @EnvironmentObject private var catalog: Catalog
    @EnvironmentObject private var installer: Installer
    @AppStorage("autoDownload") private var autoDownload = true
    @AppStorage("wifiOnly") private var wifiOnly = true
    @AppStorage("notify") private var notify = false
    @AppStorage("keepSigned") private var keepSigned = false
    @AppStorage("betas") private var betas = false
    @AppStorage("pulseID") private var pulseID = Signer.pulseID
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = Brand.palette[0]
    @State private var size = Folder.size()
    @State private var denied = false
    private let themes = [("system", "Как в iPhone"), ("light", "Светлая"), ("dark", "Тёмная")]

    private var storeState: String {
        let have = Catalog.storeVersion ?? ""
        guard let new = catalog.latest(.store), Release.isNewer(new.version, than: have) else { return Release.title(have) }
        return "Вышла \(new.version)"
    }

    var body: some View {
        Panel(title: "Обновления") {
            Button { panel = .store } label: { Row(icon: "bag", title: "Обновить Pulse Store") { Next(value: storeState) } }.buttonStyle(.plain)
            SwitchRow(icon: "arrow.down.circle", title: "Скачивать заранее", note: "Останется только подтвердить установку", isOn: $autoDownload)
            SwitchRow(icon: "wifi", title: "Только по Wi-Fi", note: "Для скачивания заранее", isOn: $wifiOnly).disabled(!autoDownload)
            SwitchRow(icon: "bell", title: "Сообщать о новых версиях", note: denied ? "Разреши уведомления в настройках iPhone" : "iPhone сам решает, когда проверять", isOn: $notify)
        }
        .onChange(of: notify) { on in
            guard on else { return }
            Task {
                let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                denied = !ok
                if !ok { notify = false }
            }
        }
        Panel(title: "Для смелых") {
            SwitchRow(icon: "testtube.2", title: "Бета-версии", note: "Новое раньше всех, но проверено не до конца", isOn: $betas)
        }
        Text("Беты сами не скачиваются и не ставятся, уведомлений о них нет.").font(.footnote).foregroundColor(.quiet).padding(.horizontal, 6)
        Panel(title: "Подпись") {
            Button { tab = .certificates } label: { Row(icon: "key", title: "Сертификат") { Next(value: vault.active?.state.title ?? "Нет") } }
            Button { panel = .appID } label: { Row(icon: "tag", title: "ID приложения", note: pulseID) { Next() } }
            SwitchRow(icon: "shippingbox", title: "Хранить подписанные IPA", note: "Поставить снова можно без скачивания", isOn: $keepSigned)
        }.buttonStyle(.plain)
        Panel(title: "Вид") {
            Menu {
                Picker("Тема", selection: $theme) { ForEach(themes, id: \.0) { Text($0.1).tag($0.0) } }
            } label: { Row(icon: "moon", title: "Тема") { Next(value: themes.first { $0.0 == theme }?.1 ?? "") } }
            VStack(alignment: .leading, spacing: 4) {
                Text("Цвет стора")
                HStack(spacing: 0) {
                    ForEach(Array(Brand.palette.enumerated()), id: \.offset) { index, hex in
                        Button { accent = hex } label: {
                            Circle().fill(Brand(hex: hex).fill).frame(width: 32, height: 32)
                                .padding(4).overlay { if accent == hex { Circle().stroke(Color.ink, lineWidth: 2) } }
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .accessibilityLabel(["Синий", "Малиновый", "Зелёный", "Фиолетовый", "Рыжий", "Голубой"][index])
                        .accessibilityAddTraits(accent == hex ? .isSelected : [])
                    }
                }
            }.padding(.horizontal, 18).padding(.vertical, 8)
        }.buttonStyle(.plain)
        Panel(title: "Память и помощь") {
            Button { Folder.clear(); size = Folder.size() } label: {
                Row(icon: "trash", title: "Очистить загрузки") { Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).font(.subheadline).foregroundColor(.quiet) }
            }.disabled(installer.phase != nil)
            Button { panel = .sources } label: { Row(icon: "link", title: "Источники") { Next(value: "\(catalog.sources.count)") } }
            Button { panel = .help } label: { Row(icon: "questionmark.circle", title: "Если Pulse не открывается") { Next() } }
        }.buttonStyle(.plain)
        VStack(spacing: 4) {
            Text("Pulse Store \(Release.title(Catalog.storeVersion ?? ""))")
            Text("Подпись: zsign (MIT) и OpenSSL (Apache 2.0)")
        }.font(.footnote).foregroundColor(.quiet)
    }
}

struct AppIDView: View {
    @AppStorage("pulseID") private var pulseID = Signer.pulseID
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    private var valid: Bool { text.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil && text != Bundle.main.bundleIdentifier }
    var body: some View {
        Sheet(title: "ID приложения", note: "Если его поменять, iPhone поставит второй Pulse рядом, без старых чатов.") {
            TextField(Signer.pulseID, text: $text)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                .padding(.horizontal, 18).frame(minHeight: 56)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if !valid { Text("Нужен вид com.имя.pulse латиницей, и не такой, как у самого стора.").font(.subheadline).foregroundColor(.quiet) }
            BigButton(title: "Сохранить") { pulseID = text; dismiss() }.disabled(!valid)
            BigButton(title: "Вернуть обычный", soft: true) { pulseID = Signer.pulseID; dismiss() }
        }.onAppear { text = pulseID }
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Sheet(title: "Сертификат и установка") {
            Panel {
                Row(icon: "key", title: "Где взять сертификат", note: "Из своего аккаунта разработчика Apple. В нём должен быть записан именно твой iPhone.")
                Row(icon: "questionmark.circle", title: "Pulse не открывается", note: "Проверь сертификат: он мог закончиться или его отозвали.")
                Row(icon: "bubble.left.and.bubble.right", title: "Как не потерять чаты", note: "Не удаляй Pulse, ставь новую версию поверх с тем же ID и сертификатом той же команды.")
                Row(icon: "xmark.icloud", title: "Установка не идёт", note: "Держи Pulse Store открытым и проверь интернет: iPhone сверяет сертификат с Apple.")
            }
            BigButton(title: "Понятно", soft: true) { dismiss() }
        }
    }
}
