import Foundation
import Testing
import TranscribatorCore

@MainActor
struct WhisperCLITests {
    @Test
    func exitZeroWithoutACompleteTranscriptReportsAnErrorAndContinues() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for filename in ["1 recording.mp4", "2 broken.wav", "3 incomplete.wav", "10 recording.m4a"] {
            _ = try fixture.mediaFile(filename)
        }
        let existing = try fixture.mediaFile("Transcripts/2 broken.txt")
        try "Предыдущая версия\n".write(to: existing, atomically: true, encoding: .utf8)

        let whisper = try makeCLI(in: fixture, script: #"""
        media=$1
        shift
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --output_dir) output=$2 ;;
                --output_format) format=$2 ;;
                --model) model=$2 ;;
                --task) task=$2 ;;
                --language) exit 2 ;;
            esac
            shift 2
        done
        [ "$format" = txt ] && [ "$model" = turbo ] && [ "$task" = transcribe ] || exit 2
        name=${media##*/}
        case "$media" in
            *broken*) printf 'Skipping %s due to RuntimeError: Failed to load audio: damaged media\n' "$media" ;;
            *incomplete*)
                printf 'Частичная запись\n' > "$output/${name%.*}.txt"
                printf 'Skipping %s due to OSError: write failed\n' "$media"
                ;;
            *) printf 'Свежий текст\n' > "$output/${name%.*}.txt" ;;
        esac
        """#)
        let run = TranscriptionRunController(whisper: whisper, preferences: fixture.preferences)
        try run.selectFile(fixture.root.appending(path: "2 broken.wav"))
        await run.start()
        #expect(run.phase == .failed)
        #expect(run.issues.first?.filename == "2 broken.wav")
        #expect(run.issues.first?.reason == "FFmpeg не смог прочитать звуковую дорожку.")
        #expect(run.issues.first?.technicalDetails?.contains("damaged media") == true)
        #expect(try fixture.read("Transcripts/2 broken.txt") == "Предыдущая версия\n")

        try run.selectFolder(fixture.root)
        run.exports = [.perFile, .combined]
        await run.start()

        #expect(run.phase == .finished)
        #expect(run.completedCount == 2)
        #expect(run.issues.map(\.filename) == ["2 broken.wav", "3 incomplete.wav"])
        #expect(run.issues.first?.reason == "FFmpeg не смог прочитать звуковую дорожку.")
        #expect(run.issues.last?.technicalDetails?.contains("write failed") == true)
        #expect(try fixture.read("Transcripts/2 broken.txt") == "Предыдущая версия\n")
        #expect(!fixture.exists("Transcripts/2 broken (2).txt"))
        #expect(!fixture.exists("Transcripts/3 incomplete.txt"))
        #expect(try fixture.read("Transcripts/Расшифровки.txt")
                == "1 recording.mp4\n\nСвежий текст\n\n10 recording.m4a\n\nСвежий текст\n")
    }

    @Test
    func stoppingTheCLIAlsoStopsItsDecoder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let file = try fixture.mediaFile("clip.mp4")
        // A stopped model download can leave a short checkpoint in Whisper's cache.
        let checkpoint = try fixture.mediaFile("cache/whisper/small.pt")
        try Data([0, 1, 2, 3]).write(to: checkpoint)
        let whisper = try makeCLI(in: fixture, script: #"""
        mkdir -p "$XDG_CACHE_HOME"
        (
            /bin/sleep 1
            printf 'still running' > "$XDG_CACHE_HOME/decoder-finished"
        ) &
        printf 'started' > "$XDG_CACHE_HOME/decoder-started"
        wait
        """#)
        let run = TranscriptionRunController(whisper: whisper, preferences: fixture.preferences)
        try run.selectFile(file)
        run.model = .small
        let operation = Task { await run.start() }
        defer { run.stop() }
        for _ in 0..<100 {
            if fixture.exists("cache/decoder-started") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(fixture.exists("cache/decoder-started"))
        #expect(run.waitingForWeights)

        run.stop()
        await operation.value
        #expect(run.phase == .stopped)
        #expect(run.issues.isEmpty)
        #expect(run.lastRunOutputFolder == nil)
        try await Task.sleep(for: .seconds(1))
        #expect(!fixture.exists("cache/decoder-finished"))
    }

    private func makeCLI(in fixture: Fixture, script: String) throws -> WhisperCLI {
        let shadow = fixture.root.appending(path: "shadow", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shadow.appending(path: "whisper"), withIntermediateDirectories: true)
        for (name, body) in [("whisper", script), ("ffmpeg", "exit 0")] {
            let executable = try fixture.mediaFile("bin/\(name)")
            try ("#!/bin/sh\n" + body + "\n").write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        return WhisperCLI(environment: [
            "PATH": [shadow.path, fixture.root.appending(path: "bin").path].joined(separator: ":"),
            "XDG_CACHE_HOME": fixture.root.appending(path: "cache").path,
        ])
    }
}
