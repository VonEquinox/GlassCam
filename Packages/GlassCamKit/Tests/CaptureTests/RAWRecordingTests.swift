import Testing
import Foundation
import Combine
import GlassCamTestSupport
@testable import Capture
@testable import ImagingCore

struct RAWArchiveTests {
    @Test func balancedArchive_retryReusesPublishedFiles() throws {
        let work = try TestDirectory(), id = UUID(), bytes = Data([1,2,3])
        let saved = try CaptureRAWStore.retain(id: id,quality: .balanced,sourceIdentity: "same",root: work.url) {
            try bytes.write(to: $0.appendingPathComponent("balanced-camera.dng"))
        }

        let retried = try CaptureRAWStore.retain(id: id,quality: .balanced,sourceIdentity: "same",root: work.url) { _ in
            throw WorkflowFailure()
        }

        #expect(retried == saved)
        #expect(try Data(contentsOf: retried.appendingPathComponent("balanced-camera.dng")) == bytes)
    }

    @Test func failedArchive_doesNotPublishIncompleteFiles() throws {
        let work = try TestDirectory(), id = UUID()

        #expect(throws: WorkflowFailure.self) {
            try CaptureRAWStore.retain(id: id,quality: .balanced,sourceIdentity: "known",root: work.url) { directory in
                try Data([1,2,3]).write(to: directory.appendingPathComponent("partial.dng"))
                throw WorkflowFailure()
            }
        }

