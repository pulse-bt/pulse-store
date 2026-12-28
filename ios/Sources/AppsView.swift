import SwiftUI

struct AppIcon: View {
    let source: Source
    var size: CGFloat = 104
    @Environment(\.brand) private var brand
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.23, style: .continuous).fill(brand.fill)
            .frame(width: size, height: size)
            .overlay {
                if source.isPulse || source.isStore {
                    Image(source.isPulse ? "Pulse" : "Store").resizable().clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
                } else {
                    Text(source.title.prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .semibold)).foregroundColor(.white)
                }
            }
            .accessibilityHidden(true)
    }
}

/// One app: Pulse on the main screen, apps from added sources in a sheet
struct AppsView: View {
    let source: Source
    @Binding var panel: Panels?
    @EnvironmentObject private var vault: Vault
    @EnvironmentObject private var catalog: Catalog
    @EnvironmentObject private var installer: Installer
    @Environment(\.openURL) private var openURL
    @State private var allNotes = false
    @State private var warnTeam = false
    @State private var askBeta = false
    @State private var wanted: Release?
    @AppStorage("betas") private var betas = false

    private var beta: Release? { betas ? catalog.beta(source) : nil }
    private var release: Release? { catalog.latest(source) }
    private var installed: String? { installer.installedVersion(source) }

