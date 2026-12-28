import SwiftUI

struct RootView: View {
    @EnvironmentObject var mesh: MeshManager
    @State private var tab = 0
    @State private var path: [String] = []

    var body: some View {
        if #available(iOS 26.0, *) {
            TabView(selection: $tab) {
                chats.tabItem { Label("Чаты", systemImage: "bubble.left.and.bubble.right") }.tag(0)
                profile.tabItem { Label("Профиль", systemImage: "person") }.tag(1)
            }
            .tint(.brand)
        } else {
            ZStack(alignment: .bottom) {
                chats.opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0).accessibilityHidden(tab != 0)
                profile.opacity(tab == 1 ? 1 : 0).allowsHitTesting(tab == 1).accessibilityHidden(tab != 1)
                if path.isEmpty {
                    HStack(spacing: 4) {
                        tabButton(0, "Чаты", "bubble.left.and.bubble.right")
                        tabButton(1, "Профиль", "person")
                    }
                    .padding(5)
                    .glass(Capsule())
                    .padding(.bottom, 6)
                    .ignoresSafeArea(.keyboard)
                }
            }
        }
    }

    private var chats: some View { NavigationStack(path: $path) { ChatsView(path: $path) } }
    private var profile: some View { NavigationStack { MyProfileView() } }

    private func tabButton(_ index: Int, _ title: String, _ icon: String) -> some View {
        Button { tab = index } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(tab == index ? .brand : .quiet)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(tab == index ? Color.brand.opacity(0.12) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == index ? .isSelected : [])
    }
}

struct ChatsView: View {
    @EnvironmentObject var mesh: MeshManager
    @Binding var path: [String]
    @State private var query = ""
    @State private var searching = false
    @State private var profileUser: RemoteUserProfile?
    @State private var toDelete: ChatRoom?
    @FocusState private var searchFocused: Bool

    private var rooms: [ChatRoom] {
        mesh.rooms.filter { $0.id != "mesh-global" }.sorted {
            let a = $0.pinned == true, b = $1.pinned == true
            return a == b ? $0.lastMessageDate > $1.lastMessageDate : a
        }
    }
    private var foundRooms: [ChatRoom] {
        let q = OnlineRelayManager.clean(query)
        return q.isEmpty ? rooms : rooms.filter { room in
            room.title.lowercased().contains(q)
                || mesh.peerUsername(room.id).flatMap { mesh.profiles[$0]?.display_name.lowercased().contains(q) } == true
        }
    }

    var body: some View {
        List {
            ForEach(foundRooms) { room in
                Button { path = [room.id] } label: { ChatRow(room: room) }
                    .buttonStyle(.plain)
                    .plainRow()
                    .swipeActions(edge: .leading) {
                        Button { toggle(room) } label: {
                            Label(room.pinned == true ? "Открепить" : "Закрепить", systemImage: room.pinned == true ? "pin.slash" : "pin")
                        }
                        .tint(Color.brandFill)
                    }
                    .swipeActions(edge: .trailing) { deleteButton(room) }
                    .contextMenu {
                        Button { toggle(room) } label: {
                            Label(room.pinned == true ? "Открепить" : "Закрепить", systemImage: "pin")
                        }
                        if let user = mesh.peerUsername(room.id) {
                            Button { mesh.setMuted(!mesh.isMuted(user), user) } label: {
                                Label(mesh.isMuted(user) ? "Включить звук" : "Без звука", systemImage: mesh.isMuted(user) ? "bell" : "bell.slash")
                            }
                        }
                        deleteButton(room)
                    }
            }

            if !OnlineRelayManager.clean(query).isEmpty {
                Text("Люди").font(.headline).foregroundColor(.quiet).padding(.top, 12).padding(.horizontal, 20).plainRow()
                let people = mesh.onlineRelay.searchResults.filter { $0.username != mesh.myUsername }
                if people.isEmpty {
                    Text("Никого не нашли").foregroundColor(.quiet).padding(.horizontal, 20).plainRow()
                }
                ForEach(people) { user in
                    Button { profileUser = user } label: { personRow(user) }.buttonStyle(.plain).plainRow()
                }
            } else if !rooms.contains(where: { $0.id != MeshManager.savedId }) {
                VStack(spacing: 10) {
                    Text("Здесь появятся чаты").font(.title2.weight(.semibold)).foregroundColor(.ink)
                    Text("Найди человека по @имени и напиши ему").foregroundColor(.quiet)
                    Button("Найти человека", action: openSearch)
                        .font(.headline).foregroundColor(.white)
                        .padding(.horizontal, 22).frame(height: 48)
                        .background(Color.brandFill, in: Capsule())
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 90)
                .plainRow()
            }
            Color.clear.frame(height: 70).plainRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(Color.paper.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 8) { header }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: String.self) { ChatView(chatId: $0) }
        .onChange(of: query) { mesh.onlineRelay.searchUsers(query: $0) }
        .onAppear { for room in rooms { mesh.peerUsername(room.id).map { mesh.withPeer($0) { _ in } } } }
        .sheet(item: $profileUser) { user in
            PersonView(username: user.username) {
                profileUser = nil
                closeSearch()
                path = [mesh.openOnlineChat(username: user.username).id]
            }
        }
        .confirmationDialog("Удалить чат с этого телефона?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
            Button("Удалить чат", role: .destructive) { toDelete.map { mesh.deleteRoom(chatId: $0.id) } }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundColor(.quiet)
                    TextField("Имя или @username", text: $query)
                        .foregroundColor(.ink)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 16).frame(height: 44)
                .glass(Capsule())
                Button(action: closeSearch) { GlassIcon(system: "xmark") }.accessibilityLabel("Закрыть поиск")
            } else {
                HStack(spacing: 8) {
                    Text("Чаты").font(.system(size: 20, weight: .semibold)).foregroundColor(.ink)
                    if !mesh.onlineRelay.isConnected {
                        ProgressView().controlSize(.small).accessibilityLabel("Подключение")
                    }
                }
                .padding(.horizontal, 18).frame(height: 44)
                .glass(Capsule())
                Spacer()
                Button(action: openSearch) { GlassIcon(system: "magnifyingglass") }.accessibilityLabel("Поиск и новый чат")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }

