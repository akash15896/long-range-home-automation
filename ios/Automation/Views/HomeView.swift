import SwiftUI

struct HomeView: View {
    @Environment(HomeStore.self) private var store
    @State private var showingActivity = false
    @State private var renaming: Node?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Home")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { liveBadge }
                    ToolbarItem(placement: .topBarTrailing) { menu }
                }
                .sheet(isPresented: $showingActivity) { ActivityView() }
                .alert("Something went wrong", isPresented: errorShown) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(store.error ?? "")
                }
        }
    }

    @ViewBuilder private var content: some View {
        if let home = store.home {
            List {
                if !home.masterOnline {
                    Label("The ESP32 master is offline. Controls work again when it reconnects.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                ForEach(home.nodes) { node in
                    NodeSection(node: node, enabled: home.masterOnline, rename: store.isAdmin ? { startRenaming(node) } : nil)
                }
            }
            .alert("Rename node", isPresented: renamingShown, presenting: renaming) { node in
                TextField(node.id, text: $newName)
                    .textInputAutocapitalization(.sentences)
                Button("Save") {
                    Task { await store.rename(node, to: newName) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { node in
                Text("Name for node \(node.id), shown in the app and on the website. Leave it empty to show the ID.")
            }
            .overlay {
                if home.nodes.isEmpty {
                    ContentUnavailableView(
                        "No nodes yet",
                        systemImage: "antenna.radiowaves.left.and.right",
                        description: Text(store.isAdmin ? "Use Scan for nodes in the menu." : "Ask the admin to scan for nodes.")
                    )
                }
            }
            .refreshable { await store.reload() }
        } else if store.isLoading {
            ProgressView("Loading…")
        } else {
            ContentUnavailableView {
                Label("Can't reach the server", systemImage: "wifi.exclamationmark")
            } description: {
                Text(Config.serverURL.host() ?? "")
            } actions: {
                Button("Try again") { Task { await store.reload() } }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var liveBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(store.isLive ? .green : .orange)
                .frame(width: 8, height: 8)
            Text(store.isLive ? "Live" : "Connecting…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize()
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    private var menu: some View {
        Menu {
            if let user = store.user {
                Section("\(user.name ?? user.email) (\(user.role.rawValue))") {}
            }
            let online = store.home?.masterOnline ?? false
            Button("Ask every node for status", systemImage: "arrow.clockwise") {
                store.trigger(.status("all"))
            }
            .disabled(!online)
            if store.isAdmin {
                Button("Scan for nodes", systemImage: "dot.radiowaves.left.and.right") {
                    store.trigger(.scan)
                }
                .disabled(!online)
                if let led = store.home?.led {
                    Button(led ? "Master LED off" : "Master LED on", systemImage: "lightbulb") {
                        store.trigger(.led(!led))
                    }
                    .disabled(!online)
                }
            }
            Button("Activity", systemImage: "list.bullet.rectangle") {
                showingActivity = true
            }
            Divider()
            Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                Task { await store.signOut() }
            }
        } label: {
            Image(systemName: "person.crop.circle")
                .accessibilityLabel("Account")
        }
    }

    private func startRenaming(_ node: Node) {
        newName = node.name ?? ""
        renaming = node
    }

    private var renamingShown: Binding<Bool> {
        Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )
    }

    private var errorShown: Binding<Bool> {
        Binding(
            get: { store.error != nil },
            set: { if !$0 { store.error = nil } }
        )
    }
}

#Preview {
    HomeView()
        .environment(HomeStore.demo())
}
