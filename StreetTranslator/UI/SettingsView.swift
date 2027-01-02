import SwiftUI

struct SettingsView: View {
    enum Page: Hashable { case key, accent, voice, people, phone, model, lastRun, log }

    @ObservedObject var model: TranslatorModel
    @State var path: [Page] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            SettingsPage(title: "Настройки") {
                Card {
                    row(.key, "Ключ Gemini", icon: "key", value: model.apiKey.isEmpty ? "Не добавлен" : "Добавлен")
                }
                Card {
                    row(.voice, "Голос перевода", icon: "waveform", value: percent(model.volume))
                    Hairline()
                    row(.people, "Люди рядом", icon: "ear", value: "от \(Int(model.minLevelDb)) дБ")
                    Hairline()
                    row(.phone, "Видео и приложения", icon: "play.rectangle", value: model.includesPhone ? "Вкл." : "Выкл.")
                }
                Card {
                    NavigationLink(value: Page.accent) {
                        RowLabel("Цвет", icon: "paintpalette") {
                            Circle().fill(model.accent.color).frame(width: 20, height: 20)
                        }
                    }
                    Hairline()
                    row(.model, "Модель и лимит", icon: "cpu", value: model.modelName)
                    Hairline()
                    row(.lastRun, "Последний запуск", icon: "clock", value: "")
                    Hairline()
                    row(.log, "Журнал", icon: "doc.text", value: model.keepsLog ? "Вкл." : "Выкл.")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }.tint(.primary)
                }
            }
            .navigationDestination(for: Page.self) { page(for: $0) }
        }
        .buttonStyle(.plain)
        .tint(model.accent.color)
        .monospacedDigit()
    }

    private func row(_ page: Page, _ title: String, icon: String, value: String) -> some View {
        NavigationLink(value: page) {
            RowLabel(title, icon: icon) { Text(value) }
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    @ViewBuilder
    private func page(for page: Page) -> some View {
        switch page {
        case .key: keyPage
        case .accent: accentPage
        case .voice: voicePage
        case .people: peoplePage
        case .phone: phonePage
        case .model: modelPage
        case .lastRun: lastRunPage
        case .log: LogPage(model: model)
        }
    }

    private var keyPage: some View {
        SettingsPage(title: "Ключ Gemini") {
            Card {
                SecureField("Вставь ключ", text: $model.apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .rowPadding()
            }
            Note("Хранится только на этом iPhone.")
            Card {
                Link(destination: URL(string: "https://aistudio.google.com/apikey")!) {
                    RowLabel("Получить ключ", icon: "arrow.up.right", showsChevron: false) { EmptyView() }
                }
            }
        }
    }

    private var accentPage: some View {
        SettingsPage(title: "Цвет") {
            Card {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 22) {
                    ForEach(Accent.allCases) { accent in
                        let selected = accent == model.accent
                        Button { withAnimation(.snappy) { model.accent = accent } } label: {
                            Circle()
                                .fill(accent.color)
                                .frame(width: 44, height: 44)
                                .overlay {
                                    if selected { Image(systemName: "checkmark").font(.headline).foregroundStyle(accent.onColor) }
                                }
                                .padding(5)
                                .overlay { Circle().strokeBorder(accent.color, lineWidth: 2).opacity(selected ? 1 : 0) }
                        }
                        .accessibilityLabel(accent.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(20)
            }
            Note(model.accent.title)
        }
        .sensoryFeedback(.selection, trigger: model.accent)
    }

    private var voicePage: some View {
        SettingsPage(title: "Голос перевода") {
            Card { slider("Громкость", value: percent(model.volume), $model.volume, in: 0.2...2) }
            Card {
                voiceRow("", "Женский и мужской")
                ForEach(TranslatorModel.voices, id: \.0) { name, title in
                    Hairline(inset: 20)
                    voiceRow(name, title)
                }
            }
            .disabled(model.isRunning || model.fastVoice || !model.model.hasPrefix("gemini-4"))
            .opacity(model.fastVoice || !model.model.hasPrefix("gemini-4") ? 0.45 : 1)
            Note("«Женский и мужской» узнаёт, кто говорит: женщины звучат женским голосом, мужчины мужским, и «я сделала» или «я сделал» совпадают. Тратит вдвое больше токенов: 6000 в минуту на источник. «Подражать говорящему» копирует голос, но в диалоге часто остаётся на первом собеседнике. Выбор голоса работает только в Gemini 4.")
            Card { Toggle("Быстрый голос", isOn: $model.fastVoice).rowPadding() }
                .disabled(model.isRunning)
            Note("Говорит голосом iPhone сразу, как появился текст. Голос Gemini приятнее, но приходит позже. Улучшенные голоса можно скачать в настройках iPhone: Универсальный доступ → Устный контент.")
            stopNote
        }
    }

    private func isChosen(_ name: String) -> Bool {
        VoiceChoice(name: model.voiceName) == VoiceChoice(name: name)
    }

    private func voiceRow(_ name: String, _ title: String) -> some View {
        Button { model.voiceName = name } label: {
            HStack {
                Text(title)
                Spacer()
                if isChosen(name) { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .rowPadding()
        }
        .accessibilityAddTraits(isChosen(name) ? .isSelected : [])
    }

    private var peoplePage: some View {
        SettingsPage(title: "Люди рядом") {
            Card { slider("Не переводить тише", value: "\(Int(model.minLevelDb)) дБ", $model.minLevelDb, in: -70 ... -25) }
            Note(model.isRunning
                ? "Чем правее, тем ближе должен быть человек. Сейчас вокруг \(Int(model.status.levelDb)) дБ."
                : "Чем правее, тем ближе должен быть человек.")
        }
    }

    private var phonePage: some View {
        SettingsPage(title: "Видео и приложения") {
            Card {
                Toggle("Переводить звук телефона", isOn: $model.includesPhone).rowPadding()
                if model.includesPhone {
                    Hairline(inset: 20)
                    Toggle("Приглушать оригинал", isOn: $model.ducksOriginal).rowPadding()
                }
            }
            .disabled(model.isRunning)
            Note("Работает и без наушников. При каждом запуске iOS спрашивает разрешение на захват экрана. Если откажешься, Shprah будет слушать только людей рядом. Картинка экрана не сохраняется.")
            stopNote
        }
    }

    private var modelPage: some View {
        SettingsPage(title: "Модель и лимит") {
            Card {
                ForEach(Array(TranslatorModel.models.enumerated()), id: \.element) { index, id in
                    if index > 0 { Hairline(inset: 20) }
                    Button { model.model = id } label: {
                        HStack {
                            Text(TranslatorModel.name(of: id))
                            Spacer()
                            if model.model == id { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                        }
                        .rowPadding()
                    }
                }
            }
            .disabled(model.isRunning)
            Note("Если теряются первые слова после паузы, попробуй Gemini 3.5.")
            Card {
                Stepper(value: $model.budget, in: 0.25...10, step: 0.25) {
                    Text(String(format: "Лимит за запуск: $%.2f", model.budget))
                }
                .rowPadding()
            }
            .disabled(model.isRunning)
            Note("На бесплатном ключе деньги не списываются, сумма условная.")
            stopNote
        }
    }

    private var lastRunPage: some View {
        SettingsPage(title: "Последний запуск") {
            Card {
                value("Отправлено", "\(Int(model.status.cost.sentSeconds)) из \(Int(model.status.cost.listenedSeconds)) с")
                Hairline(inset: 20)
                value("Расход, примерно", String(format: "$%.3f", model.status.cost.dollars))
                Hairline(inset: 20)
                value("Средняя задержка", seconds(model.status.latency.average))
                Hairline(inset: 20)
                value("Текст ждёт голос Gemini", seconds(model.status.delivery.server))
                Hairline(inset: 20)
                value("Голос ждёт в телефоне", seconds(model.status.delivery.playback))
            }
        }
    }

    private func seconds(_ value: TimeInterval?) -> String {
        value.map { String(format: "%.1f с", $0) } ?? "Нет данных"
    }

    @ViewBuilder
    private var stopNote: some View {
        if model.isRunning { Note("Чтобы изменить, останови перевод.") }
    }

    private func value(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
        .rowPadding()
    }

    private func slider(_ title: String, value: String, _ binding: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text(title)
                Spacer()
                Text(value).foregroundStyle(.secondary)
            }
            Slider(value: binding, in: range).accessibilityLabel(title)
        }
        .padding(20)
    }
}

/// Журнал пишется, только если его включили, и уходит с телефона, только если им поделились.
private struct LogPage: View {
    @ObservedObject var model: TranslatorModel
    @State private var archive: URL?
    @State private var isEmpty = true

    var body: some View {
        SettingsPage(title: "Журнал") {
            Card { Toggle("Записывать журнал", isOn: $model.keepsLog).rowPadding() }
                .disabled(model.isRunning)
            Note("Сохраняет события, текст и звук последних \(SessionLog.minutes) минут: что услышал телефон, что ответил Gemini и что прозвучало в наушниках. В запись попадают и люди рядом. Всё остаётся на этом iPhone, пока ты сам не поделишься файлом. Новый запуск заменяет старый журнал.")
            if model.isRunning {
                Note("Останови перевод, чтобы изменить настройку или поделиться журналом.")
            } else if !isEmpty {
                Card {
                    if let archive {
                        ShareLink(item: archive) { label("Поделиться", icon: "square.and.arrow.up") }
                    } else {
                        label("Готовлю файл…", icon: "hourglass")
                    }
                    Hairline()
                    ShareLink(item: TranslatorModel.logFolder.appending(path: "events.txt")) {
                        label("Только текст", icon: "text.alignleft")
                    }
                    Hairline()
                    Button(role: .destructive) {
                        try? FileManager.default.removeItem(at: TranslatorModel.logFolder)
                        archive.map { try? FileManager.default.removeItem(at: $0) }
                        archive = nil
                        isEmpty = true
                    } label: { label("Удалить", icon: "trash").foregroundStyle(.red) }
                }
            }
        }
        .task(id: model.isRunning) {
            archive = nil
            guard !model.isRunning else { return }
            isEmpty = !FileManager.default.fileExists(atPath: TranslatorModel.logFolder.path)
            if !isEmpty { archive = await Task.detached { Self.zip(TranslatorModel.logFolder) }.value }
        }
    }

    private func label(_ title: String, icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 26)
            Text(title)
            Spacer()
        }
        .rowPadding()
    }

    /// iOS сама упаковывает папку, когда её просят «для отправки».
    private nonisolated static func zip(_ folder: URL) -> URL? {
        let target = URL.temporaryDirectory.appending(path: "Shprah-log.zip")
        try? FileManager.default.removeItem(at: target)
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: nil) { packed in
            try? FileManager.default.copyItem(at: packed, to: target)
        }
        return FileManager.default.fileExists(atPath: target.path) ? target : nil
    }
}

// MARK: - Детали

private struct SettingsPage<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .background(Color.page)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(spacing: 0) { content }
            .background(Color.card, in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.13), lineWidth: 1).allowsHitTesting(false) }
            .padding(.top, 20)
    }
}

private struct RowLabel<Value: View>: View {
    var title: String
    var icon: String
    var showsChevron: Bool
    var value: Value

    init(_ title: String, icon: String, showsChevron: Bool = true, @ViewBuilder value: () -> Value) {
        self.title = title
        self.icon = icon
        self.showsChevron = showsChevron
        self.value = value()
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 26)
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            value.foregroundStyle(.secondary).lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
        .rowPadding()
    }
}

private struct Hairline: View {
    var inset: CGFloat = 60
    var body: some View {
        Rectangle().fill(.primary.opacity(0.1)).frame(height: 0.5).padding(.leading, inset)
    }
}

private struct Note: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 9)
    }
}

private extension View {
    func rowPadding() -> some View {
        padding(.horizontal, 20).padding(.vertical, 10).frame(minHeight: 54).contentShape(.rect)
    }
}
