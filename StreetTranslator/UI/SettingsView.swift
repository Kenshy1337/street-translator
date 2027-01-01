import SwiftUI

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
                    Link("Получить ключ", destination: URL(string: "https://aistudio.google.com/apikey")!)
                } footer: {
                    Text("Хранится только на этом iPhone.")
                }

                Section("Голос перевода") {
                    VStack(alignment: .leading) {
                        LabeledContent("Громкость", value: "\(Int(model.volume * 100))%")
                        Slider(value: $model.volume, in: 0.2...2)
                    }
                }

                Section {
                    VStack(alignment: .leading) {
                        LabeledContent("Не переводить тише", value: "\(Int(model.minLevelDb)) дБ")
                        Slider(value: $model.minLevelDb, in: -70 ... -25, step: 1)
                    }
                } header: {
                    Text("Люди рядом")
                } footer: {
                    Text("Чем правее, тем ближе должен быть человек. Сейчас вокруг \(Int(model.status.levelDb)) дБ.")
                }

                Section {
                    Toggle("Переводить звук телефона", isOn: $model.includesPhone)
                    if model.includesPhone { Toggle("Приглушать оригинал", isOn: $model.ducksOriginal) }
                } header: {
                    Text("Видео и приложения")
                } footer: {
                    Text("При каждом запуске iOS спрашивает разрешение на захват экрана. Если откажешься, я буду слушать только людей рядом. Картинка экрана не используется и не сохраняется.")
                }
                .disabled(model.isRunning)

                Section {
                    Picker("Модель", selection: $model.model) {
                        Text("Gemini 4").tag(TranslatorModel.models[0])
                        Text("Gemini 3.5").tag(TranslatorModel.models[1])
                    }
                    Stepper(String(format: "Лимит за запуск: $%.2f", model.budget), value: $model.budget, in: 0.25...10, step: 0.25)
                } footer: {
                    Text("Если теряются первые слова после паузы, попробуй Gemini 3.5. На бесплатном ключе деньги не списываются, сумма условная.")
                }
                .disabled(model.isRunning)

                Section("Последний запуск") {
                    LabeledContent("Отправлено", value: "\(Int(model.status.cost.sentSeconds)) из \(Int(model.status.cost.listenedSeconds)) с")
                    LabeledContent("Расход, примерно", value: String(format: "$%.3f", model.status.cost.dollars))
                    LabeledContent("Средняя задержка", value: model.status.latency.average.map { String(format: "%.1f с", $0) } ?? "нет данных")
                }
            }
            .monospacedDigit()
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово", systemImage: "checkmark") { dismiss() } }
        }
        .fontDesign(.rounded)
        .tint(Palette.emerald)
    }
}
