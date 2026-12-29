import SwiftUI

enum AppSection: Hashable {
    case plan
    case log
}

@main struct MyApp: App {
    @State private var activeSection: AppSection = .plan

    var body: some Scene {
        WindowGroup("MyFitness") {
            ContentView(activeSection: $activeSection)
        }
        .commands {
            CommandMenu("Workout") {
                Button("Plan...") {
                    activeSection = .plan
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("Update...") {
                    activeSection = .log
                }
                .keyboardShortcut("u", modifiers: .command)
            }
        }
    }
}