        #expect(!FileManager.default.fileExists(atPath: work.url.appendingPathComponent(id.uuidString + "/balanced").path))
    }

    @Test func changedSource_doesNotOverwriteExistingArchive() throws {
        let work = try TestDirectory(), id = UUID()
        let target = try CaptureRAWStore.retain(id: id,quality: .balanced,sourceIdentity: "first",root: work.url) {
            try Data([1,2,3]).write(to: $0.appendingPathComponent("original.dng"))
        }

        #expect(throws: CaptureJournal.Failure.self) {
            try CaptureRAWStore.retain(id: id,quality: .balanced,sourceIdentity: "second",root: work.url) { _ in }
        }

        #expect(try Data(contentsOf: target.appendingPathComponent("original.dng")) == Data([1,2,3]))
    }

    @Test func storageUsageAndClear_removesArchivedRootsWithoutTouchingUnlistedDirectories() throws {
        let work = try TestDirectory()
        let rawCaptures = work.url.appendingPathComponent("RAWCaptures", isDirectory: true)
        let f5Archives = work.url.appendingPathComponent("F5Archives", isDirectory: true)
        let pending = work.url.appendingPathComponent("PendingCapture", isDirectory: true)
        let id = UUID()
        _ = try CaptureRAWStore.retain(id: id, quality: .balanced, sourceIdentity: "first", root: rawCaptures) {
            try Data(repeating: 7, count: 128).write(to: $0.appendingPathComponent("balanced-camera.dng"))
        }
        let f5Set = f5Archives.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: f5Set, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 64).write(to: f5Set.appendingPathComponent("burst.json"))
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        let pendingManifest = pending.appendingPathComponent("capture.json")
        try Data([9, 8, 7]).write(to: pendingManifest)

        let before = CaptureRAWStore.storageUsage(roots: [rawCaptures, f5Archives])
        try CaptureRAWStore.clearArchives(roots: [rawCaptures, f5Archives])
        let after = CaptureRAWStore.storageUsage(roots: [rawCaptures, f5Archives])

        #expect(before.setCount == 2)
        #expect(before.bytes > 192)
        #expect(after == .init())
        #expect(try Data(contentsOf: pendingManifest) == Data([9, 8, 7]))
    }

    @Test func n7v5Subfolder_publishesManifestAndRetryReusesFiles() throws {
        let work = try TestDirectory(), id = UUID()
        let dngBytes = Data([1, 2, 3]), tiffBytes = Data([4, 5, 6, 7]), heicBytes = Data([8, 9])

        let saved = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "burst-1", subfolder: "n7v5", root: work.url
        ) { directory in
            try dngBytes.write(to: directory.appendingPathComponent("n7v5-camera.dng"))
            try tiffBytes.write(to: directory.appendingPathComponent("n7v5-linear.tiff"))
            try heicBytes.write(to: directory.appendingPathComponent("n7v5-result.heic"))
        }
        let retried = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "burst-1", subfolder: "n7v5", root: work.url
        ) { _ in
            throw WorkflowFailure()
        }
        let entry = try JSONDecoder().decode(
            CaptureRAWStore.Entry.self,
            from: Data(contentsOf: saved.appendingPathComponent("archive.json"))
        )

        #expect(saved == work.url.appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent("n7v5", isDirectory: true))
        #expect(retried == saved)
        #expect(entry.variant == "n7v5")
        #expect(Set(entry.files.keys) == ["n7v5-camera.dng", "n7v5-linear.tiff", "n7v5-result.heic"])
    }

    @Test func n7v5Subfolder_coexistsWithBayerInputsInSameScene() throws {
        let work = try TestDirectory(), id = UUID()
        let bayerBytes = Data(repeating: 0x2A, count: 64), resultBytes = Data(repeating: 0x5B, count: 48)
        let bayerDir = work.url
            .appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent("bayer-inputs", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: bayerDir, withIntermediateDirectories: true)
        let bayerFrame = bayerDir.appendingPathComponent("frame0.dng")
        try bayerBytes.write(to: bayerFrame)

        let saved = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "burst-1", subfolder: "n7v5", root: work.url
        ) { directory in
            try resultBytes.write(to: directory.appendingPathComponent("n7v5-result.heic"))
        }

        #expect(try Data(contentsOf: bayerFrame) == bayerBytes)
        #expect(try Data(contentsOf: saved.appendingPathComponent("n7v5-result.heic")) == resultBytes)
    }

    @Test func legacyArchiveWithoutVariant_reusesWithNilSubfolder() throws {
        let work = try TestDirectory(), id = UUID(), payload = Data([10, 20, 30])
        let target = work.url
            .appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent("balanced", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try payload.write(to: target.appendingPathComponent("balanced-camera.dng"))
        let blob = CaptureJournal.Blob(payload)
        let legacyJSON = """
        {"revision":1,"id":"\(id.uuidString)","quality":"balanced","sourceIdentity":"legacy","files":{"balanced-camera.dng":{"bytes":\(blob.bytes),"sha256":"\(blob.sha256)"}}}
        """
        try Data(legacyJSON.utf8).write(to: target.appendingPathComponent("archive.json"))

        let retried = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "legacy", root: work.url
        ) { _ in
            throw WorkflowFailure()
        }

        #expect(retried == target)
    }

    @Test func n7v5Subfolder_changedIdentityThrowsWithoutOverwriting() throws {
        let work = try TestDirectory(), id = UUID(), original = Data([1, 2, 3])
        let target = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "first", subfolder: "n7v5", root: work.url
        ) { directory in
            try original.write(to: directory.appendingPathComponent("n7v5-camera.dng"))
        }

        #expect(throws: CaptureJournal.Failure.self) {
            try CaptureRAWStore.retain(
                id: id, quality: .balanced, sourceIdentity: "second", subfolder: "n7v5", root: work.url
            ) { _ in }
        }
        #expect(try Data(contentsOf: target.appendingPathComponent("n7v5-camera.dng")) == original)
    }

    @Test func defaultBalancedArchive_rejectsExplicitVariantOnReentry() throws {
        let work = try TestDirectory(), id = UUID(), original = Data([4, 5, 6])
        let target = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "same", root: work.url
        ) { directory in
            try original.write(to: directory.appendingPathComponent("balanced-camera.dng"))
        }

        #expect(throws: CaptureJournal.Failure.self) {
            try CaptureRAWStore.retain(
                id: id, quality: .balanced, sourceIdentity: "same", subfolder: "balanced", root: work.url
            ) { _ in }
        }
        #expect(try Data(contentsOf: target.appendingPathComponent("balanced-camera.dng")) == original)
    }

    @Test func n7v5Subfolder_corruptedPublishedFileThrowsOnReentry() throws {
        let work = try TestDirectory(), id = UUID()
        let target = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "same", subfolder: "n7v5", root: work.url
        ) { directory in
            try Data([1, 2, 3]).write(to: directory.appendingPathComponent("n7v5-camera.dng"))
        }
        try Data([9, 9, 9]).write(to: target.appendingPathComponent("n7v5-camera.dng"))

        #expect(throws: CaptureJournal.Failure.self) {
            try CaptureRAWStore.retain(
                id: id, quality: .balanced, sourceIdentity: "same", subfolder: "n7v5", root: work.url
            ) { _ in }
        }
    }

    @Test(arguments: ["", ".", "..", "a/b", "../escape", "/abs", "a\\b", "Incoming-tmp", "Writing-tmp", "Removing-tmp"])
    func invalidSubfolder_rejectedWithoutCreatingSceneDirectory(invalid: String) throws {
        let work = try TestDirectory(), id = UUID()

        #expect(throws: CaptureJournal.Failure.self) {
            try CaptureRAWStore.retain(
                id: id, quality: .balanced, sourceIdentity: "same", subfolder: invalid, root: work.url
            ) { directory in
                try Data([1]).write(to: directory.appendingPathComponent("file.bin"))
            }
        }
        #expect(!FileManager.default.fileExists(atPath: work.url.appendingPathComponent(id.uuidString).path))
    }

    @Test func n7v5SceneWithBayerInputs_countedAsOneSetAndClearedCleanly() throws {
        let work = try TestDirectory(), id = UUID()
        let rawCaptures = work.url.appendingPathComponent("RAWCaptures", isDirectory: true)
        let bayerDir = rawCaptures
            .appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent("bayer-inputs", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: bayerDir, withIntermediateDirectories: true)
        let rawFrameBytes = 100
        for index in 0..<7 {
            try Data(repeating: UInt8(index), count: rawFrameBytes)
                .write(to: bayerDir.appendingPathComponent("frame-\(index).dng"))
        }
        let dngBytes = 200, tiffBytes = 300, heicBytes = 150
        _ = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "n7", subfolder: "n7v5", root: rawCaptures
        ) { directory in
            try Data(repeating: 1, count: dngBytes).write(to: directory.appendingPathComponent("n7v5-camera.dng"))
            try Data(repeating: 2, count: tiffBytes).write(to: directory.appendingPathComponent("n7v5-linear.tiff"))
            try Data(repeating: 3, count: heicBytes).write(to: directory.appendingPathComponent("n7v5-result.heic"))
        }

        let before = CaptureRAWStore.storageUsage(roots: [rawCaptures])
        try CaptureRAWStore.clearArchives(roots: [rawCaptures])
        let after = CaptureRAWStore.storageUsage(roots: [rawCaptures])

        #expect(before.setCount == 1)
        #expect(before.bytes > Int64(7 * rawFrameBytes + dngBytes + tiffBytes + heicBytes))
        #expect(after == .init())
    }

    @Test func multiChunkArchiveFile_matchesFullDigestAndReusesOnReentry() throws {
        let work = try TestDirectory(), id = UUID()
        let byteCount = 2 * 1024 * 1024 + 37
        let payload = Data((0..<byteCount).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let expectedBlob = CaptureJournal.Blob(payload)

        let saved = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "large-file", subfolder: "n7v5", root: work.url
        ) { directory in
            try payload.write(to: directory.appendingPathComponent("n7v5-camera.dng"))
        }
        let retried = try CaptureRAWStore.retain(
            id: id, quality: .balanced, sourceIdentity: "large-file", subfolder: "n7v5", root: work.url
        ) { _ in
            throw WorkflowFailure()
        }
        let entry = try JSONDecoder().decode(
            CaptureRAWStore.Entry.self,
            from: Data(contentsOf: saved.appendingPathComponent("archive.json"))
        )

        #expect(retried == saved)
        #expect(entry.files["n7v5-camera.dng"] == expectedBlob)
    }
}

