import SwiftUI
import SwiftData

@main
struct EnergyLedgerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let container: ModelContainer

    init() {
        do {
            container = try PersistenceController.makeContainer()
            let context = ModelContext(container)
            CategoryRepository.ensureDefaults(in: context)
        } catch {
            fatalError("Energy 记账初始化数据库失败: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
