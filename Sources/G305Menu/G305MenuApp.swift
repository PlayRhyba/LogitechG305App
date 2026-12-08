import SwiftUI

@main
struct G305MenuApp: App {
    @State private var model = MouseModel()
    @State private var actions = ActionsModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model, actions: actions)
        } label: {
            Image(systemName: model.connection == .online ? "computermouse.fill" : "computermouse")
        }
        .menuBarExtraStyle(.window)

        Window("G305 Button Actions", id: ActionsEditor.windowID) {
            ActionsEditor(actions: actions, profile: model.profile)
        }
        .defaultSize(width: 620, height: 480)
    }
}
