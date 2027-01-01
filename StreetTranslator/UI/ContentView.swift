import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = TranslatorModel.shared
    @State private var showSettings = false

    private var mood: Mood {
        guard model.isRunning else { return .off }
        return model.status.isSpeech ? .hearing : .listening
    }

    /// От -60 дБ (тихо) до -20 дБ (рядом говорят).
    private var loudness: Double {
        model.isRunning ? Double(max(0, min(1, (model.status.levelDb + 60) / 40))) : 0
    }

    var body: some View {
        ZStack {
            Backdrop(mood: mood)
            VStack(spacing: 0) {
                header
                transcript
                orbButton
                status
            }
            .padding(.horizontal, 20)
        }
        .fontDesign(.rounded)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: model.isRunning)
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .onChange(of: model.needsKey) { _, needed in
            if needed { showSettings = true; model.needsKey = false }
        }
    }

    // MARK: - Верх

    private var header: some View {
        GlassEffectContainer {
            HStack {
                Menu {
                    Picker("Переводить на", selection: $model.language) {
                        ForEach(TranslatorModel.languages, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(TranslatorModel.languages.first { $0.0 == model.language }?.1 ?? "Язык")
                        Image(systemName: "chevron.up.chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                    }
                    .font(.headline)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .contentShape(.capsule)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(model.isRunning || model.isStarting)
                .accessibilityLabel("Язык перевода")

                Spacer()

                Button { showSettings = true } label: {
                    Image(systemName: "slider.horizontal.3").font(.headline).frame(width: 46, height: 46).contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Настройки")
            }
            .foregroundStyle(.primary)
            .buttonStyle(.plain)
        }
        .padding(.top, 6)
    }

    // MARK: - Перевод

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let message = model.message {
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .font(.callout.weight(.medium))
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassEffect(.regular.tint(Palette.emerald.opacity(0.3)), in: .rect(cornerRadius: 22))
                }
                if !model.translation.isEmpty {
                    Text(model.original).font(.callout).foregroundStyle(.secondary)
                    Text(model.translation).font(.title.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 24)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
        // Старые фразы мягко уходят вверх.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14)], startPoint: .top, endPoint: .bottom))
    }

    // MARK: - Капля

    private var orbButton: some View {
        Button { Task { await model.toggle() } } label: {
            LiquidOrb(mood: mood, loudness: loudness).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.isRunning ? "Остановить перевод" : "Начать перевод")
    }

    private var status: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.title2.weight(.bold))
                .contentTransition(.opacity)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .animation(.default, value: title)
        .frame(minHeight: 72, alignment: .top)
        .padding(.bottom, 24)
    }

    private var title: String {
        if model.isStarting { return "Включаюсь" }
        guard model.isRunning else { return "Нажми на каплю" }
        if model.status.isSpeech { return "Слышу речь" }
        return model.status.sources == [.phone] ? "Слушаю телефон" : model.status.sources == [.around] ? "Слушаю людей рядом" : "Слушаю всё"
    }

    private var subtitle: String {
        if model.isStarting { return model.includesPhone ? "Разреши захват, чтобы я слышал и видео" : "Секунду" }
        return model.isRunning ? "Нажми, чтобы остановить" : "Переведу людей рядом и видео в телефоне"
    }
}

#Preview { ContentView() }
