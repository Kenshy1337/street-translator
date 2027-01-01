import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = TranslatorModel.shared
    @State private var showSettings = false

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                header
                transcript
                listenButton
                footer
            }
            .padding(.horizontal, 24)
        }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.impact, trigger: model.isRunning)
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .onChange(of: model.needsKey) { _, needed in
            if needed { showSettings = true; model.needsKey = false }
        }
    }

    private var tint: Color {
        guard model.isRunning else { return Color(white: 0.55) }
        return model.status.isSpeech ? Color(red: 1, green: 0.72, blue: 0.42) : Color(red: 0.45, green: 0.72, blue: 0.68)
    }

    private var background: some View {
        ZStack {
            Color(red: 0.05, green: 0.07, blue: 0.08)
            RadialGradient(colors: [tint.opacity(model.isRunning ? 0.28 : 0.08), .clear],
                           center: .init(x: 0.5, y: 0.78), startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: model.status.isSpeech)
        .animation(.easeInOut(duration: 0.6), value: model.isRunning)
    }

    private var header: some View {
        HStack {
            Text(TranslatorModel.languages.first { $0.0 == model.language }.map { "На \($0.1.lowercased())" } ?? "")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44)
            }
            .tint(.primary)
            .accessibilityLabel("Настройки")
        }
        .padding(.top, 4)
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let message = model.message {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.body)
                        .foregroundStyle(Color(red: 1, green: 0.55, blue: 0.48))
                }
                if model.translation.isEmpty {
                    if model.message == nil {
                        Text(model.isRunning ? "Слушаю. Перевод зазвучит в наушниках." : "Надень наушники и нажми на круг.")
                            .font(.system(size: 30, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(model.original).font(.callout).foregroundStyle(.secondary)
                    Text(model.translation).font(.system(size: 30, weight: .semibold, design: .rounded))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 20)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
    }

    private var listenButton: some View {
        // От -60 дБ (тихо) до -20 дБ (рядом говорят).
        let loudness = model.isRunning ? CGFloat(max(0, min(1, (model.status.levelDb + 60) / 40))) : 0
        return Button { Task { await model.toggle() } } label: {
            ZStack {
                Circle().fill(tint.opacity(0.12)).scaleEffect(1 + loudness * 0.45)
                Circle().fill(tint.opacity(0.2)).scaleEffect(1 + loudness * 0.2)
                Circle().fill(tint.gradient)
                Image(systemName: model.isRunning ? "stop.fill" : "ear")
                    .font(.system(size: 46, weight: .medium))
                    .foregroundStyle(Color(red: 0.05, green: 0.07, blue: 0.08))
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 148, height: 148)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: loudness)
        .animation(.easeInOut(duration: 0.4), value: model.status.isSpeech)
        .padding(.vertical, 40)
        .accessibilityLabel(model.isRunning ? "Остановить перевод" : "Начать перевод")
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Text(!model.isRunning ? "Выключено" : model.status.isSpeech ? "Слышу речь" : "Тихо, деньги не тратятся")
                .font(.headline)
            HStack(spacing: 14) {
                Text(String(format: "≈ $%.3f", model.status.cost.dollars))
                if let latency = model.status.latency.last {
                    Text(String(format: "задержка %.1f с", latency))
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.bottom, 16)
    }
}

struct SettingsView: View {
    @ObservedObject var model: TranslatorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Ключ Gemini API", text: $model.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Link("Получить ключ", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        Text("Хранится только на этом iPhone.")
                    }
                }
                Section {
                    Picker("Переводить на", selection: $model.language) {
                        ForEach(TranslatorModel.languages, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Picker("Модель", selection: $model.model) {
                        ForEach(TranslatorModel.models, id: \.self) { Text($0).tag($0) }
                    }
                    Stepper(String(format: "Лимит за запуск: $%.2f", model.budget), value: $model.budget, in: 0.25...10, step: 0.25)
                } footer: {
                    Text("Если теряются первые слова после паузы, попробуй версию 3.5.")
                }
                .disabled(model.isRunning)
                Section("Этот запуск") {
                    LabeledContent("Отправлено", value: "\(Int(model.status.cost.sentSeconds)) из \(Int(model.status.cost.listenedSeconds)) с")
                    LabeledContent("Расход, примерно", value: String(format: "$%.4f", model.status.cost.dollars))
                    LabeledContent("Средняя задержка", value: model.status.latency.average.map { String(format: "%.1f с", $0) } ?? "нет данных")
                    LabeledContent("Громкость вокруг", value: "\(Int(model.status.levelDb)) дБ")
                }
                Section {
                    VStack(alignment: .leading) {
                        Text("Не переводить тише \(Int(model.minLevelDb)) дБ")
                        Slider(value: $model.minLevelDb, in: -70 ... -25, step: 1)
                    }
                    VStack(alignment: .leading) {
                        Text("Громкость перевода \(Int(model.volume * 100))%")
                        Slider(value: $model.volume, in: 0.2...2)
                    }
                } footer: {
                    Text("Чем выше порог, тем ближе должен быть человек. Текущая громкость показана выше.")
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
        }
    }
}
