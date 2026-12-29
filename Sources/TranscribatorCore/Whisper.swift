import Foundation

public enum WhisperModel: String, CaseIterable, Identifiable, Sendable {
    case turbo, small

    public var id: String { rawValue }

    public func supports(languageCode: String?) -> Bool {
        // Small has the original 99 language tokens. The turbo checkpoint also has Cantonese.
        self != .small || languageCode != "yue"
    }
}

public struct WhisperSettings: Equatable, Sendable {
    public var languageCode: String?
    public var model: WhisperModel

    public init(languageCode: String? = nil, model: WhisperModel = .turbo) {
        self.languageCode = languageCode
        self.model = model
    }
}

@MainActor
public protocol Whisper {
    func needsWeights(for model: WhisperModel) -> Bool
    func transcribe(_ file: URL, settings: WhisperSettings) async throws -> String
}
