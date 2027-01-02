import SwiftUI
import Translation

@main
struct FreeApp: App {
    var body: some Scene {
        WindowGroup { FreeView() }
    }
}

struct FreeView: View {
    @StateObject private var model = FreeModel()
    private let accent = Accent.emerald

    private var mood: Mood {
        guard model.stage == .running else { return .off }
        return model.isSpeech ? .hearing : .listening
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                transcript
                Button { model.toggle() } label: {
                    LiquidOrb(mood: mood, loudness: model.loudness, accent: accent).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isBusy ? "Остановить перевод" : "Начать перевод")
                Text(status)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text(model.delay.map { String(format: "От фразы до голоса %.1f с", $0) } ?? "Бесплатно, на самом iPhone")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { languageMenu }
            }
        }
        .tint(.primary)
        .sensoryFeedback(.impact, trigger: model.stage == .running)
        .translationTask(model.download) { await model.install($0) }
        .task {
            #if DEBUG
            if CommandLine.arguments.contains("-demo") { model.showDemo() }
            #endif
            await model.loadLanguages()
        }
    }

    private var languageMenu: some View {
        Menu("\(FreeModel.name(model.from).capitalized) → \(FreeModel.name(model.to))") {
            Picker("Говорят", selection: $model.from) {
                ForEach(model.languages, id: \.self) { Text(FreeModel.name($0).capitalized).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Переводить на", selection: $model.to) {
                ForEach(FreeModel.targets, id: \.self) { Text(FreeModel.name($0).capitalized).tag($0) }
            }
            .pickerStyle(.menu)
            Toggle("Точнее, но медленнее", isOn: $model.precise)
        }
        .disabled(model.isBusy)
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let message = model.message {
                    Text(message).font(.title3).foregroundStyle(.red)
                }
                ForEach(model.lines) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.original).font(.callout).foregroundStyle(.secondary)
                        Text(line.translation).font(.title2.weight(.semibold))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
    }

    private var status: String {
        switch model.stage {
        case .off: return "Нажми, чтобы начать"
        case .starting(let text): return text
        case .running:
            if model.isSpeech { return "Слышу речь" }
            return model.source == .phone ? "Слушаю телефон" : "Слушаю людей рядом"
        }
    }
}