    var body: some View {
        certificateNotice
        if source.isPulse, let new = catalog.latest(.store), Release.isNewer(new.version, than: Catalog.storeVersion ?? "0") {
            Panel {
                Button { panel = .store } label: { Row(icon: "arrow.down.circle", title: "Вышел Pulse Store \(new.version)", note: "Обновить стор") { Next() } }
            }.buttonStyle(.plain)
        }
        VStack(spacing: 5) {
            AppIcon(source: source).padding(.bottom, 10)
            Text(source.title).font(.title.weight(.bold))
            Text(source.isPulse ? "Мессенджер для своих" : source.isStore ? "Этот стор" : source.repo).foregroundColor(.quiet)
            Text(versionLine).font(.subheadline).foregroundColor(.quiet)
        }
        .multilineTextAlignment(.center)
        VStack(spacing: 10) { button }
            .alert("Чаты пропадут", isPresented: $warnTeam) {
                Button("Всё равно", role: .destructive) { start() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Этот сертификат от другой команды разработчика. iPhone не обновит \(source.title), пока ты не удалишь старую версию вместе с данными.")
            }
        if let beta { betaCard(beta) }
        if let release, !release.notes.isEmpty { notes(release) }
        if source.isPulse {
            Panel(title: "Ещё") {
                let older = catalog.older(source).count
                if older > 0 {
                    Button { panel = .versions } label: { Row(icon: "clock.arrow.circlepath", title: "Прошлые версии") { Next(value: "\(older)") } }
                }
                Button { panel = .ownFile } label: { Row(icon: "doc", title: "Свой IPA", note: "Подписать файл с телефона") { Next() } }
                Button { panel = .sources } label: { Row(icon: "link", title: "Источники", note: "Откуда берутся приложения") { Next(value: "\(catalog.sources.count)") } }
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var certificateNotice: some View {
        switch vault.active?.state {
        case nil: Notice(title: "Нужен сертификат", text: "Без него iPhone не разрешит установку. Добавить нужно один раз.", color: .caution)
        case .revoked: Notice(title: "Сертификат отозван", text: "Приложения с ним могут перестать открываться. Чаты сохранятся, только если новый сертификат от той же команды.", color: .danger)
        case .expired: Notice(title: "Сертификат закончился", text: "Приложения с ним больше не открываются. Добавь новый.", color: .danger)
        case .soon: Notice(title: "Дней до конца сертификата: \(max(0, vault.active?.daysLeft ?? 0))", text: "Замени его заранее, чтобы приложения не перестали открываться.", color: .caution)
        case .works: EmptyView()
        }
    }

    private var versionLine: String {
        guard let release else { return catalog.failed.contains(source.id) ? "Не получилось узнать версию" : "Узнаём версию…" }
        guard let installed else { return "Версия \(release.version), \(release.sizeText)" }
        let have = Release.title(installed)
        if Release.isNewer(release.version, than: installed) { return "Стоит \(have). Вышла \(release.version)" }
        return installed == release.version ? "Стоит последняя версия, \(have)" : "Стоит \(have)"
    }

    @ViewBuilder private var button: some View {
        if installer.target == source.id, !installer.installingBeta, let phase = installer.phase {
            InstallProgress(phase: phase)
            if source.isStore { Text("В конце Pulse Store закроется сам. Потом открой его снова.").font(.footnote).foregroundColor(.quiet).multilineTextAlignment(.center) }
        } else if vault.active?.usable != true {
            BigButton(title: vault.active == nil ? "Добавить сертификат" : "Заменить сертификат") { panel = .add }
        } else if let release {
            if let installed, !Release.isNewer(release.version, than: installed) {
                if source.isPulse {
                    BigButton(title: "Открыть", soft: true) { openURL(URL(string: Signer.pulseScheme + "://")!) }
                }
                if installed == release.version { BigButton(title: "Установить ещё раз", soft: true) { tap(release) } }
            } else {
                BigButton(title: installed == nil ? "Установить" : "Обновить до \(release.version)") { tap(release) }
            }
        } else {
            BigButton(title: catalog.failed.contains(source.id) ? "Попробовать ещё раз" : "Загружаем…") {
                Task { try? await catalog.load(source) }
            }.disabled(!catalog.failed.contains(source.id))
        }
    }

    private func betaCard(_ beta: Release) -> some View {
        let parts = beta.parts
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("\(source.title) \(Release.core(beta.version))").font(.title3.weight(.semibold))
                Text(beta.title.components(separatedBy: ", ").last?.capitalized ?? "Бета").font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4).background(Color.caution.opacity(0.22), in: Capsule())
                Spacer(minLength: 0)
            }
            if !parts.news.isEmpty { points("Что нового", parts.news) }
            points("Ещё не проверено", parts.untested.isEmpty ? ["Автор не написал, что именно"] : parts.untested)
            if installer.target == source.id, installer.installingBeta, let phase = installer.phase {
                InstallProgress(phase: phase)
            } else if installed == beta.version {
                Text("Эта бета сейчас стоит на телефоне").font(.subheadline).foregroundColor(.quiet)
            } else {
                BigButton(title: "Попробовать бету", soft: true) { askBeta = true }
                    .disabled(vault.active?.usable != true || installer.phase != nil)
            }
        }
        .padding(18)
        .background(Color.caution.opacity(0.1), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .sheet(isPresented: $askBeta) {
            Sheet(title: "Поставить бету?", note: "\(source.title) \(beta.title) собран, но прошёл не все проверки. Что-то может работать не так.") {
                Panel {
                    Row(icon: "arrow.triangle.2.circlepath", title: "Встанет поверх обычной версии", note: "Данные на телефоне сохранятся")
                    Row(icon: "trash", title: "Назад просто так не вернуться", note: "Придётся удалить \(source.title) вместе с данными на телефоне")
                }
                BigButton(title: "Поставить бету") { askBeta = false; tap(beta) }
                BigButton(title: "Не надо", soft: true) { askBeta = false }
            }
        }
    }

    private func points(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.quiet).accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.prefix(12).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").accessibilityHidden(true)
                    Text(line.trimmingCharacters(in: CharacterSet(charactersIn: "-*# ")))
                }
            }
        }
    }

    private func tap(_ release: Release) {
        wanted = release
        if let certificate = vault.active, installer.teamChanged(source, certificate) { warnTeam = true } else { start() }
    }
    private func start() {
        if let release = wanted { installer.install(source, release, catalog: catalog, vault: vault) }
    }

    private func notes(_ release: Release) -> some View {
        let lines = release.notes.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Что нового в \(release.version)").font(.subheadline.weight(.semibold)).foregroundColor(.quiet).accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.prefix(allNotes ? 200 : 5).enumerated()), id: \.offset) { _, line in
                let bullet = line.hasPrefix("- ") || line.hasPrefix("* ")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if bullet { Text("•").accessibilityHidden(true) }
                    Text((try? AttributedString(markdown: bullet ? String(line.dropFirst(2)) : line.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))) ?? AttributedString(line))
                }
            }
            if lines.count > 5 {
                Button(allNotes ? "Свернуть" : "Показать всё") { allNotes.toggle() }.frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }
}

struct InstallProgress: View {
    let phase: Installer.Phase
    @EnvironmentObject private var installer: Installer
    var body: some View {
        switch phase {
        case .working(let text, let value):
            BigButton(title: text, progress: value) {}
            BigButton(title: "Отмена", soft: true) { installer.cancel() }
        case .asking:
            BigButton(title: "Спросить ещё раз") { installer.askAgain() }
            BigButton(title: "Отмена", soft: true) { installer.cancel() }
            Text("Нажми «Установить» в вопросе от iPhone и не закрывай Pulse Store, пока не закончится.").font(.footnote).foregroundColor(.quiet).multilineTextAlignment(.center)
        case .finishing:
            BigButton(title: "iPhone заканчивает установку…", progress: 1) {}
            Text("Значок появится на экране «Домой».").font(.footnote).foregroundColor(.quiet)
        }
    }
}

