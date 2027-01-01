import AppIntents
import SwiftUI

@main
struct StreetTranslatorApp: App {
    init() {
        #if DEBUG
        if CommandLine.arguments.contains("-demo") { TranslatorModel.shared.showDemo() }
        if CommandLine.arguments.contains("-phone") { TranslatorModel.shared.source = .phone }
        #endif
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

/// Для кнопки «Действие», Siri, экрана блокировки и приложения «Команды».
struct ToggleTranslatorIntent: AppIntent {
    static let title: LocalizedStringResource = "Включить или выключить переводчик"
    // iOS разрешает включать микрофон, только когда приложение на экране.
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await TranslatorModel.shared.toggle()
        return .result()
    }
}

struct TranslatorShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleTranslatorIntent(),
            phrases: ["Включи \(.applicationName)", "Выключи \(.applicationName)"],
            shortTitle: "Переводчик",
            systemImageName: "ear"
        )
    }
}
