import SwiftUI
import SwiftData

@main
struct EnergyLedgerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let container: ModelContainer

    init() {
        container = PersistenceController.shared
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
