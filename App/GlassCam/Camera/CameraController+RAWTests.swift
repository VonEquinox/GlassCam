import Foundation
import Capture
import F5
import ImagingCore

extension CameraController {
    @MainActor
    func recordBayerSamples() async throws -> URL {
        let reservation = try await reserveMainForTest()
        defer { releaseCaptureReservation(reservation) }
        let photo: CapturedCameraPhoto = try await withCheckedThrowingContinuation { continuation in
            capturePhoto(reservation: reservation,quality: .f5,f5Purpose: "probe") { continuation.resume(with: $0) }
        }
        guard let source = photo.burst as? F5BurstSource, source.manifest.frames.count == 11 else {
            throw F5Failure(.frameMissing,"The eleven-frame RAW set is incomplete.")
        }
        return source.directory
    }

    @MainActor
    func recordN7V5(id: UUID, recipe: ProcessingRecipe,
                    onStatus: @escaping @MainActor (String) -> Void) async throws -> N7V5RecordResult {
        let reservation = try await reserveMainForTest()
        defer { releaseCaptureReservation(reservation) }
        let output = ExportSettings.camera24(framing: currentFraming)
        let snapshot = CaptureSnapshot(recipe: recipe, output: output, quality: .balanced,
            archiveF5RAW: true, rawArchiveID: id)
        onStatus(String(localized: "Capturing 7 RAW frames for N7V5…"))
        let photo: CapturedCameraPhoto = try await withCheckedThrowingContinuation { continuation in
            capturePhoto(reservation: reservation, quality: .balanced, snapshot: snapshot, f5Purpose: "n7v5") {
                continuation.resume(with: $0)
            }
        }
        guard let source = photo.burst as? F5BurstSource, source.manifest.frames.count == 7 else {
            throw F5Failure(.frameMissing, "The seven-frame N7V5 RAW set is incomplete.")
        }
        onStatus(String(localized: "Running N7V5 2× fusion…"))
        let resources = ColorResources(resourceDirectory: Bundle.main.resourceURL)
        let phaseForwarder = N7V5StatusForwarder(onStatus)
        let archive: N7V5ArchiveResult
        do {
            archive = try await Task.detached(priority: .userInitiated) {
                try N7V5ImagePipeline.fuseAndArchive(
                    source,
                    snapshot: snapshot,
                    resources: resources,
                    progress: { phase, _ in
                        Task { @MainActor in phaseForwarder.send(phase) }
                    }
                )
            }.value
        } catch {
            phaseForwarder.stop()
            throw error
        }
        phaseForwarder.stop()
        onStatus(String(localized: "Saving N7V5 result to Photos…"))
        let savedToPhotos = await saveN7V5HEIFToPhotos(from: archive.heifURL)
        return N7V5RecordResult(directory: CaptureRAWStore.directory(id: id), savedToPhotos: savedToPhotos)
    }

    @MainActor
    private func saveN7V5HEIFToPhotos(from heifURL: URL) async -> Bool {
        do {
            try await HEIFSaveDelivery.authorizePhotos()
            let temporary = try await Task.detached(priority: .userInitiated) {
                let file = TemporaryHEIFFile()
                try FileManager.default.copyItem(at: heifURL, to: file.url)
                return file
            }.value
            try await HEIFSaveDelivery.saveToPhotos(temporary)
            return true
        } catch {
            return false
        }
    }

    @MainActor
    func recordScene(id: UUID, recipe: ProcessingRecipe,
                     archiveInputs: Bool) async throws {
        let reservation = try await reserveMainForTest()
        defer { releaseCaptureReservation(reservation) }
        let output = ExportSettings.camera24(framing: currentFraming)
        let snapshot = CaptureSnapshot(recipe: recipe,output: output,quality: .balanced,
            archiveF5RAW: archiveInputs,rawArchiveID: id)
        let photo: CapturedCameraPhoto = try await withCheckedThrowingContinuation { continuation in
            capturePhoto(reservation: reservation,quality: .balanced,snapshot: snapshot,f5Purpose: "scene") {
                continuation.resume(with: $0)
            }
        }
        try await Task.detached(priority: .userInitiated) {
            guard let source = photo.burst as? F5BurstSource else { throw F5Failure(.frameMissing,"Balanced RAW is missing.") }
            _ = try F5CaptureFormat.archiveRAW(source,snapshot: snapshot)
            // Keep the inputs until the merged archive is durable.
            if !archiveInputs { try? FileManager.default.removeItem(at: source.directory) }
        }.value
    }
}

@MainActor
private final class N7V5StatusForwarder {
    private var active = true
    private let handler: @MainActor (String) -> Void
    init(_ handler: @escaping @MainActor (String) -> Void) { self.handler = handler }
    func send(_ status: String) {
        guard active else { return }
        handler(status)
    }
    func stop() { active = false }
}
