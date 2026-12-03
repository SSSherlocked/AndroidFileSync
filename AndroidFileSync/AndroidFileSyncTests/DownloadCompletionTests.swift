//
//  DownloadCompletionTests.swift
//  AndroidFileSyncTests
//
//  A folder dragged to Finder came out empty: the drag handed Finder the folder
//  as soon as its files were queued, before any of them was downloaded. Folder
//  downloads now wait until every file has finished. These tests pin down that
//  waiting: it ends only when every file is done, and it always ends, also when
//  the download is cancelled.
//

import XCTest
@testable import AndroidFileSync

@MainActor
final class DownloadCompletionTests: XCTestCase {

    // MARK: - DownloadCompletionTracker

    func testWaitEndsOnlyAfterEveryFileFinished() async {
        let tracker = DownloadCompletionTracker(expected: 3)
        let done = expectation(description: "wait returned")
        let result = ResultBox()

        Task.detached {
            result.set(await tracker.wait())
            done.fulfill()
        }

        tracker.finish(true)
        tracker.finish(false)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(result.value, "wait must not return while a file is still downloading")

        tracker.finish(true)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(result.value, 2, "wait returns how many files were downloaded")
    }

    func testWaitReturnsAtOnceWhenEverythingFinishedBefore() async {
        let tracker = DownloadCompletionTracker(expected: 2)
        tracker.finish(true)
        tracker.finish(true)
        let downloaded = await tracker.wait()
        XCTAssertEqual(downloaded, 2)
    }

    func testWaitReturnsAtOnceForNoFiles() async {
        let downloaded = await DownloadCompletionTracker(expected: 0).wait()
        XCTAssertEqual(downloaded, 0)
    }

    func testExtraFinishCallsAreIgnored() async {
        let tracker = DownloadCompletionTracker(expected: 1)
        tracker.finish(false)
        tracker.finish(true)
        let downloaded = await tracker.wait()
        XCTAssertEqual(downloaded, 0)
    }

    // MARK: - DownloadManager

    /// Never released: the tests only need it alive, and releasing a MainActor
    /// object is covered by ObjectLifecycleTests.
    private static let manager = DownloadManager()

    /// Without a connected device the queue holds the files back, which leaves them
    /// pending until the cancel. A waiting folder download must end then, or a
    /// cancelled drag would leave Finder waiting forever.
    func testCancellingEndsAWaitingDownload() async {
        let manager = Self.manager
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AndroidFileSyncTests-\(UUID().uuidString)", isDirectory: true)
        let files: [(devicePath: String, fileName: String, fileSize: UInt64, localPath: String)] = [
            ("/storage/emulated/0/DCIM/a.jpg", "a.jpg", 10, directory.appendingPathComponent("a.jpg").path),
            ("/storage/emulated/0/DCIM/b.jpg", "b.jpg", 10, directory.appendingPathComponent("b.jpg").path),
        ]

        let done = expectation(description: "waiting download returned")
        let result = ResultBox()
        Task {
            result.set(await manager.downloadMultipleFilesAndWait(files: files))
            done.fulfill()
        }

        for _ in 0..<500 where manager.pendingQueueCount < files.count {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(manager.pendingQueueCount, files.count, "the files should be queued")
        XCTAssertNil(result.value, "nothing was downloaded, so the wait must still be going")

        manager.cancelAllDownloads()
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(result.value, 0)
    }

    func testFolderFilesKeepTheirPlaceInTheTree() {
        let root = URL(fileURLWithPath: "/tmp/Camera", isDirectory: true)
        let items = DownloadManager.folderDownloadItems(
            for: [
                ("/sdcard/DCIM/Camera/a.jpg", "a.jpg", 1),
                ("/sdcard/DCIM/Camera/2024/May/b c.jpg", "2024/May/b c.jpg", 2),
            ],
            under: root
        )
        XCTAssertEqual(items.map(\.localPath), ["/tmp/Camera/a.jpg", "/tmp/Camera/2024/May/b c.jpg"])
        XCTAssertEqual(items.map(\.fileName), ["a.jpg", "b c.jpg"])
        XCTAssertEqual(items.map(\.devicePath), ["/sdcard/DCIM/Camera/a.jpg", "/sdcard/DCIM/Camera/2024/May/b c.jpg"])
    }
}

/// A value set from another task, read by the test.
nonisolated private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int?

    var value: Int? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func set(_ value: Int) {
        lock.lock(); stored = value; lock.unlock()
    }
}
