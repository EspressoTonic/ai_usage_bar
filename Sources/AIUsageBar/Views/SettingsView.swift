import SwiftUI
import UsageCore

struct SettingsView: View {
    @ObservedObject var store: AppStore
    @State private var bearer = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connections & preferences").font(.title2).fontWeight(.semibold)
            Text("Sources stay off until enabled. Native Codex sources support named local or SSH account homes.")
                .font(.caption).foregroundStyle(.secondary)
            Form {
                QuotaPreferencesSections(store: store)
                Section("Provider usage") {
                    ForEach([ProviderID.codex, .antigravity, .claude, .gemini]) { provider in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(provider.title, isOn: Binding(get: { store.preferences.providers[provider.rawValue]?.enabled ?? false }, set: { store.configure(provider, enabled: $0) }))
                            TextField(provider == .antigravity ? "Antigravity CLI executable" : "CLI sign-in file", text: Binding(get: { store.preferences.providers[provider.rawValue]?.credentialPath ?? "" }, set: { store.changeCredential(provider, path: $0) }))
                                .font(.caption.monospaced())
                            if provider == .antigravity {
                                Text("For personal Gemini quota, use your existing agy login. Models in each group share limits. Select ~/.local/bin/agy or its installed location. Automatic refresh is at least 5 minutes; CLI startup can take time.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if provider == .gemini {
                                Text("Experimental for existing Code Assist Standard or Enterprise accounts. Google ended consumer Gemini CLI sign-in. For personal quota, use Antigravity.")
                                    .font(.caption2).foregroundStyle(.secondary)
                                TextField("Google project (optional)", text: Binding(get: { store.preferences.providers[provider.rawValue]?.project ?? "" }, set: {
                                    store.preferences.providers[provider.rawValue]?.project = $0; store.savePreferences()
                                }))
                            }
                        }.padding(.vertical, 4)
                    }
                    Text("Experimental endpoints can change. Expired sign-ins are renewed by their CLI. No browser scraping or automatic credential replacement.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("Chat context") {
                    Toggle("Read local Codex session metadata", isOn: Binding(get: { store.preferences.readLocalSessions }, set: { store.setLocalMonitoring($0) }))
                    Text("Reads bounded metadata from recent desktop/CLI rollout files. Keeps token counts and IDs, not message text. Local metadata alone cannot compact a chat.")
                        .font(.caption2).foregroundStyle(.secondary)
                    HStack {
                        Text("Checkpoint threshold")
                        Slider(value: $store.preferences.contextThreshold, in: 50...95, step: 5)
                        Text("\(Int(store.preferences.contextThreshold))%").monospacedDigit().frame(width: 38)
                    }
                    TextField("Existing local app-server", text: $store.preferences.rpcEndpoint)
                    SecureField("Server bearer token (optional, memory only)", text: $bearer)
                    HStack {
                        Button(store.rpcConnected ? "Reconnect" : "Connect") {
                            let token = bearer; bearer = ""
                            Task { await store.connectRPC(bearer: token) }
                        }.disabled(store.rpcBusy || store.demo)
                        if store.rpcConnected { Button("Disconnect") { store.disconnectRPC() }.disabled(store.rpcBusy) }
                        if store.rpcBusy { ProgressView().controlSize(.small) }
                    }
                    Text("Connect to the server that already owns the chat. The app never starts or resumes a replacement chat for monitoring.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("Privacy & external controls") {
                    Text("Settings and quota cache are encrypted with an app-specific Keychain key. Chat labels, IDs and operations stay in memory. Provider tokens are never saved by this app.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Allow external tools to read chats and request compaction", isOn: $store.allowExternalChatAccess)
                    Text("Required for the Touch Bar Compact button. Resets when the app restarts. While enabled, any process running as your user can access this bridge; enable only when you trust your local tools.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("Efficiency") {
                    Toggle("Monitor CPU and RAM", isOn: $store.preferences.monitorSystem)
                    Picker("Usage refresh", selection: $store.preferences.refreshSeconds) {
                        Text("2 minutes").tag(120.0); Text("5 minutes").tag(300.0); Text("15 minutes").tag(900.0)
                    }
                }
                Section("Touch Bar add-on") {
                    Text("Optional separate download").font(.subheadline).fontWeight(.medium)
                    Text("The BTT preset is built separately. The main app contains no Touch Bar preset, assets or BTT framework.")
                        .font(.caption).foregroundStyle(.secondary)
                    Link("Repository & installation guide", destination: URL(string: "https://github.com/EspressoTonic/ai_usage_bar")!)
                }
            }.formStyle(.grouped)
            if let notice = store.notice { Text(notice).font(.caption).foregroundStyle(.orange) }
        }.padding(20).frame(width: 600, height: 720)
            .onDisappear { bearer = "" }
            .onChange(of: store.preferences.monitorSystem) { _ in store.savePreferences() }
            .onChange(of: store.preferences.refreshSeconds) { _ in store.savePreferences() }
            .onChange(of: store.preferences.contextThreshold) { _ in store.savePreferences() }
            .onChange(of: store.preferences.rpcEndpoint) { _ in store.savePreferences() }
    }
}
