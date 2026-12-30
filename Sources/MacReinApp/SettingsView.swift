import ScreenSharingCore
import SwiftUI

struct SettingsView: View {
    enum Tab: Hashable { case general, viewer, agents }
    let app: AppModel
    @State var tab = Tab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings(app: app, preferences: app.preferences).tabItem { Label("General", systemImage: "gearshape") }.tag(Tab.general)
            ViewerSettings(preferences: app.preferences).tabItem { Label("Viewer", systemImage: "display") }.tag(Tab.viewer)
            AgentsSettings(app: app).tabItem { Label("Agents", systemImage: "cursorarrow.rays") }.tag(Tab.agents)
        }
        .frame(width: 460).fixedSize(horizontal: false, vertical: true)
    }
}

struct GeneralSettings: View {
    let app: AppModel
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Picker("New Macs connect to", selection: $preferences.newMacsConnectTo) {
                    Text("Screen on the Mac").tag(SessionChoice.console)
                    Text("Separate session").tag(SessionChoice.own)
                }
                Toggle(isOn: $preferences.showsInMenuBar) {
                    Text("Show in the menu bar")
                    Text("There you see what agents do, and can stop them")
                }
                LabeledContent("Save received files to") { SaveFolderMenu(app: app).fixedSize() }
            }
            Section {
                let count = app.vault.connections.count { $0.acceptedKey != nil }
                LabeledContent {
                    Button("Manage…") {
                        app.openMain()
                        app.sheet = .keys
                    }
                } label: {
                    Text("Accepted keys")
                    Text(count == 1 ? "1 Mac" : "\(count) Macs")
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct ViewerSettings: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Picker("Size of the picture", selection: $preferences.pictureSize) { ForEach(PictureSize.allCases) { Text($0.title).tag($0) } }
                Toggle(isOn: $preferences.startsWithControl) {
                    Text("Take control when a window opens")
                    Text("Else you only watch until you choose Control")
                }
            }
            Section {
                LabeledContent { Text("⌃⌥esc").monospaced() } label: {
                    Text("Keyboard for this Mac or the other one")
                    Text("In a viewer window. A click into the picture gives it to the other Mac too")
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct AgentsSettings: View {
    let app: AppModel

    var body: some View {
        Form {
            Picker(selection: .init { app.vault.settings.accessOfNewMacs } set: { access in
                Task { await app.agents.change { $0.accessOfNewMacs = access } }
            }) {
                ForEach(AgentAccess.all, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("AI access of a Mac that I add")
                Text("You can change it for each Mac")
            }
            LabeledContent("AI apps and rules for agents") {
                Button("Agent Access…") {
                    app.section = .agents
                    app.openMain()
                }
            }
        }
        .formStyle(.grouped)
    }
}
