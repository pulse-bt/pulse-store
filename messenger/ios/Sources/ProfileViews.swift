import SwiftUI
import PhotosUI

// MARK: - Another person

struct PersonView: View {
    @EnvironmentObject var mesh: MeshManager
    @Environment(\.dismiss) private var dismiss
    let username: String
    var onSearch: (() -> Void)? = nil
    let onMessage: () -> Void
    @State private var copied = false
    @State private var confirmClear = false

    var body: some View {
        let profile = mesh.profiles[username]
        let tone = mesh.tone(username)
        let muted = mesh.isMuted(username), blocked = mesh.isBlocked(username)
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 6) {
                    Avatar(name: profile?.display_name ?? username, tone: tone, photo: profile?.avatarImageData, size: 128).padding(.bottom, 8)
                    HStack(spacing: 6) {
                        Text(profile?.display_name ?? "@\(username)").font(.title.weight(.semibold)).foregroundColor(.ink)
                        if profile?.verified == true { Image(systemName: "checkmark.seal.fill").foregroundColor(.brand).accessibilityLabel("Подтверждён") }
                    }
                    Text(profile?.statusText ?? "").foregroundColor(.quiet)
                }
                HStack(spacing: 10) {
                    action("Написать", "bubble.left", tone, onMessage)
                    action(muted ? "Со звуком" : "Без звука", muted ? "bell" : "bell.slash", tone) { mesh.setMuted(!muted, username) }
                    if let onSearch = onSearch { action("Поиск", "magnifyingglass", tone, onSearch) }
                }
                CardGroup {
                    Button {
                        UIPasteboard.general.string = "@\(username)"
                        copied = true
                    } label: { field(copied ? "Скопировано" : "Имя пользователя", "@\(username)", tone.text) }
                    if let bio = profile?.bio, !bio.isEmpty { field("О себе", bio, .ink) }
                    if let extra = profile?.extra_usernames, !extra.isEmpty {
                        field("Другие имена", extra.map { "@\($0)" }.joined(separator: ", "), .ink)
                    }
                }
                CardGroup {
                    if mesh.messagesByChat[MeshManager.onlinePrefix + username]?.isEmpty == false {
                        Button { confirmClear = true } label: { CardRow(title: "Очистить переписку", icon: "eraser", color: .danger) }
                    }
                    Button { mesh.setBlocked(!blocked, username) } label: {
                        CardRow(title: blocked ? "Разблокировать" : "Заблокировать", icon: "hand.raised", color: blocked ? .ink : .danger)
                    }
                }
                if let code = mesh.crypto.fingerprint(for: username) {
                    Text("Код шифрования: \(code)\nСравните его с кодом на телефоне собеседника. Если совпадает, переписку читаете только вы двое.")
                        .font(.footnote).foregroundColor(.quiet).multilineTextAlignment(.center)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18).padding(.top, 64).padding(.bottom, 32)
        }
        .background { Color.paper.overlay(tone.fill.opacity(0.05)).ignoresSafeArea() }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: { GlassIcon(system: "xmark") }.buttonStyle(.plain).padding(14).accessibilityLabel("Закрыть")
        }
        .onAppear { mesh.withPeer(username, refresh: true) { _ in } }
        .confirmationDialog("Очистить переписку на этом телефоне?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { mesh.clearChat(chatId: MeshManager.onlinePrefix + username) }
        }
    }

    private func action(_ title: String, _ icon: String, _ tone: PersonTone, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.footnote.weight(.medium))
            }
            .foregroundColor(tone.text).frame(maxWidth: .infinity).frame(height: 68)
            .background(tone.wash, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func field(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote).foregroundColor(.quiet)
            Text(value).foregroundColor(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 10).contentShape(Rectangle())
    }
}

struct CardGroup<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }.padding(.vertical, 6)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct CardRow: View {
    let title: String
    let icon: String
    var color: Color = .ink
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).frame(width: 24)
            Text(title)
            Spacer()
        }
        .foregroundColor(color).padding(.horizontal, 18).frame(minHeight: 48).contentShape(Rectangle())
    }
}

