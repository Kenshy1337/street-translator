import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = TranslatorModel.shared
    @State private var showSettings = false
    @Namespace private var glass

    private var mood: Mood {
        guard model.isRunning else { return .asleep }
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
                mascotButton
                status
                bottomBar
            }
            .padding(.horizontal, 20)
        }
        .fontDesign(.rounded)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: model.isRunning)
        .sensoryFeedback(.selection, trigger: model.source)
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
                        .glassEffect(.regular.tint(Palette.coral.opacity(0.35)), in: .rect(cornerRadius: 22))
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

    // MARK: - Капелька

    private var mascotButton: some View {
        Button { Task { await model.toggle() } } label: {
            ZStack {
                Circle()
                    .fill(Palette.coral.opacity(mood == .hearing ? 0.22 : 0))
                    .scaleEffect(1.02 + loudness * 0.3)
                Mascot(mood: mood, loudness: loudness)
                    .padding(27)
                    .frame(width: 212, height: 212)
                    .glassEffect(.clear.interactive(), in: .circle)
            }
            .frame(width: 212, height: 212)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: loudness)
        .animation(.spring(duration: 0.5, bounce: 0.4), value: mood)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .accessibilityLabel(model.isRunning ? "Остановить перевод" : "Начать перевод")
    }

    private var status: some View {
        VStack(spacing: 3) {
            Text(statusText)
                .font(.title3.weight(.bold))
                .contentTransition(.opacity)
                .animation(.default, value: statusText)
            Group {
                if let latency = model.status.latency.last {
                    Text(String(format: "Задержка %.1f с", latency))
                } else {
                    Text(hint)
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(minHeight: 50)
    }

    private var statusText: String {
        if model.isStarting { return model.source == .phone ? "Разреши захват" : "Просыпаюсь" }
        switch mood {
        case .asleep: return "Нажми, чтобы разбудить"
        case .listening: return "Слушаю"
        case .hearing: return "Слышу речь"
        }
    }

    private var hint: String {
        switch (model.source, model.isRunning || model.isStarting) {
        case (.around, false): return "Переведу людей рядом тебе в наушники"
        case (.around, true): return "Скажу перевод в наушники"
        case (.phone, false): return "Переведу видео и подкасты в телефоне"
        case (.phone, true): return "Теперь открой видео"
        }
    }

    // MARK: - Источник

    private var bottomBar: some View {
        ZStack {
            if model.isRunning || model.isStarting {
                Button { model.stop() } label: {
                    Label(model.isStarting ? "Отмена" : "Остановить", systemImage: model.isStarting ? "xmark" : "stop.fill")
                        .font(.headline)
                        .padding(.horizontal, 28)
                        .frame(height: 56)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else {
                sourcePicker.transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.3), value: model.isRunning || model.isStarting)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var sourcePicker: some View {
        HStack(spacing: 0) {
            sourceButton(.around, title: "Вокруг", icon: "ear")
            sourceButton(.phone, title: "Телефон", icon: "play.rectangle")
        }
        .padding(5)
        .glassEffect(.regular, in: .capsule)
    }

    private func sourceButton(_ source: SoundSource, title: String, icon: String) -> some View {
        let selected = model.source == source
        return Button {
            withAnimation(.spring(duration: 0.4, bounce: 0.3)) { model.source = source }
        } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(selected ? Palette.ink : .primary)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background {
                    if selected {
                        Capsule()
                            .fill(LinearGradient(colors: Palette.drop, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .matchedGeometryEffect(id: "source", in: glass)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#Preview { ContentView() }
