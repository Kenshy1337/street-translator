import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = TranslatorModel.shared
    @State private var showSettings = false
    @Environment(\.colorScheme) private var scheme

    private var mood: Mood {
        guard model.isRunning else { return .off }
        return model.status.isSpeech ? .hearing : .listening
    }

    /// От -60 дБ (тихо) до -20 дБ (рядом говорят).
    private var loudness: Double {
        model.isRunning ? Double(max(0, min(1, (model.status.levelDb + 60) / 40))) : 0
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                transcript
                Button { Task { await model.toggle() } } label: {
                    LiquidOrb(mood: mood, loudness: loudness).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isRunning ? "Остановить перевод" : "Начать перевод")
                Text(status)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .animation(.default, value: status)
                    .padding(.bottom, 32)
            }
            .frame(maxWidth: .infinity)
            .background { glow }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { languageMenu }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Настройки", systemImage: "slider.horizontal.3") { showSettings = true }
                }
            }
        }
        .tint(.primary)
        .sensoryFeedback(.impact, trigger: model.isRunning)
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .onChange(of: model.needsKey) { _, needed in
            if needed { showSettings = true; model.needsKey = false }
        }
    }

    private var languageMenu: some View {
        Menu(TranslatorModel.languages.first { $0.0 == model.language }.map { "На \($0.1.lowercased())" } ?? "Язык") {
            Picker("Переводить на", selection: $model.language) {
                ForEach(TranslatorModel.languages, id: \.0) { Text($0.1).tag($0.0) }
            }
        }
        .disabled(model.isRunning || model.isStarting)
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let message = model.message {
                    Text(message).font(.title3).foregroundStyle(.red)
                }
                if !model.translation.isEmpty {
                    Text(model.original).font(.callout).foregroundStyle(.secondary)
                    Text(model.translation).font(.title.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
    }

    /// Едва заметный свет за каплей, чтобы стеклу было что преломлять.
    private var glow: some View {
        RadialGradient(colors: [.emerald.opacity(mood == .off ? 0.08 : scheme == .dark ? 0.4 : 0.22), .clear],
                       center: .init(x: 0.5, y: 0.76), startRadius: 0, endRadius: 330)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.8), value: mood)
    }

    private var status: String {
        if model.isStarting { return model.includesPhone ? "Разреши захват экрана" : "Включаюсь" }
        switch mood {
        case .off: return "Нажми, чтобы начать"
        case .listening: return "Слушаю"
        case .hearing: return "Слышу речь"
        }
    }
}

#Preview { ContentView() }
