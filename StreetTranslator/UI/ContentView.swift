import SwiftUI

struct ContentView: View {
    @StateObject private var model = TranslatorModel()
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(model.translation.isEmpty ? "Здесь появится перевод" : model.translation)
                            .font(.title2)
                            .foregroundStyle(model.translation.isEmpty ? .secondary : .primary)
                        Text(model.original).font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)

                if let message = model.message {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
                statusView
                Button {
                    Task { await model.toggle() }
                } label: {
                    Text(model.isRunning ? "Стоп" : "Старт").font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(model.isRunning ? .red : .accentColor)
            }
            .padding()
            .navigationTitle("Переводчик")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Настройки", systemImage: "gearshape") { showSettings = true }
            }
            .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        }
    }

    private var statusView: some View {
        let cost = model.status.cost
        return VStack(spacing: 8) {
            HStack {
                Label(model.status.isSpeech ? "Слышу речь" : "Тишина, не тратим",
                      systemImage: model.status.isSpeech ? "waveform" : "moon.zzz")
                Spacer()
                Text("\(Int(model.status.levelDb)) дБ").monospacedDigit()
            }
            HStack {
                Text("Отправлено \(Int(cost.sentSeconds)) из \(Int(cost.listenedSeconds)) с")
                Spacer()
                Text(String(format: "≈ $%.4f", cost.dollars)).monospacedDigit()
            }
            .foregroundStyle(.secondary)
        }
        .font(.subheadline)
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
                    Text("Хранится только на этом iPhone.")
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
                    Text("Чем выше порог, тем ближе должен быть человек. Текущий уровень виден на главном экране.")
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
        }
    }
}