// MARK: - Me

struct MyProfileView: View {
    @EnvironmentObject var mesh: MeshManager
    @EnvironmentObject var auth: AuthManager
    @AppStorage("pulse_theme") private var theme = "system"
    @State private var editing = false
    @State private var confirmExit = false
    @State private var confirmRestore = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 6) {
                    Avatar(name: mesh.myName, tone: mesh.myTone, photo: mesh.myAvatarPhotoData, size: 112).padding(.bottom, 8)
                    Text(mesh.myName).font(.title.weight(.semibold)).foregroundColor(.ink)
                    if !mesh.myUsername.isEmpty { Text("@\(mesh.myUsername)").foregroundColor(.quiet) }
                    if !mesh.myBio.isEmpty { Text(mesh.myBio).foregroundColor(.ink).multilineTextAlignment(.center) }
                }
                if auth.isAuthenticated {
                    CardGroup { Button { editing = true } label: { CardRow(title: "Изменить профиль и цвет", icon: "paintpalette") } }
                }
                if auth.isAuthenticated && !mesh.extraUsernames.isEmpty { ExtraNames(names: mesh.extraUsernames) }
                CardGroup {
                    HStack(spacing: 14) {
                        Image(systemName: "circle.lefthalf.filled").frame(width: 24)
                        Text("Тема")
                        Spacer()
                        Picker("Тема", selection: $theme) {
                            Text("Системная").tag("system")
                            Text("Светлая").tag("light")
                            Text("Тёмная").tag("dark")
                        }
                        .tint(.brand)
                    }
                    .foregroundColor(.ink).padding(.leading, 18).padding(.trailing, 6).frame(minHeight: 48)
                    toggle("Звук уведомлений", "bell", $mesh.soundEnabled)
                    toggle("Вибрация", "iphone.radiowaves.left.and.right", $mesh.hapticsEnabled)
                }
                if auth.isAuthenticated {
                    CardGroup {
                        Button { mesh.exportHistoryData().map { auth.uploadEncryptedBackup(historyData: $0) } } label: {
                            CardRow(title: "Сохранить копию чатов", icon: "icloud.and.arrow.up")
                        }
                        Button { confirmRestore = true } label: { CardRow(title: "Восстановить чаты", icon: "icloud.and.arrow.down") }
                    }
                    if !auth.statusMessage.isEmpty { Text(auth.statusMessage).font(.footnote).foregroundColor(.quiet) }
                }
                CardGroup {
                    Button { confirmExit = true } label: {
                        CardRow(title: auth.isAuthenticated ? "Выйти" : "Войти в аккаунт", icon: "rectangle.portrait.and.arrow.right", color: auth.isAuthenticated ? .danger : .ink)
                    }
                }
                Text("Pulse \((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "")").font(.footnote).foregroundColor(.quiet)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18).padding(.top, 28).padding(.bottom, 100)
        }
        .background(Color.paper.ignoresSafeArea())
        .onAppear(perform: mesh.loadExtraNames)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $editing) { EditProfileSheet() }
        .confirmationDialog(auth.isAuthenticated ? "Выйти из аккаунта? Чаты останутся на телефоне и откроются, когда ты войдёшь снова." : "Перейти ко входу?", isPresented: $confirmExit, titleVisibility: .visible) {
            Button(auth.isAuthenticated ? "Выйти" : "Продолжить", role: auth.isAuthenticated ? .destructive : nil) {
                mesh.signOut()
                auth.logout()
            }
        }
        .confirmationDialog("Чаты на телефоне заменятся сохранённой копией.", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Восстановить", role: .destructive) { auth.restoreEncryptedBackup { mesh.importHistoryData($0) } }
        }
    }

    private func toggle(_ title: String, _ icon: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) { HStack(spacing: 14) { Image(systemName: icon).frame(width: 24); Text(title) } }
            .tint(Color.brandFill).foregroundColor(.ink).padding(.horizontal, 18).frame(minHeight: 48)
    }
}

/// Only for accounts that own more than one name. A tap copies.
private struct ExtraNames: View {
    let names: [String]
    @State private var open = false
    @State private var copied: String?

