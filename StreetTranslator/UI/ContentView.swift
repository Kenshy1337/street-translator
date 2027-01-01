import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = TranslatorModel.shared
    @State private var showSettings = CommandLine.arguments.contains("-settings")
    @State private var scroll = ScrollPosition(edge: .bottom)
    @State private var followsText = true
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
                    LiquidOrb(mood: mood, loudness: loudness, accent: model.accent).contentShape(.circle)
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
        .sheet(isPresented: $showSettings) { SettingsView(model: model, path: CommandLine.arguments.contains("-accent") ? [.accent] : []) }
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
            .padding(.horizontal, 24)
            .padding(.top, 64)
            .padding(.bottom, 52)
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition($scroll)
        .scrollIndicators(.hidden)
        // Идём за новыми словами, пока человек сам не отлистал назад.
        .onScrollPhaseChange { _, phase, context in
            guard phase == .idle else { return }
            let geometry = context.geometry
            followsText = geometry.contentSize.height - geometry.visibleRect.maxY < 60
        }
        .onChange(of: model.translation) {
            if followsText { withAnimation(.smooth) { scroll.scrollTo(edge: .bottom) } }
        }
        .mask { edges }
    }

    /// Текст не обрывается у краёв, а плавно растворяется.
    private var edges: some View {
        VStack(spacing: 0) {
            LinearGradient(stops: Self.fade, startPoint: .top, endPoint: .bottom).frame(height: 72)
            Color.black
            LinearGradient(stops: Self.fade, startPoint: .bottom, endPoint: .top).frame(height: 64)
        }
    }

    private static let fade: [Gradient.Stop] = [
        .init(color: .black.opacity(0), location: 0),
        .init(color: .black.opacity(0.12), location: 0.25),
        .init(color: .black.opacity(0.5), location: 0.5),
        .init(color: .black.opacity(0.88), location: 0.75),
        .init(color: .black, location: 1),
    ]

    /// Едва заметный свет за каплей, чтобы стеклу было что преломлять.
    private var glow: some View {
        RadialGradient(colors: [model.accent.color.opacity(mood == .off ? 0.08 : scheme == .dark ? 0.4 : 0.22), .clear],
                       center: .init(x: 0.5, y: 0.76), startRadius: 0, endRadius: 330)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.8), value: mood)
    }

    private var status: String {
        if model.isStarting { return model.includesPhone ? "Разреши захват экрана" : "Включаюсь" }
        switch mood {
        case .off: return "Нажми, чтобы начать"
        case .listening:
            switch model.status.sources {
            case [.phone]: return "Слушаю телефон"
            case [.around]: return "Слушаю людей рядом"
            default: return "Слушаю"
            }
        case .hearing: return "Слышу речь"
        }
    }
}

#Preview { ContentView() }
