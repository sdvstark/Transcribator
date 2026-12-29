import AppKit
import SwiftUI
import TranscribatorCore

@main
struct TranscribatorApp: App {
    @NSApplicationDelegateAdaptor(TranscribatorDelegate.self) private var delegate

    var body: some Scene {
        Window("Transcribator", id: "transcribator") {
            RunView(run: delegate.run, start: delegate.start)
                .frame(minWidth: 780, minHeight: 480)
        }
        .defaultSize(width: 880, height: 540)
    }
}

@MainActor
final class TranscribatorDelegate: NSObject, NSApplicationDelegate {
    let run = TranscriptionRunController(whisper: WhisperCLI())
    private var activeRun: Task<Void, Never>?

    func start() {
        guard run.canStart, activeRun == nil else { return }
        activeRun = Task {
            await run.start()
            activeRun = nil
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let activeRun else { return .terminateNow }
        run.stop()
        activeRun.cancel()
        Task {
            await activeRun.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct RunView: View {
    @Bindable var run: TranscriptionRunController
    let start: () -> Void
    @State private var alertMessage = ""
    @State private var showingAlert = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ScrollView {
                    settings
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 420)
                Divider()
                ScrollView {
                    status
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(.background.secondary)
            }
            Divider()
            actions
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .alert("Не удалось выполнить действие", isPresented: $showingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Источник").font(.headline)
                HStack {
                    Button("Выбрать файл…") { chooseSource(folder: false) }
                    Button("Выбрать папку…") { chooseSource(folder: true) }
                }
                if let source = run.source {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(source.url.lastPathComponent, systemImage: source.isBatch ? "folder" : "waveform")
                            .fontWeight(.medium)
                            .lineLimit(2)
                        pathLabel(source.url)
                        if source.isBatch {
                            if source.files.isEmpty {
                                Text("В папке нет поддерживаемых аудио- и видеофайлов.")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Файлов в пакете: \(source.files.count)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Распознавание").font(.headline)
                LabeledContent("Язык") {
                    Picker("Язык", selection: $run.languageCode) {
                        Text("Авто").tag(nil as String?)
                        ForEach(TranscriptionLanguage.options) { language in
                            Text(language.name).tag(Optional(language.code))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 175)
                }
                LabeledContent("Модель Whisper") {
                    Picker("Модель Whisper", selection: $run.model) {
                        ForEach(WhisperModel.allCases) { model in
                            Text(model.rawValue).tag(model)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 175)
                }
                if !run.model.supports(languageCode: run.languageCode) {
                    Text("Кантонский язык доступен с моделью turbo.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("Выгрузка").font(.headline)
                if run.source?.isBatch == true {
                    Toggle("Отдельный TXT для каждого файла", isOn: exportOption(.perFile))
                    Toggle("Общий TXT для пакета", isOn: exportOption(.combined))
                    if run.exports.isEmpty {
                        Text("Выберите хотя бы один вид выгрузки.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Отдельный TXT для файла").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Папка результатов").fontWeight(.medium)
                    if let folder = run.outputFolder {
                        pathLabel(folder)
                    } else {
                        Text("Появится после выбора источника.").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Изменить…", action: chooseOutputFolder)
                        if run.outputFolderOverride != nil {
                            Button("По умолчанию") { run.selectOutputFolder(nil) }
                        }
                    }
                    .disabled(run.source == nil)
                }
                .padding(.top, 4)
            }
        }
        .disabled(run.phase == .running)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Ход обработки").font(.headline)
            if run.phase == .idle {
                Text(run.canStart ? "Готово к запуску" : "Ожидание")
                    .foregroundStyle(.secondary)
            } else {
                Label(phasePresentation.title, systemImage: phasePresentation.symbol).font(.title3.weight(.medium))
                if let source = run.source, !source.files.isEmpty {
                    ProgressView(value: Double(run.processedCount), total: Double(source.files.count))
                        .accessibilityLabel("Обработано файлов")
                    Text("Готово: \(run.completedCount) из \(source.files.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if let current = run.currentFile {
                    Text(current.lastPathComponent)
                        .lineLimit(2)
                        .help(current.path)
                }
                if run.waitingForWeights && !run.isStopping {
                    Label("Первое использование модели включает загрузку её весов.", systemImage: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            if !run.issues.isEmpty {
                Divider()
                Text("Ошибки").font(.headline)
                ForEach(run.issues) { issue in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(issue.filename).fontWeight(.medium)
                        Text(issue.reason)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let details = issue.technicalDetails {
                            DisclosureGroup("Диагностика Whisper") {
                                Text(details)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var actions: some View {
        HStack {
            Button(action: openResults) {
                Label("Открыть папку результатов", systemImage: "folder")
            }
            .disabled(run.lastRunOutputFolder == nil)
            Spacer()
            if run.phase == .running {
                Button("Остановить", action: run.stop)
                    .disabled(run.isStopping)
            } else {
                Button("Запустить", action: start)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!run.canStart)
            }
        }
    }

    private var phasePresentation: (title: String, symbol: String) {
        switch run.phase {
        case .idle: ("Ожидание", "circle")
        case .running: (run.isStopping ? "Остановка…" : "В работе", "waveform")
        case .finished:
            run.issues.isEmpty ? ("Готово", "checkmark.circle") : ("Завершено с ошибками", "exclamationmark.circle")
        case .failed: ("Не удалось завершить обработку", "exclamationmark.circle")
        case .stopped: ("Остановлено", "stop.circle")
        }
    }

    private func pathLabel(_ url: URL) -> some View {
        Text(url.path)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.middle)
            .help(url.path)
            .textSelection(.enabled)
    }

    private func exportOption(_ option: ExportOptions) -> Binding<Bool> {
        Binding {
            run.exports.contains(option)
        } set: { enabled in
            if enabled { run.exports.insert(option) } else { run.exports.remove(option) }
        }
    }

    private func chooseSource(folder: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        panel.prompt = "Выбрать"
        panel.message = folder ? "Выберите папку с записями." : "Выберите аудио- или видеофайл."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if folder { try run.selectFolder(url) } else { try run.selectFile(url) }
        } catch {
            notify(error.localizedDescription)
        }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Выбрать"
        panel.message = "Выберите папку для TXT."
        panel.directoryURL = run.outputFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run.selectOutputFolder(url)
    }

    private func openResults() {
        guard let folder = run.lastRunOutputFolder else { return }
        if !NSWorkspace.shared.open(folder) {
            notify("Не удалось открыть папку \(folder.path).")
        }
    }

    private func notify(_ message: String) {
        alertMessage = message
        showingAlert = true
    }
}

private struct TranscriptionLanguage: Identifiable {
    let code: String
    let name: String

    var id: String { code }

    // Language codes accepted by the OpenAI Whisper CLI. Display names follow the app's locale.
    static let options: [Self] = {
        let codes = """
        af am ar as az ba be bg bn bo br bs ca cs cy da de el en es et eu fa fi fo fr gl gu ha haw
        he hi hr ht hu hy id is it ja jw ka kk km kn ko la lb ln lo lt lv mg mi mk ml mn mr ms mt
        my ne nl nn no oc pa pl ps pt ro ru sa sd si sk sl sn so sq sr su sv sw ta te tg th tk tl
        tr tt uk ur uz vi yi yo yue zh
        """
        let locale = Locale(identifier: "ru")
        return codes.split(whereSeparator: \.isWhitespace).map { entry in
            let code = String(entry)
            let name = locale.localizedString(forLanguageCode: code == "jw" ? "jv" : code) ?? code
            return Self(code: code, name: name.capitalized(with: locale))
        }.sorted { $0.name.compare($1.name, options: [], locale: locale) == .orderedAscending }
    }()
}
