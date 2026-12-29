import Foundation
import Testing
import TranscribatorCore

@MainActor
struct WhisperCLITests {
    @Test
    func exitZeroWithoutThisRunsTranscriptReportsAnErrorAndContinues() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for filename in ["1 recording.mp4", "2 broken.wav", "10 recording.m4a"] {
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
        case "$media" in
            *broken*) printf 'Skipping %s due to RuntimeError: damaged media\n' "$media" ;;
            *) name=${media##*/}; printf 'Свежий текст\n' > "$output/${name%.*}.txt" ;;
        esac
        """#)
        let run = TranscriptionRun(whisper: whisper, preferences: fixture.preferences)
        try run.selectFolder(fixture.root)
        run.exports = [.perFile, .combined]
        await run.start()

        #expect(run.phase == .finished)
        #expect(run.completedCount == 2)
        #expect(run.issues.map(\.filename) == ["2 broken.wav"])
        #expect(run.issues.first?.reason.contains("damaged media") == true)
        #expect(try fixture.read("Transcripts/2 broken.txt") == "Предыдущая версия\n")
        #expect(!fixture.exists("Transcripts/2 broken (2).txt"))
        #expect(try fixture.read("Transcripts/Расшифровки.txt")
                == "1 recording.mp4\n\nСвежий текст\n\n10 recording.m4a\n\nСвежий текст\n")
    }

    @Test
    func stoppingTheCLIAlsoStopsItsDecoder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let file = try fixture.mediaFile("clip.mp4")
        let whisper = try makeCLI(in: fixture, script: #"""
        mkdir -p "$XDG_CACHE_HOME"
        (
            /bin/sleep 1
            printf 'still running' > "$XDG_CACHE_HOME/decoder-finished"
        ) &
        printf 'started' > "$XDG_CACHE_HOME/decoder-started"
        wait
        """#)
        let run = TranscriptionRun(whisper: whisper, preferences: fixture.preferences)
        try run.selectFile(file)
        let operation = Task { await run.start() }
        defer { run.stop() }
        for _ in 0..<100 {
            if fixture.exists("cache/decoder-started") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(fixture.exists("cache/decoder-started"))

        run.stop()
        await operation.value
        #expect(run.phase == .stopped)
        #expect(run.issues.isEmpty)
        #expect(run.resultFolder == nil)
        try await Task.sleep(for: .seconds(1))
        #expect(!fixture.exists("cache/decoder-finished"))
    }

    private func makeCLI(in fixture: Fixture, script: String) throws -> WhisperCLI {
        for (name, body) in [("whisper", script), ("ffmpeg", "exit 0")] {
            let executable = try fixture.mediaFile("bin/\(name)")
            try ("#!/bin/sh\n" + body + "\n").write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        return WhisperCLI(environment: [
            "PATH": fixture.root.appending(path: "bin").path,
            "XDG_CACHE_HOME": fixture.root.appending(path: "cache").path,
        ])
    }
}