    var body: some View {
        CardGroup {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: 14) {
                    Image(systemName: "at").frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Дополнительные юзы")
                        Text("\(names.count) шт. По каждому тебя могут найти").font(.footnote).foregroundColor(.quiet)
                    }
                    Spacer()
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundColor(.quiet).rotationEffect(.degrees(open ? 180 : 0))
                }
                .foregroundColor(.ink).padding(.horizontal, 18).padding(.vertical, 8).frame(minHeight: 48).contentShape(Rectangle())
            }
            if open {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(names, id: \.self) { name in
                        Button {
                            UIPasteboard.general.string = "@\(name)"
                            copied = name
                        } label: {
                            Text(copied == name ? "Скопировано" : "@\(name)").font(.system(size: 15, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundColor(.brand).frame(maxWidth: .infinity).frame(height: 44)
                                .background(Color.brand.opacity(0.12), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
    }
}

struct EditProfileSheet: View {
    @EnvironmentObject var mesh: MeshManager
    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var username = ""
    @State private var bio = ""
    @State private var color = ""
    @State private var photo: Data?
    @State private var picked: PhotosPickerItem?
    @State private var saving = false
    @State private var error: String?

    private var clean: String { OnlineRelayManager.clean(username) }
    private var valid: Bool { clean.range(of: "^[a-z0-9_]{4,24}$", options: .regularExpression) != nil && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    PhotosPicker(selection: $picked, matching: .images) {
                        VStack(spacing: 8) {
                            Avatar(name: name, tone: PersonTone(username: clean, custom: color), photo: photo, size: 104)
                            Text("Выбрать фото").foregroundColor(.brand)
                        }
                    }
                    Group {
                        TextField("Имя", text: $name)
                        TextField("@username", text: $username).autocorrectionDisabled().textInputAutocapitalization(.never)
                        TextField("О себе", text: $bio, axis: .vertical).lineLimit(1...4)
                    }
                    .modifier(FieldStyle())
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Твой цвет. Его увидят все, кто с тобой переписывается").font(.footnote).foregroundColor(.quiet)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 10) {
                            ForEach(PersonTone.palette, id: \.self) { hex in
                                let selected = PersonTone(username: clean, custom: color).hex == hex
                                Button { color = PersonTone.string(hex) } label: {
                                    Circle().fill(Color(UIColor(hex: hex))).frame(width: 44, height: 44)
                                        .overlay { if selected { Image(systemName: "checkmark").font(.headline).foregroundColor(.white) } }
                                }
                                .accessibilityLabel("Цвет \((PersonTone.palette.firstIndex(of: hex) ?? 0) + 1)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }
                    if let error = error { Text(error).font(.footnote).foregroundColor(.danger) }
                }
                .buttonStyle(.plain).padding(20)
            }
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle("Профиль")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Готово", action: save).disabled(!valid) }
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .onAppear {
            name = mesh.myName
            username = mesh.myUsername
            bio = mesh.myBio
            color = mesh.myColor
            photo = mesh.myAvatarPhotoData
        }
        .onChange(of: picked) { item in
            Task {
                guard let data = try? await item?.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return }
                await MainActor.run { photo = Self.square(image) }
            }
        }
    }

    /// Crops to the centre instead of squeezing the picture
    private static func square(_ image: UIImage) -> Data? {
        let side: CGFloat = 256
        let scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }.jpegData(compressionQuality: 0.75)
    }

    private func save() {
        saving = true
        error = nil
        auth.syncProfile(username: clean, displayName: name, bio: bio, avatar: mesh.myAvatar, avatarPhotoBase64: photo?.base64EncodedString(), color: color) { problem in
            saving = false
            if let problem = problem { error = problem; return }
            mesh.myName = name
            mesh.myBio = bio
            mesh.myColor = color
            mesh.myAvatarPhotoData = photo
            mesh.renameAccount(to: clean)
            dismiss()
        }
    }
}

struct FieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundColor(.ink).padding(.horizontal, 18).padding(.vertical, 14)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
