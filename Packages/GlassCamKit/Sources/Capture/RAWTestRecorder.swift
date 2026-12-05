import Foundation
import Combine
import ImagingCore

public struct N7V5RecordResult: Equatable, Sendable {
    public let directory: URL
    public let savedToPhotos: Bool
    public init(directory: URL, savedToPhotos: Bool) {
        self.directory = directory
        self.savedToPhotos = savedToPhotos
    }
}

/// One test action owns admission until its samples, Balanced scene, or N7V5
/// capture finishes.
@MainActor
public final class RAWTestRecorder: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var status = ""
    @Published public private(set) var directory: URL?
    private let rawDirectory: (UUID) -> URL
    private var activeAttempt: UUID?
    private var task: Task<Void, Never>?

    public init() {
        self.rawDirectory = CaptureRAWStore.directory(id:)
    }

    package init(rawDirectory: @escaping (UUID) -> URL) {
        self.rawDirectory = rawDirectory
    }

    @discardableResult
    public func recordSamples(_ capture: @escaping @MainActor () async throws -> URL) -> Bool {
        guard !isRecording else { return false }
        let attempt = UUID()
        activeAttempt = attempt
        isRecording = true; directory = nil; status = String(localized: "Recording 11 RAW samples…")
        task = Task {
            do { directory = try await capture(); status = String(localized: "11 RAW samples saved.") }
            catch { status = error.localizedDescription }
            isRecording = false; activeAttempt = nil; task = nil
        }
        return true
    }

    @discardableResult
    public func recordScene(_ capture: @escaping @MainActor (UUID) async throws -> Void) -> Bool {
        guard !isRecording else { return false }
        let id = UUID()
        activeAttempt = id
        isRecording = true; directory = nil; status = String(localized: "Recording scene · Balanced…")
        task = Task {
            do {
                try await capture(id)
                directory = rawDirectory(id)
                status = String(localized: "Balanced scene files saved.")
            } catch {
                let saved = rawDirectory(id)
                if FileManager.default.fileExists(atPath: saved.path) { directory = saved }
                status = error.localizedDescription
            }
            isRecording = false; activeAttempt = nil; task = nil
        }
        return true
    }

    @discardableResult
    public func recordN7V5(
        _ capture: @escaping @MainActor (UUID, @escaping @MainActor (String) -> Void) async throws -> N7V5RecordResult
    ) -> Bool {
        guard !isRecording else { return false }
        let id = UUID()
        activeAttempt = id
        isRecording = true; directory = nil; status = String(localized: "Capturing 7 RAW frames for N7V5…")
        let updateStatus: @MainActor (String) -> Void = { [weak self] message in
            guard let self, self.isRecording, self.activeAttempt == id, !message.isEmpty else { return }
            self.status = message
        }
        task = Task {
            do {
                let result = try await capture(id, updateStatus)
                directory = result.directory
                status = result.savedToPhotos
                    ? String(localized: "7 RAW frames and N7V5 result saved (Photos & Files).")
                    : String(localized: "7 RAW frames and N7V5 result saved to Files.")
            } catch {
                let saved = rawDirectory(id)
                if FileManager.default.fileExists(atPath: saved.path) { directory = saved }
                status = error.localizedDescription
            }
            isRecording = false; activeAttempt = nil; task = nil
        }
        return true
    }
}