    private func openSearch() { withAnimation(.snappy) { searching = true }; searchFocused = true }
    private func closeSearch() { searchFocused = false; query = ""; withAnimation(.snappy) { searching = false } }

    private func toggle(_ room: ChatRoom) {
        guard let i = mesh.rooms.firstIndex(where: { $0.id == room.id }) else { return }
        withAnimation { mesh.rooms[i].pinned = !(room.pinned ?? false) }
        mesh.saveHistory()
    }

    private func deleteButton(_ room: ChatRoom) -> some View {
        Button { toDelete = room } label: { Label("Удалить", systemImage: "trash") }.tint(.red)
    }

    private func personRow(_ user: RemoteUserProfile) -> some View {
        HStack(spacing: 14) {
            Avatar(name: user.display_name, tone: PersonTone(username: user.username, custom: user.color), photo: user.avatarImageData, size: 46, isOnline: user.isOnlineNow)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(user.display_name).font(.system(size: 17, weight: .medium)).foregroundColor(.ink)
                    if user.verified { Image(systemName: "checkmark.seal.fill").font(.footnote).foregroundColor(.brand) }
                }
                Text("@\(user.username)").font(.subheadline).foregroundColor(.quiet)
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private extension View {
    func plainRow() -> some View {
        listRowSeparator(.hidden).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
    }
}

struct ChatRow: View {
    @EnvironmentObject var mesh: MeshManager
    let room: ChatRoom

    var body: some View {
        let user = mesh.peerUsername(room.id)
        let profile = user.flatMap { mesh.profiles[$0] }
        let tone = mesh.tone(user ?? room.id)
        let unread = room.unread ?? 0
        let last = mesh.messagesByChat[room.id]?.last
        HStack(spacing: 14) {
            if room.id == MeshManager.savedId { SavedAvatar() } else {
                Avatar(name: profile?.display_name ?? room.title, tone: tone, photo: profile?.avatarImageData, isOnline: profile?.isOnlineNow ?? false)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(profile?.display_name ?? room.title)
                        .font(.system(size: 17, weight: unread > 0 ? .semibold : .medium)).foregroundColor(.ink).lineLimit(1)
                    if let user = user, mesh.isMuted(user) {
                        Image(systemName: "bell.slash").font(.caption).foregroundColor(.quiet).accessibilityLabel("Без звука")
                    }
                    Spacer(minLength: 8)
                    if let last = last {
                        if last.isFromMe && user != nil { StatusMark(status: last.status, color: .quiet) }
                        Text(When.short(last.timestamp)).font(.footnote).foregroundColor(.quiet)
                    }
                }
                HStack(spacing: 8) {
                    preview(user, last, tone)
                        .font(.system(size: 15)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if unread > 0 {
                        Text("\(unread)").font(.footnote.weight(.semibold)).foregroundColor(.white)
                            .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
                            .background(tone.fill, in: Capsule())
                            .accessibilityLabel("Непрочитанных: \(unread)")
                    } else if room.pinned == true {
                        Image(systemName: "pin.fill").font(.caption).foregroundColor(.quiet).accessibilityLabel("Закреплён")
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(unread > 0 ? tone.wash : .clear, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 8).padding(.vertical, 1)
        .contentShape(Rectangle())
    }

    private func preview(_ user: String?, _ last: ChatMessage?, _ tone: PersonTone) -> Text {
        if let user = user, mesh.typingUntil[user] != nil { return Text("печатает…").foregroundColor(tone.text) }
        if let draft = room.draft, !draft.isEmpty {
            return Text("Черновик: ").foregroundColor(.danger) + Text(draft).foregroundColor(.quiet)
        }
        return Text(last?.text ?? (room.id == MeshManager.savedId ? "Видишь только ты" : "Нет сообщений")).foregroundColor(.quiet)
    }
}

struct StatusMark: View {
    let status: DeliveryStatus
    let color: Color

    var body: some View {
        Group {
            switch status {
            case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundColor(.danger).accessibilityLabel("Не доставлено")
            case .sending: Image(systemName: "clock").foregroundColor(color).accessibilityLabel("Отправляется")
            case .sent: Image(systemName: "checkmark").foregroundColor(color).accessibilityLabel("Отправлено")
            case .delivered: Image(systemName: "checkmark.circle").foregroundColor(color).accessibilityLabel("Доставлено")
            case .read: Image(systemName: "checkmark.circle.fill").foregroundColor(color).accessibilityLabel("Прочитано")
            }
        }
        .font(.system(size: 11, weight: .semibold))
    }
}
