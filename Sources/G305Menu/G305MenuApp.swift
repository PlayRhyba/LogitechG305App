import SwiftUI

@main
struct G305MenuApp: App {
    @State private var model = MouseModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: model.connection == .online ? "computermouse.fill" : "computermouse")
        }
        .menuBarExtraStyle(.window)
    }
}