@Suite(.serialized,.timeLimit(.minutes(1))) @MainActor
struct RAWTestRecorderTests {
    private func finished(_ recorder: RAWTestRecorder, start: () -> Void) async {
        var subscription: AnyCancellable?
        await withCheckedContinuation { continuation in
            subscription = recorder.$isRecording.dropFirst().filter { !$0 }.first().sink { _ in
                DispatchQueue.main.async { continuation.resume() }
            }
            start()
        }
        withExtendedLifetime(subscription) {}
    }

    @Test func sceneCapture_usesOneArchiveID() async {
        let recorder = RAWTestRecorder()
        var ids = [UUID]()

        await finished(recorder) {
            recorder.recordScene { id in ids.append(id) }
        }

        #expect(ids.count == 1)
        #expect(recorder.directory == ids.first.map { CaptureRAWStore.directory(id: $0) })
    }

    @Test func sceneCaptureFailure_reportsOriginalError() async {
        let recorder = RAWTestRecorder()

        await finished(recorder) {
            recorder.recordScene { _ in throw WorkflowFailure() }
        }

        #expect(recorder.status == WorkflowFailure().localizedDescription)
    }

    @Test func activeSampleRecording_rejectsSecondTestAction() async {
        let recorder = RAWTestRecorder(), location = FileManager.default.temporaryDirectory
        var accepted: Bool?, captures = 0

        await finished(recorder) {
            recorder.recordSamples { captures += 1; return location }
            accepted = recorder.recordScene { _ in captures += 1 }
        }

        #expect(accepted == false)
        #expect(captures == 1)
        #expect(recorder.directory == location)
    }

