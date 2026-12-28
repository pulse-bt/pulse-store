import SwiftUI

struct CertificatesView: View {
    @Binding var panel: Panels?
    @EnvironmentObject private var vault: Vault
    @AppStorage("faceID") private var faceID = true
    @State private var message: String?
    @State private var deleting = false
    @Environment(\.brand) private var brand

    var body: some View {
        if let current = vault.active {
            Notice(title: current.state.title, text: detail(current), color: current.usable ? (current.state == .soon ? .caution : .fine) : .danger)
            Panel {
                ForEach(vault.all) { item in
                    Button { vault.choose(item) } label: {
                        Row(icon: "key", title: item.name, note: item.id == current.id ? "Используется" : item.state.title) {
                            if item.id == current.id { Image(systemName: "checkmark").accessibilityLabel("Выбран") }
                        }
                    }
                }
                Row(icon: "iphone", title: "Этот iPhone", note: current.coversThisPhone == nil ? "Точно станет ясно при установке" : nil) {
                    Text(current.coversThisPhone == nil ? "" : "Подходит").font(.subheadline).foregroundColor(.quiet)
                }
                Row(icon: "square.grid.2x2", title: "Приложения", note: current.oneID ? "ID в сертификате: \(current.appID)" : nil) {
                    Text("Любые").font(.subheadline).foregroundColor(.quiet)
                }
                Row(icon: "bell", title: "Уведомления push", note: current.push ? nil : "Сертификат их не поддерживает") {
                    Text(current.push ? "Есть" : "Нет").font(.subheadline).foregroundColor(.quiet)
                }
                Button { Task { message = await vault.check() } } label: {
                    Row(icon: "arrow.triangle.2.circlepath", title: vault.checking ? "Спрашиваем Apple…" : "Проверить сейчас", note: message ?? "Не отозван ли")
                }.disabled(vault.checking)
            }.buttonStyle(.plain)
            if current.oneID {
                Text("В сертификате один ID, поэтому у всех приложений с ним общее хранилище ключей и паролей. Ставь только те, которым доверяешь.")
                    .font(.footnote).foregroundColor(.quiet).padding(.horizontal, 8)
            }
            BigButton(title: current.state == .works ? "Добавить ещё один" : "Заменить сертификат", soft: current.state == .works) { panel = .add }
            VStack(spacing: 12) {
                Panel(title: "Безопасность") {
                    SwitchRow(icon: "faceid", title: "Face ID перед подписью", isOn: $faceID)
                    Button { deleting = true } label: { Row(icon: "trash", title: "Удалить с телефона", red: true) }.buttonStyle(.plain)
                }
                Text("Сертификат хранится только на этом iPhone и не отправляется на сервер. Пароль от .p12 не сохраняется.")
                    .font(.footnote).foregroundColor(.quiet).padding(.horizontal, 8)
            }
            .alert("Удалить сертификат?", isPresented: $deleting) {
                Button("Удалить", role: .destructive) { do { try vault.remove(current) } catch { message = error.localizedDescription } }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Установленные приложения продолжат работать, но обновить их не получится.") }
        } else {
            VStack(spacing: 10) {
                Text("Сертификата пока нет").font(.title2.weight(.bold))
                Text("Понадобятся файл .p12, пароль от него и файл .mobileprovision").foregroundColor(.quiet).padding(.bottom, 12)
                BigButton(title: "Добавить сертификат") { panel = .add }
                Button("Где его взять?") { panel = .help }.foregroundColor(brand.text).frame(minHeight: 44)
            }
            .multilineTextAlignment(.center).padding(.top, 70)
        }
    }

    private func detail(_ c: Certificate) -> String {
        if c.state == .revoked { return "Apple его отозвала" }
        return (c.state == .expired ? "Закончился " : "До ") + c.expires.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "ru_RU")))
    }
}

extension Certificate.State {
    var title: String {
        switch self {
        case .works: return "Работает"
        case .soon: return "Скоро закончится"
        case .expired: return "Закончился"
        case .revoked: return "Не работает"
        }
    }
}

struct AddCertificateView: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var draft: CertificateDraft
    @State private var password = ""
    @State private var picking = false
    @State private var busy = false

    var body: some View {
        Sheet(title: "Новый сертификат", note: "Оба файла обычно присылают вместе. Если пришёл архив, сначала открой его в «Файлах».") {
            file("Выбрать файл .p12", draft.p12?.name) { picking = true }
            file("Выбрать .mobileprovision", draft.profile?.name) { picking = true }
            SecureField("Пароль от .p12", text: $password)
                .textContentType(.oneTimeCode)
                .padding(.horizontal, 18).frame(minHeight: 56)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if let problem = draft.problem { Text(problem).font(.subheadline).foregroundColor(.danger) }
            BigButton(title: busy ? "Проверяем…" : "Проверить и сохранить", action: save).disabled(draft.p12 == nil || draft.profile == nil || busy)
            Text("Если файл не выбирается, открой его в «Файлах», нажми «Поделиться» и выбери Pulse Store.").font(.footnote).foregroundColor(.quiet)
            BigButton(title: "Отмена", soft: true) { draft.clear(); dismiss() }
        }
        .sheet(isPresented: $picking) { FilePicker { draft.take($0) }.ignoresSafeArea() }
    }

    private func file(_ title: String, _ name: String?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: name == nil ? "doc" : "checkmark").foregroundColor(name == nil ? .ink : .fine).frame(width: 24)
                Text(name ?? title).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            .padding(.horizontal, 18).frame(minHeight: 56)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.buttonStyle(.plain)
    }

    private func save() {
        guard let p12 = draft.p12, let profile = draft.profile else { return }
        let secret = password
        busy = true; draft.problem = nil
        Task {
            do {
                let certificate = try await Task.detached { try Certificate.open(p12: p12.data, password: secret, profile: profile.data) }.value
                if await certificate.askRevoked() == true { throw Problem("Apple уже отозвала этот сертификат") }
                try vault.add(certificate)
                password = ""
                draft.clear()
                dismiss()
            } catch { draft.problem = error.localizedDescription }
            busy = false
        }
    }
}
