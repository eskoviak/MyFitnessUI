import SwiftUI

enum AppSection: Hashable {
    case plan
    case log
}

@main struct MyApp: App {
    @State private var activeSection: AppSection = .plan
    @State private var showPlanSheet: Bool = false

    var body: some Scene {
        WindowGroup("MyFitness") {
            ContentView(activeSection: $activeSection, showPlanSheet: $showPlanSheet)
        }
        .commands {
            CommandMenu("Workout") {
                Button("Plan...") {
                    activeSection = .plan
                    showPlanSheet = true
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