    @Test func n7v5Capture_updatesPhaseStatusAndReportsPhotosAndFiles() async {
        let recorder = RAWTestRecorder(), target = FileManager.default.temporaryDirectory
        var observed = [String]()
        let statusSubscription = recorder.$status.dropFirst().sink { observed.append($0) }

        await finished(recorder) {
            recorder.recordN7V5 { _, onStatus in
                onStatus("Registering frames…")
                onStatus("Fusing 7 RAW frames…")
                return N7V5RecordResult(directory: target, savedToPhotos: true)
            }
        }
        withExtendedLifetime(statusSubscription) {}

        #expect(observed == [
            String(localized: "Capturing 7 RAW frames for N7V5…"),
            "Registering frames…",
            "Fusing 7 RAW frames…",
            String(localized: "7 RAW frames and N7V5 result saved (Photos & Files).")
        ])
        #expect(recorder.directory == target)
    }

    @Test func n7v5Capture_filesOnlyReportsFilesStatus() async {
        let recorder = RAWTestRecorder(), target = FileManager.default.temporaryDirectory

        await finished(recorder) {
            recorder.recordN7V5 { _, _ in
                N7V5RecordResult(directory: target, savedToPhotos: false)
            }
        }

        #expect(recorder.directory == target)
        #expect(recorder.status == String(localized: "7 RAW frames and N7V5 result saved to Files."))
    }

    @Test func n7v5Capture_ignoresStatusUpdateAfterCompletion() async {
        let recorder = RAWTestRecorder(), target = FileManager.default.temporaryDirectory
        var leakedCallback: (@MainActor (String) -> Void)?

        await finished(recorder) {
            recorder.recordN7V5 { _, onStatus in
                leakedCallback = onStatus
                return N7V5RecordResult(directory: target, savedToPhotos: false)
            }
        }
        leakedCallback?("Late progress")

        #expect(!recorder.isRecording)
        #expect(recorder.status == String(localized: "7 RAW frames and N7V5 result saved to Files."))
    }

    @Test func n7v5CaptureFailure_preservesDirectoryWhenRAWsAlreadyWritten() async throws {
        let work = try TestDirectory()
        let recorder = RAWTestRecorder(rawDirectory: { work.url.appendingPathComponent($0.uuidString, isDirectory: true) })
        var archiveID: UUID?

        await finished(recorder) {
            recorder.recordN7V5 { id, _ in
                archiveID = id
                let bayer = work.url
                    .appendingPathComponent(id.uuidString, isDirectory: true)
                    .appendingPathComponent("bayer-inputs", isDirectory: true)
                try FileManager.default.createDirectory(at: bayer, withIntermediateDirectories: true)
                try Data([1, 2, 3]).write(to: bayer.appendingPathComponent("frame0.dng"))
                throw WorkflowFailure()
            }
        }

        #expect(recorder.directory == archiveID.map { work.url.appendingPathComponent($0.uuidString, isDirectory: true) })
        #expect(recorder.status == WorkflowFailure().localizedDescription)
    }

    @Test func n7v5CaptureFailure_leavesDirectoryNilWhenNothingWritten() async throws {
        let work = try TestDirectory()
        let recorder = RAWTestRecorder(rawDirectory: { work.url.appendingPathComponent($0.uuidString, isDirectory: true) })

        await finished(recorder) {
            recorder.recordN7V5 { _, _ in throw WorkflowFailure() }
        }

        #expect(recorder.directory == nil)
        #expect(recorder.status == WorkflowFailure().localizedDescription)
    }

    @Test func activeN7V5Recording_rejectsSamplesSceneAndSecondN7V5() async {
        let recorder = RAWTestRecorder(), target = FileManager.default.temporaryDirectory
        var samplesAccepted: Bool?, sceneAccepted: Bool?, secondN7V5Accepted: Bool?, captures = 0

        await finished(recorder) {
            recorder.recordN7V5 { _, _ in
                captures += 1
                return N7V5RecordResult(directory: target, savedToPhotos: true)
            }
            samplesAccepted = recorder.recordSamples { captures += 1; return target }
            sceneAccepted = recorder.recordScene { _ in captures += 1 }
            secondN7V5Accepted = recorder.recordN7V5 { _, _ in
                captures += 1
                return N7V5RecordResult(directory: target, savedToPhotos: true)
            }
        }

        #expect(samplesAccepted == false)
        #expect(sceneAccepted == false)
        #expect(secondN7V5Accepted == false)
        #expect(captures == 1)
    }

    @Test func activeSampleRecording_rejectsN7V5() async {
        let recorder = RAWTestRecorder(), location = FileManager.default.temporaryDirectory
        var accepted: Bool?, captures = 0

        await finished(recorder) {
            recorder.recordSamples { captures += 1; return location }
            accepted = recorder.recordN7V5 { _, _ in
                captures += 1
                return N7V5RecordResult(directory: location, savedToPhotos: false)
            }
        }

        #expect(accepted == false)
        #expect(captures == 1)
    }

    @Test func activeSceneRecording_rejectsN7V5() async throws {
        let work = try TestDirectory()
        let recorder = RAWTestRecorder(rawDirectory: { work.url.appendingPathComponent($0.uuidString, isDirectory: true) })
        var accepted: Bool?, captures = 0

        await finished(recorder) {
            recorder.recordScene { _ in captures += 1 }
            accepted = recorder.recordN7V5 { _, _ in
                captures += 1
                return N7V5RecordResult(directory: work.url, savedToPhotos: false)
            }
        }

        #expect(accepted == false)
        #expect(captures == 1)
    }
}
