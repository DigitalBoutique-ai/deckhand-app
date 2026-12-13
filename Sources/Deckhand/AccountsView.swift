import SwiftUI
import DeckhandCore

/// Settings › Accounts: every Claude and Codex login Deckhand polls itself, one row each.
/// Tokens never reach this view: it shows the poll state, the email's first two letters and
/// when the account was last checked.
struct AccountSettings: View {
    @EnvironmentObject var engine: Engine
    @ObservedObject var poller: AccountPoller
    @State private var drafts: [String: String] = [:]
    @State private var confirmRemove: UsageAccount?
    @State private var remindSignIn: UsageAccount?
    @State private var note: String?
    @State private var tick = Date()
    private let clock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private var accounts: [UsageAccount] { engine.config.usage?.accounts ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: UIScale.s(10)) {
                    ForEach(accounts, id: \.id) { a in row(a) }
                    if accounts.isEmpty {
                        Text("No accounts yet. Use Add account below to add a Claude or Codex login.")
                            .font(.dhCallout).foregroundStyle(.secondary).padding()
                    }
                }
                .padding(UIScale.s(12))
            }
            Divider()
            HStack {
                Menu("Add account") {
                    Button("Claude account") { add("claude") }
                    Button("Codex account") { add("codex") }
                }
                .fixedSize()
                if let note { Text(note).font(.dhCaption).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
            }
            .padding(UIScale.s(12))
        }
        .onReceive(clock) { tick = $0 }
        .alert("Use a private browser window", isPresented: Binding(get: { remindSignIn != nil }, set: { if !$0 { remindSignIn = nil } }),
               presenting: remindSignIn) { a in
            Button("Open sign-in") { signIn(a) }
            Button("Cancel", role: .cancel) {}
        } message: { a in
            Text("A terminal window runs the \(a.kind == "codex" ? "Codex" : "Claude") login for \(a.label) and opens the sign-in page. If your normal browser is signed in to another account, copy the link into a private window instead, so this folder gets the right login.")
        }
        .alert("Remove this account?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
               presenting: confirmRemove) { a in
            Button("Remove", role: .destructive) { remove(a) }
            Button("Cancel", role: .cancel) {}
        } message: { a in
            Text("Signs \(a.label) out and deletes its login folder \(a.home ?? "") (nothing else). Its tile leaves the deck.")
        }
    }

    // MARK: - Row

    @ViewBuilder private func row(_ a: UsageAccount) -> some View {
        let state = poller.states[a.id]
        let who = poller.readings[a.id]?["who"]?.string
        let dup = Accounts.duplicateOf(a.id, accounts: accounts, readings: poller.readings)
        VStack(alignment: .leading, spacing: UIScale.s(6)) {
            HStack(spacing: UIScale.s(8)) {
                TextField("Label", text: Binding(get: { drafts[a.id] ?? a.label }, set: { drafts[a.id] = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveLabel(a) }
                    .frame(maxWidth: UIScale.s(220))
                if let d = drafts[a.id], d != a.label {
                    Button("Save") { saveLabel(a) }
                }
                Text(a.kind == "codex" ? "Codex" : (a.kind == "claude" ? "Claude" : "Records"))
                    .font(.dhCaption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
                Spacer()
                Toggle("Show on deck", isOn: Binding(get: { a.shown }, set: { on in setShow(a, on) }))
                    .toggleStyle(.switch)
            }
            Text(a.home ?? "Reads status-line records (\(a.records.joined(separator: ", ")))")
                .font(.dhMono).foregroundStyle(.secondary)
            HStack(spacing: UIScale.s(6)) {
                Circle().fill(color(state)).frame(width: UIScale.s(6), height: UIScale.s(6))
                Text(poller.checking.contains(a.id) ? "Checking…" : Accounts.statusText(state)).font(.dhCallout)
                if let who { Text("· \(who)").font(.dhCallout).foregroundStyle(.secondary) }
                if let dup {
                    Text("· same login as \(dup) — hidden on the deck").font(.dhCallout).foregroundStyle(Palette.red)
                }
                Spacer()
                Text(checkedText(a.id)).font(.dhCaption).foregroundStyle(.secondary)
            }
            HStack(spacing: UIScale.s(8)) {
                Button("Sign in") { remindSignIn = a }.disabled(!a.isLive)
                Button("Sign out") { signOut(a) }.disabled(!a.isLive || state == "signed_out")
                Button("Check now") { poller.checkNow(a.id) }.disabled(!a.isLive || poller.checking.contains(a.id))
                Spacer()
                Button("Remove…", role: .destructive) { confirmRemove = a }
            }
        }
        .padding(UIScale.s(10))
        .background(RoundedRectangle(cornerRadius: UIScale.s(8), style: .continuous).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: UIScale.s(8), style: .continuous).strokeBorder(Color.secondary.opacity(0.12), lineWidth: 1))
    }

    private func color(_ state: String?) -> Color {
        switch state {
        case "ok": return Palette.green
        case "signed_out", "expired": return Palette.red
        case "error": return Palette.amber
        default: return Color.secondary
        }
    }

    private func checkedText(_ id: String) -> String {
        guard let d = poller.lastChecked[id] else { return "Not checked yet" }
        let s = Int(tick.timeIntervalSince(d))
        if s < 60 { return "Checked just now" }
        if s < 3600 { return "Checked \(s / 60) min ago" }
        return "Checked \(s / 3600) h ago"
    }

    // MARK: - Actions

    private func save(_ c: DeckConfig) {
        engine.saveConfig(c)
        engine.objectWillChange.send()
    }

    private func saveLabel(_ a: UsageAccount) {
        let t = (drafts[a.id] ?? a.label).trimmingCharacters(in: .whitespaces)
        drafts[a.id] = nil
        guard !t.isEmpty, t != a.label else { return }
        save(engine.config.editingAccount(a.id) { $0.label = t })
    }

    private func setShow(_ a: UsageAccount, _ on: Bool) {
        save(engine.config.editingAccount(a.id) { $0.show = on })
    }

    private func signIn(_ a: UsageAccount) {
        note = Accounts.openSignIn(a) ? "Sign-in for \(a.label) opened in a terminal window." : "Couldn't open a terminal for the sign-in."
    }

    private func signOut(_ a: UsageAccount) {
        Task {
            note = await Accounts.signOut(a)
            poller.checkNow(a.id)
        }
    }

    private func add(_ kind: String) {
        let folders = Set(((try? FileManager.default.contentsOfDirectory(atPath: Accounts.root.path)) ?? []))
        let name = Accounts.newFolderName(kind: kind, existing: folders)
        do { _ = try Accounts.makeFolder(name) } catch { note = "Couldn't create ~/.deckhand/\(name)"; return }
        let id = Accounts.newId(kind: kind, existing: Set(accounts.map(\.id)))
        let count = accounts.filter { $0.kind == kind }.count + 1
        let label = kind == "codex" ? "Codex \(count)" : "Claude \(count)"
        save(engine.config.addingAccount(UsageAccount(id: id, label: label, kind: kind, home: "~/.deckhand/\(name)")))
        note = "Added \(label) (~/.deckhand/\(name)). Sign it in next."
    }

    private func remove(_ a: UsageAccount) {
        Task {
            let r = a.home == nil ? "Removed \(a.label)" : await Accounts.removeFolder(a)
            save(engine.config.removingAccount(a.id))
            poller.forget(a.id)
            note = r
        }
    }
}
