import Foundation
import Testing
import TranscribatorCore

@MainActor
struct TranscriptionRunTests {
    @Test(arguments: ["interview.wav", "interview.mp4"])
    func singleMediaFileCreatesAnExportAndKeepsExistingExports(filename: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let source = try fixture.mediaFile(filename)
        let run = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)

        try run.selectFile(source)
        #expect(run.source?.files == [source])
        let output = try #require(run.outputFolder)
        #expect(output == fixture.root.appending(path: "Transcripts", directoryHint: .isDirectory))

        await run.start()
        #expect(run.phase == .finished)
        #expect(run.completedCount == 1)
        #expect(try fixture.read("Transcripts/interview.txt") == "Расшифровка \(filename)\n")

        fixture.whisper.transcribeFile = { _, _ in "Повторная расшифровка\n" }
        await run.start()
        #expect(try fixture.read("Transcripts/interview.txt") == "Расшифровка \(filename)\n")
        #expect(try fixture.read("Transcripts/interview (2).txt") == "Повторная расшифровка\n")
    }

    @Test
    func aRepeatedRunFitsTheNumberWithinTheFilenameLimit() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let stem = String(repeating: "a", count: 251)
        let file = try fixture.mediaFile(stem + ".wav")
        let run = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)
        try run.selectFile(file)
        await run.start()
        fixture.whisper.transcribeFile = { _, _ in "Повторная расшифровка\n" }
        await run.start()
        #expect(run.phase == .finished)
        #expect(fixture.exists("Transcripts/\(stem).txt"))
        #expect(try fixture.read("Transcripts/\(stem.prefix(247)) (2).txt") == "Повторная расшифровка\n")
    }

    @Test
    func batchWritesSuccessfulTopLevelMediaDespiteAFileFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.mediaFile("01-session.aac")
        let broken = try fixture.mediaFile("02-broken.mp4")
        let last = try fixture.mediaFile("03-session.WAV")
        _ = try fixture.mediaFile("03-session.mov")
        _ = try fixture.mediaFile("hidden.mp4/nested.mp4")
        _ = try fixture.mediaFile("notes.md")
        let run = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)
        fixture.whisper.transcribeFile = { [weak run] url, _ in
            #expect(run?.currentFile == url)
            if url.lastPathComponent == broken.lastPathComponent {
                #expect(run?.completedCount == 1)
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Повреждённый файл"])
            }
            if url.lastPathComponent == last.lastPathComponent {
                #expect(run?.issues.first?.filename == broken.lastPathComponent)
            }
            return "\(url.lastPathComponent)\n"
        }

        try run.selectFolder(fixture.root)
        #expect(run.source?.files.count == 4)
        #expect(run.source?.files.first?.lastPathComponent == first.lastPathComponent)
        await run.start()

        #expect(run.phase == .finished)
        #expect(run.completedCount == 3)
        #expect(run.processedCount == 4)
        #expect(run.issues.map(\.filename) == ["02-broken.mp4"])
        #expect(run.issues.map(\.reason) == ["Повреждённый файл"])
        #expect(try fixture.read("Transcripts/01-session.txt") == "01-session.aac\n")
        #expect(try fixture.read("Transcripts/03-session.txt") == "03-session.mov\n")
        #expect(try fixture.read("Transcripts/03-session (2).txt") == "03-session.WAV\n")
    }

    @Test
    func aRememberedLanguageAndSelectedModelApplyToEveryFileInTheChosenDestination() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        _ = try fixture.mediaFile("one.m4a")
        _ = try fixture.mediaFile("two.mov")
        let destination = fixture.root.appending(path: "Destination", directoryHint: .isDirectory)
        let run = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)
        try run.selectFolder(fixture.root)
        var settings: [WhisperSettings] = []
        fixture.whisper.transcribeFile = { [weak run] _, configuration in
            settings.append(configuration)
            #expect(run?.waitingForWeights == (configuration.model == .small))
            return "Текст\n"
        }
        await run.start()
        #expect(settings == [WhisperSettings(), WhisperSettings()])

        run.languageCode = "ru"
        let reopened = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)
        #expect(reopened.languageCode == "ru")
        try reopened.selectFolder(fixture.root)
        reopened.model = .small
        reopened.selectOutputFolder(destination)
        fixture.whisper.weightsMissing = true
        fixture.whisper.transcribeFile = { [weak reopened] _, configuration in
            settings.append(configuration)
            #expect(reopened?.waitingForWeights == true)
            return "Другой текст\n"
        }
        await reopened.start()
        #expect(reopened.lastRunOutputFolder == destination)
        #expect(settings.suffix(2) == [WhisperSettings(languageCode: "ru", model: .small),
                                      WhisperSettings(languageCode: "ru", model: .small)])
        #expect(try fixture.read("Destination/one.txt") == "Другой текст\n")
        #expect(try fixture.read("Destination/two.txt") == "Другой текст\n")

        reopened.languageCode = "yue"
        #expect(!reopened.canStart)
        reopened.model = .turbo
        #expect(reopened.canStart)

        reopened.languageCode = nil
        let reset = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)
        #expect(reset.languageCode == nil)
    }

    @Test(arguments: [ExportOptions.perFile, .combined, [.perFile, .combined]])
    func selectedExportsUseTheSameSuccessfulTranscriptsInNaturalOrder(mode: ExportOptions) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for filename in ["10.mp4", "3.m4a", "2.mp4"] { _ = try fixture.mediaFile(filename) }
        let original = try fixture.mediaFile("Transcripts/Расшифровки.txt")
        try "Старый текст\n".write(to: original, atomically: true, encoding: .utf8)

        var attempts: [String] = []
        fixture.whisper.transcribeFile = { url, _ in
            let filename = url.lastPathComponent
            attempts.append(filename)
            if filename == "3.m4a" { throw CocoaError(.fileReadCorruptFile) }
            return filename == "2.mp4" ? "Второй\n" : "Десятый\n"
        }
        let run = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)
        try run.selectFolder(fixture.root)
        #expect(run.exports == .perFile)
        run.exports = []
        #expect(!run.canStart)
        run.exports = mode
        await run.start()

        #expect(attempts == ["2.mp4", "3.m4a", "10.mp4"])
        #expect(run.phase == .finished)
        #expect(run.completedCount == 2)
        #expect(try fixture.read("Transcripts/Расшифровки.txt") == "Старый текст\n")
        #expect(fixture.exists("Transcripts/2.txt") == mode.contains(.perFile))
        #expect(fixture.exists("Transcripts/10.txt") == mode.contains(.perFile))
        #expect(!fixture.exists("Transcripts/3.txt"))
        #expect(fixture.exists("Transcripts/Расшифровки (2).txt") == mode.contains(.combined))
        if mode.contains(.combined) {
            #expect(try fixture.read("Transcripts/Расшифровки (2).txt") == "2.mp4\n\nВторой\n\n10.mp4\n\nДесятый\n")
        }
    }

    @Test(arguments: [ExportOptions.perFile, .combined, [.perFile, .combined]])
    func stoppingKeepsOnlyFinishedTranscriptsInTheSelectedExports(mode: ExportOptions) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for filename in ["2.mp4", "10.m4a", "12.wav", "15.mov"] { _ = try fixture.mediaFile(filename) }
        let run = TranscriptionRunController(whisper: fixture.whisper, preferences: fixture.preferences)
        try run.selectFolder(fixture.root)
        run.exports = mode
        var attempts: [String] = []
        fixture.whisper.transcribeFile = { [weak run] url, _ in
            let filename = url.lastPathComponent
            attempts.append(filename)
            if filename == "12.wav" {
                #expect(run?.completedCount == 2)
                run?.stop()
                #expect(Task.isCancelled)
                return "Текст, вернувшийся после остановки\n"
            }
            return "\(filename) готов\n"
        }

        await run.start()

        #expect(run.phase == .stopped)
        #expect(run.completedCount == 2)
        #expect(run.currentFile == nil)
        #expect(run.issues.isEmpty)
        #expect(attempts == ["2.mp4", "10.m4a", "12.wav"])
        #expect(fixture.exists("Transcripts/2.txt") == mode.contains(.perFile))
        #expect(fixture.exists("Transcripts/10.txt") == mode.contains(.perFile))
        #expect(!fixture.exists("Transcripts/12.txt"))
        #expect(!fixture.exists("Transcripts/Расшифровки.txt"))
        #expect(fixture.exists("Transcripts/Расшифровки (частичный).txt") == mode.contains(.combined))
        if mode.contains(.combined) {
            #expect(try fixture.read("Transcripts/Расшифровки (частичный).txt")
                    == "2.mp4\n\n2.mp4 готов\n\n10.m4a\n\n10.m4a готов\n")
        }
    }
}

@MainActor
struct Fixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let preferenceSuite = UUID().uuidString
    let whisper = ControlledWhisper()

    var preferences: UserDefaults { UserDefaults(suiteName: preferenceSuite)! }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    func mediaFile(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        return url
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: path).path)
    }

    func cleanUp() {
        preferences.removePersistentDomain(forName: preferenceSuite)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
final class ControlledWhisper: Whisper {
    var transcribeFile: (URL, WhisperSettings) async throws -> String = { url, _ in
        "Расшифровка \(url.lastPathComponent)\n"
    }
    var weightsMissing = false

    func needsWeights(for model: WhisperModel) -> Bool {
        weightsMissing
    }

    func transcribe(_ file: URL, settings: WhisperSettings) async throws -> String {
        try await transcribeFile(file, settings)
    }
}
