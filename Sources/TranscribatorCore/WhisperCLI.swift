import Darwin
import Foundation

public struct WhisperCLI: Whisper {
    private let environment: [String: String]
    private let searchPaths: [String]
    private let modelFolder: URL

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inheritedPaths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        // Finder launches apps with a shorter PATH than an interactive shell.
        let searchPaths = inheritedPaths.filter { $0.hasPrefix("/") } + [
            "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", home.appending(path: ".local/bin").path,
            "/usr/bin", "/bin",
        ]
        self.searchPaths = searchPaths
        self.environment = environment.merging([
            "PATH": searchPaths.joined(separator: ":"),
            "PYTHONUTF8": "1",
        ]) { _, value in value }

        let cache = environment["XDG_CACHE_HOME"].flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        } ?? home.appending(path: ".cache", directoryHint: .isDirectory)
        modelFolder = cache.appending(path: "whisper", directoryHint: .isDirectory)
    }

    public func needsWeights(for model: WhisperModel) -> Bool {
        let filename = model == .turbo ? "large-v3-turbo.pt" : "small.pt"
        let file = modelFolder.appending(path: filename, directoryHint: .notDirectory)
        return !FileManager.default.isReadableFile(atPath: file.path)
    }

    public func transcribe(_ file: URL, settings: WhisperSettings) async throws -> String {
        let executable = try findExecutable("whisper")
        _ = try findExecutable("ffmpeg")

        let scratch = FileManager.default.temporaryDirectory.appending(
            path: "Transcribator-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(
            at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: scratch) }

        let log = scratch.appending(path: "whisper.log", directoryHint: .notDirectory)
        try Data().write(to: log)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }

        let process = Process()
        process.executableURL = executable
        process.environment = environment
        process.arguments = [
            file.path,
            "--model", settings.model.rawValue,
            "--model_dir", modelFolder.path,
            "--output_dir", scratch.path,
            "--output_format", "txt",
            "--task", "transcribe",
            "--verbose", "False",
        ]
        if let languageCode = settings.languageCode {
            process.arguments?.append(contentsOf: ["--language", languageCode])
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle

        let status = try await WhisperProcess(process).run()
        let transcript = scratch.appending(path: file.deletingPathExtension().lastPathComponent + ".txt")
        if status == 0, FileManager.default.fileExists(atPath: transcript.path) {
            return try String(contentsOf: transcript, encoding: .utf8)
        }

        throw WhisperError.transcriptionFailed(status, diagnostic(from: log, for: file))
    }

    private func findExecutable(_ name: String) throws -> URL {
        for path in searchPaths {
            let executable = URL(fileURLWithPath: path, isDirectory: true).appending(path: name)
            if FileManager.default.isExecutableFile(atPath: executable.path),
               !executable.hasDirectoryPath {
                return executable
            }
        }
        throw WhisperError.missingDependency(name)
    }

    private func diagnostic(from log: URL, for file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }

        guard let size = try? handle.seekToEnd() else { return "" }
        let tailSize: UInt64 = 8192
        do {
            try handle.seek(toOffset: size > tailSize ? size - tailSize : 0)
            let text = String(decoding: try handle.read(upToCount: Int(tailSize)) ?? Data(), as: UTF8.self)
            let marker = "Skipping \(file.path) due to "
            let detail = text.range(of: marker, options: .backwards)
                .map { text[$0.upperBound...] } ?? text[...]
            let lines = detail.split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
            return String(lines.suffix(1600))
        } catch {
            return ""
        }
    }
}

@MainActor
private final class WhisperProcess {
    private let process: Process

    init(_ process: Process) { self.process = process }

    func run() async throws -> Int32 {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let status = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            try Task.checkCancellation()
            return status
        } onCancel: {
            Task { @MainActor in self.kill() }
        }
    }

    private func kill() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        // Process gives the CLI its own group. Stopping it also stops an active FFmpeg decoder.
        let target = getpgid(pid) == pid ? -pid : pid
        Darwin.kill(target, SIGKILL)
    }
}

private enum WhisperError: LocalizedError {
    case missingDependency(String)
    case transcriptionFailed(Int32, String)

    var errorDescription: String? {
        switch self {
        case .missingDependency(let name):
            return "Не удалось найти \(name). Проверьте локальную установку Whisper и FFmpeg."
        case .transcriptionFailed(let status, let detail):
            let message = status == 0
                ? "Whisper не создал TXT для этой записи."
                : "Whisper завершился с кодом \(status)."
            return detail.isEmpty ? message : "\(message)\n\(detail)"
        }
    }
}