struct VersionsView: View {
    let source: Source
    @EnvironmentObject private var catalog: Catalog
    @EnvironmentObject private var installer: Installer
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    @Environment(\.brand) private var brand
    var body: some View {
        Sheet(title: "Прошлые версии", note: "Чтобы вернуться назад, Pulse сначала придётся удалить, и чаты на телефоне пропадут.") {
            Panel {
                ForEach(catalog.older(source)) { release in
                    Button {
                        installer.install(source, release, catalog: catalog, vault: vault)
                        dismiss()
                    } label: {
                        Row(icon: "tag", title: "\(source.title) \(release.title)", note: release.beta ? "Не проверена до конца, " + release.sizeText : release.sizeText) { Text("Установить").foregroundColor(brand.text) }
                    }.disabled(vault.active?.usable != true || installer.phase != nil)
                }
            }.buttonStyle(.plain)
            if vault.active?.usable != true { Text("Сначала добавь рабочий сертификат.").font(.subheadline).foregroundColor(.quiet) }
            BigButton(title: "Закрыть", soft: true) { dismiss() }
        }
    }
}

struct SourcesView: View {
    @EnvironmentObject private var catalog: Catalog
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var opened: Source?

    var body: some View {
        Sheet(title: "Источники", note: "Чужой источник может раздавать что угодно. Добавляй только те, которым доверяешь.") {
            Panel {
                ForEach(catalog.sources) { source in
                    if source.isPulse {
                        Row(icon: "checkmark.seal", title: "Pulse", note: "Официальный")
                    } else {
                        HStack(spacing: 0) {
                            Button { opened = source } label: { Row(icon: "link", title: source.title, note: source.repo) { Next(value: catalog.latest(source)?.version ?? "") } }
                            Button { catalog.remove(source) } label: { Image(systemName: "trash").foregroundColor(.danger).frame(width: 48, height: 48) }
                                .accessibilityLabel("Удалить \(source.title)")
                        }
                    }
                }
            }.buttonStyle(.plain)
            TextField("github.com/автор/приложение", text: $link)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .padding(.horizontal, 18).frame(minHeight: 56)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if let problem { Text(problem).font(.subheadline).foregroundColor(.danger) }
            BigButton(title: busy ? "Проверяем…" : "Добавить по ссылке") {
                busy = true; problem = nil
                Task {
                    do { try await catalog.add(link); link = "" } catch { problem = error.localizedDescription }
                    busy = false
                }
            }.disabled(link.isEmpty || busy)
            BigButton(title: "Закрыть", soft: true) { dismiss() }
        }
        .sheet(item: $opened) { SourceAppView(source: $0) }
    }
}

struct SourceAppView: View {
    let source: Source
    @EnvironmentObject private var installer: Installer
    @State private var panel: Panels?
    var body: some View {
        Sheet(title: "Приложение") {
            VStack(spacing: 24) { AppsView(source: source, panel: $panel) }
            if let problem = installer.problem { Text(problem).font(.subheadline).foregroundColor(.danger) }
        }
        .sheet(item: $panel) { _ in AddCertificateView() }
    }
}

struct OwnFileView: View {
    @EnvironmentObject private var installer: Installer
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    var body: some View {
        Sheet(title: "Свой IPA", note: "Pulse Store подпишет файл твоим сертификатом. Виджеты и приложение для часов не ставятся: им нужны отдельные разрешения.") {
            if installer.target == "file", let phase = installer.phase {
                VStack(spacing: 10) { InstallProgress(phase: phase) }
            } else {
                BigButton(title: "Выбрать файл .ipa") { picking = true }
                    .disabled(vault.active?.usable != true || installer.phase != nil)
                if vault.active?.usable != true { Text("Сначала добавь рабочий сертификат.").font(.subheadline).foregroundColor(.quiet) }
            }
            if let problem = installer.problem { Text(problem).font(.subheadline).foregroundColor(.danger) }
            BigButton(title: "Закрыть", soft: true) { dismiss() }
        }
        .sheet(isPresented: $picking) { FilePicker { installer.installFile($0, vault: vault) }.ignoresSafeArea() }
    }
}
