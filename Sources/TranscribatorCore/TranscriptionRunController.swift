import Darwin
import Foundation
import Observation

public struct MediaSource {
    public let url: URL
    public let isBatch: Bool
    public let files: [URL]

    var defaultOutputFolder: URL {
        let directory = isBatch ? url : url.deletingLastPathComponent()
        return directory.appending(path: "Transcripts", directoryHint: .isDirectory)
    }

    private static let mediaExtensions: Set<String> = [
        "aac", "ac3", "aif", "aifc", "aiff", "alac", "amr", "ape", "caf", "eac3", "flac",
        "m4a", "m4b", "mka", "mp2", "mp3", "oga", "ogg", "opus", "wav", "wma",
        "3gp", "asf", "avi", "flv", "m2ts", "m4v", "mkv", "mov", "mp4", "mpeg",
        "mpg", "mts", "ogv", "vob", "webm", "wmv",
    ]

    static func supports(_ file: URL) -> Bool {
        guard mediaExtensions.contains(file.pathExtension.lowercased()) else { return false }
        let values = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
        return values?.isRegularFile == true
    }
}

public struct RunIssue: Identifiable {
    public let id = UUID()
    public let filename: String
    public let reason: String
    public let technicalDetails: String?
}

public struct ExportOptions: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let perFile = Self(rawValue: 1 << 0)
    public static let combined = Self(rawValue: 1 << 1)
}

@MainActor
@Observable
public final class TranscriptionRunController {
    public enum Phase {
        case idle, running, finished, failed, stopped
    }

    public private(set) var source: MediaSource?
    public private(set) var phase: Phase = .idle
    public private(set) var currentFile: URL?
    public private(set) var completedCount = 0
    public private(set) var processedCount = 0
    public private(set) var waitingForWeights = false
    public private(set) var isStopping = false
    public private(set) var issues: [RunIssue] = []
    public private(set) var lastRunOutputFolder: URL?
    public private(set) var outputFolderOverride: URL?
    public var model: WhisperModel = .turbo
    public var exports: ExportOptions = .perFile
    public var languageCode: String? {
        didSet { preferences.set(languageCode, forKey: Self.languagePreference) }
    }

    private static let languagePreference = "TranscriptionLanguage"
    private let whisper: any Whisper
    private let preferences: UserDefaults
    @ObservationIgnored private var operation: Task<Void, Never>?

    public init(whisper: any Whisper, preferences: UserDefaults = .standard) {
        self.whisper = whisper
        self.preferences = preferences
        languageCode = preferences.string(forKey: Self.languagePreference)
    }

    public var outputFolder: URL? { outputFolderOverride ?? source?.defaultOutputFolder }

    public var canStart: Bool {
        guard phase != .running, let source, !source.files.isEmpty else { return false }
        return model.supports(languageCode: languageCode) && (!source.isBatch || !exports.isEmpty)
    }

    public func selectFile(_ url: URL) throws {
        guard phase != .running else { return }
        guard MediaSource.supports(url) else {
            throw SourceError.unsupportedFile
        }
        source = MediaSource(url: url, isBatch: false, files: [url])
        outputFolderOverride = nil
        reset()
    }

    public func selectFolder(_ url: URL) throws {
        guard phase != .running else { return }
        let contents = try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        let files = contents.filter(MediaSource.supports).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        source = MediaSource(url: url, isBatch: true, files: files)
        outputFolderOverride = nil
        reset()
    }

    public func selectOutputFolder(_ url: URL?) {
        guard phase != .running else { return }
        outputFolderOverride = url
    }

    public func start() async {
        guard canStart, let source, let outputFolder else { return }
        reset()
        phase = .running
        let settings = WhisperSettings(languageCode: languageCode, model: model)
        let selectedExports = source.isBatch ? exports : .perFile
        let worker = Task {
            await process(source, into: outputFolder, settings: settings, exports: selectedExports)
            operation = nil
        }
        operation = worker
        await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    public func stop() {
        guard let operation else { return }
        isStopping = true
        operation.cancel()
    }

    private func process(
        _ source: MediaSource, into outputFolder: URL, settings: WhisperSettings, exports selectedExports: ExportOptions
    ) async {
        defer {
            currentFile = nil
            waitingForWeights = false
            isStopping = false
        }
        guard !Task.isCancelled else {
            phase = .stopped
            return
        }
        do {
            try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        } catch {
            appendIssue(for: outputFolder, error: error)
            phase = .failed
            return
        }

        var sections: [String] = []
        for file in source.files {
            if Task.isCancelled { break }
            currentFile = file
            waitingForWeights = whisper.needsWeights(for: settings.model)
            do {
                let transcript = try await whisper.transcribe(file, settings: settings)
                try Task.checkCancellation()
                completedCount += 1
                if selectedExports.contains(.combined) {
                    sections.append("\(file.lastPathComponent)\n\n\(transcript.trimmingCharacters(in: .newlines))")
                }
                if selectedExports.contains(.perFile) {
                    do {
                        try save(transcript, as: file.deletingPathExtension().lastPathComponent, in: outputFolder)
                        lastRunOutputFolder = outputFolder
                    } catch {
                        appendIssue(for: file, error: error)
                    }
                }
            } catch {
                if Task.isCancelled { break }
                appendIssue(for: file, error: error)
            }
            processedCount += 1
        }
        let stopped = Task.isCancelled
        if !sections.isEmpty {
            let basename = stopped ? "Расшифровки (частичный)" : "Расшифровки"
            do {
                try save(sections.joined(separator: "\n\n") + "\n", as: basename, in: outputFolder)
                lastRunOutputFolder = outputFolder
            } catch {
                appendIssue(for: outputFolder.appending(path: "\(basename).txt"), error: error)
            }
        }
        phase = stopped ? .stopped : (lastRunOutputFolder == nil ? .failed : .finished)
    }

    private func reset() {
        phase = .idle
        completedCount = 0
        processedCount = 0
        issues = []
        lastRunOutputFolder = nil
    }

    private func appendIssue(for file: URL, error: any Error) {
        issues.append(RunIssue(
            filename: file.lastPathComponent,
            reason: error.localizedDescription,
            technicalDetails: (error as? WhisperError)?.technicalDetails
        ))
    }

    private func save(_ text: String, as basename: String, in folder: URL) throws {
        let data = Data(text.utf8)
        let filenameLimit = pathconf(folder.path, _PC_NAME_MAX)
        var stem = basename
        var number = 1
        while true {
            let suffix = number == 1 ? ".txt" : " (\(number)).txt"
            while filenameLimit > 0, !stem.isEmpty, stem.utf8.count + suffix.utf8.count > filenameLimit {
                stem.removeLast()
            }
            let file = folder.appending(path: stem + suffix, directoryHint: .notDirectory)
            do {
                try data.write(to: file, options: .withoutOverwriting)
                return
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
    }
}

private enum SourceError: LocalizedError {
    case unsupportedFile

    var errorDescription: String? { "Выберите существующий аудио- или видеофайл." }
}
