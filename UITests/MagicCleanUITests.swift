import AVFoundation
import CryptoKit
import XCTest

/// Drives the real app through its window.
///
/// The disk images are prepared by `scripts/e2e.sh`, which passes a manifest in. The test
/// runner is sandboxed and can read files but cannot create or attach images itself.
@MainActor
final class MagicCleanUITests: XCTestCase {
  struct Manifest: Decodable {
    let image: String
    let output: String
    let deleted: [String: String]
    /// Where each restored file is expected, relative to the output folder.
    let paths: [String: String]
    let blankDevice: String
    let blankName: String
    let internalDrive: String
  }

  override func setUp() async throws {
    continueAfterFailure = false
  }

  private func manifest() throws -> Manifest {
    guard let path = ProcessInfo.processInfo.environment["MC_MANIFEST"] else {
      throw XCTSkip("Run scripts/e2e.sh: it prepares the disk images this test needs.")
    }
    return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
  }

  /// The copy the app made of a file in order to preview it.
  private func previewCopy(of name: String, in folder: URL) throws -> URL {
    let copies = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }.filter { $0.lastPathComponent == name }
    return try XCTUnwrap(copies?.first, "no preview copy of \(name)")
  }

  private func sha256(of url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    // Another app can take the foreground while a test runs, for example a second automation
    // session on the same Mac. Clicks would then land in that app.
    if app.state == .runningBackground { app.activate() }
    return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  /// Attaches a picture of the window to the test report.
  private func snapshot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = arguments + ["-AppleLanguages", "(de)", "-ApplePersistenceIgnoreState", "YES"]
    app.launch()
    return app
  }

  /// Scan an image holding deleted files, restore everything, and compare checksums.
  func testDeepScanRestoresDeletedFilesIntact() async throws {
    let disk = try manifest()
    let output = URL(fileURLWithPath: disk.output)

    let previews = URL(fileURLWithPath: disk.output + "-vorschau")
    let app = launch([
      "-uiTestImage", disk.image, "-uiTestOutput", disk.output, "-uiTestPreviewDir", previews.path,
    ])
    let start = element(app, "scan-start")
    XCTAssertTrue(start.waitForExistence(timeout: 20))
    XCTAssertTrue(start.isEnabled, "the image passed to the app should be preselected")
    // A deep scan offers the choice between free space only and the whole drive.
    XCTAssertTrue(element(app, "scan-scope").exists)
    snapshot(app, "01-auswahl")
    start.click()

    XCTAssertTrue(element(app, "results-table").waitForExistence(timeout: 90), "no results appeared")
    XCTAssertTrue(element(app, "scan-banner").waitForNonExistence(timeout: 90), "scan did not finish")
    let recover = element(app, "recover-button")
    XCTAssertFalse(recover.isEnabled, "nothing is ticked yet")

    // Visible result: the original names are listed.
    XCTAssertTrue(app.staticTexts["Strand.png"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Notizen.txt"].exists)

    // The original folder is listed, and picking it narrows the results to its files.
    let folder = element(app, "folder-Ferien/")
    XCTAssertTrue(folder.waitForExistence(timeout: 10), "original folder not shown")
    folder.click()
    XCTAssertTrue(app.staticTexts["Berge.jpg"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["Strand.png"].exists, "file from another folder still listed")
    element(app, "folder-all").click()
    XCTAssertTrue(app.staticTexts["Strand.png"].waitForExistence(timeout: 10))

    // Highlighting a row shows its dates and details in the inspector.
    app.staticTexts["Strand.png"].click()
    XCTAssertTrue(element(app, "file-details").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["560 × 380"].waitForExistence(timeout: 10), "image size not shown")

    // The inspector shows the picture itself. What it shows is the real file content.
    XCTAssertTrue(element(app, "preview-Strand.png").waitForExistence(timeout: 20), "no picture preview")
    XCTAssertEqual(
      try sha256(of: try previewCopy(of: "Strand.png", in: previews)), disk.deleted["Strand.png"])
    snapshot(app, "02-treffer")

    // A video is previewed too, and the previewed file is playable.
    app.staticTexts["Clip.mp4"].click()
    XCTAssertTrue(element(app, "preview-Clip.mp4").waitForExistence(timeout: 20), "no video preview")
    let video = try previewCopy(of: "Clip.mp4", in: previews)
    XCTAssertEqual(try sha256(of: video), disk.deleted["Clip.mp4"])
    let asset = AVURLAsset(url: video)
    let isPlayable = try await asset.load(.isPlayable)
    XCTAssertTrue(isPlayable, "the previewed video does not play")
    let duration = try await asset.load(.duration)
    XCTAssertEqual(duration.seconds, 3, accuracy: 0.3)
    snapshot(app, "07-video-vorschau")

    element(app, "select-all").click()
    XCTAssertTrue(recover.isEnabled)
    recover.click()
    XCTAssertTrue(element(app, "recovery-finished").waitForExistence(timeout: 60), "restore did not finish")

    snapshot(app, "03-fertig")

    // Durable result: read the restored files back from disk and compare with the originals.
    for (name, expected) in disk.deleted {
      let restored = output.appendingPathComponent(try XCTUnwrap(disk.paths[name]))
      XCTAssertTrue(FileManager.default.fileExists(atPath: restored.path), "\(name) missing")
      XCTAssertEqual(try sha256(of: restored), expected, "\(name) differs from the original")
    }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: output.appendingPathComponent("MagicClean-Bericht.csv").path))
    XCTAssertTrue(element(app, "open-report").exists)
    XCTAssertEqual(app.state, .runningForeground)
  }

  /// A quick scan on the same kind of image also restores by name.
  func testQuickScanListsDeletedFiles() throws {
    let disk = try manifest()
    let app = launch(["-uiTestImage", disk.image])

    let mode = element(app, "scan-mode")
    XCTAssertTrue(mode.waitForExistence(timeout: 20))
    mode.radioButtons["Schnellscan"].click()
    element(app, "scan-start").click()

    XCTAssertTrue(element(app, "results-table").waitForExistence(timeout: 60))
    XCTAssertTrue(element(app, "scan-banner").waitForNonExistence(timeout: 60))
    for name in disk.deleted.keys {
      XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10), "\(name) not listed")
    }
  }

  /// Results can be browsed while the scan is still running, and stopping keeps them.
  func testResultsAreBrowsableWhileScanning() throws {
    let disk = try manifest()
    let app = launch(["-uiTestImage", disk.image, "-uiTestSlowScan", "YES"])

    let scope = element(app, "scan-scope")
    XCTAssertTrue(scope.waitForExistence(timeout: 20))
    scope.radioButtons["Ganzes Laufwerk"].click()
    element(app, "scan-start").click()

    // While the scan is running: the list is there and already holds files.
    let banner = element(app, "scan-banner")
    XCTAssertTrue(element(app, "results-table").waitForExistence(timeout: 30), "no live results")
    XCTAssertTrue(app.staticTexts["Strand.png"].waitForExistence(timeout: 10))
    XCTAssertTrue(banner.exists, "scan already over; the slow source did not slow it down")
    XCTAssertTrue(element(app, "scan-speed").exists)

    // Files can be inspected and ticked meanwhile; restoring waits for the scan.
    app.staticTexts["Strand.png"].click()
    XCTAssertTrue(app.staticTexts["560 × 380"].waitForExistence(timeout: 10))
    element(app, "select-all").click()
    XCTAssertTrue(banner.exists)
    XCTAssertFalse(element(app, "recover-button").isEnabled)
    snapshot(app, "06-waehrend-scan")

    // Stopping ends the scan and keeps everything found so far.
    element(app, "scan-stop").click()
    XCTAssertTrue(banner.waitForNonExistence(timeout: 20))
    XCTAssertTrue(app.staticTexts["Strand.png"].exists, "results lost after stopping")
    XCTAssertTrue(element(app, "recover-button").isEnabled)
    XCTAssertEqual(app.state, .runningForeground)
  }

  /// Built-in drives can never be formatted or erased from the interface.
  func testInternalDriveIsLocked() throws {
    let internalDrive = try manifest().internalDrive

    let app = launch()
    element(app, "section-tools").click()

    let format = element(app, "format-\(internalDrive)")
    let erase = element(app, "erase-\(internalDrive)")
    XCTAssertTrue(format.waitForExistence(timeout: 20))
    XCTAssertFalse(format.isEnabled)
    XCTAssertFalse(erase.isEnabled)
    XCTAssertTrue(app.staticTexts["Gesperrt"].exists)
    snapshot(app, "04-werkzeuge")
  }

  /// Formatting needs the drive's name typed in, then really reformats the test image.
  func testFormattingRequiresTheTypedNameAndReformats() throws {
    let disk = try manifest()
    let identifier = disk.blankDevice

    let app = launch()
    element(app, "section-tools").click()
    let format = element(app, "format-\(identifier)")
    XCTAssertTrue(format.waitForExistence(timeout: 20))
    XCTAssertTrue(format.isEnabled, "an attached disk image may be formatted")
    format.click()

    let confirm = element(app, "confirm-destroy")
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    XCTAssertFalse(confirm.isEnabled)

    let field = app.textFields["confirm-name"]
    field.click()
    field.typeText("falsch")
    XCTAssertFalse(confirm.isEnabled, "a wrong name must not unlock the action")
    field.typeKey("a", modifierFlags: .command)
    field.typeText(disk.blankName)
    XCTAssertTrue(confirm.isEnabled)
    snapshot(app, "05-bestaetigung")
    confirm.click()

    XCTAssertTrue(element(app, "tools-success").waitForExistence(timeout: 60), "format did not finish")

    // The read-back of the new file system happens in scripts/e2e.sh, outside the sandbox.
  }

  /// Every area opens and shows its content.
  func testEveryAreaOpens() throws {
    let app = launch(["-uiTestDark", "YES"])
    for (section, marker) in [
      ("backup", "backup-start"), ("cleanup", "cleanup-scan"), ("health", "health-facts"),
      ("recovery", "scan-start"),
    ] {
      element(app, "section-\(section)").click()
      XCTAssertTrue(element(app, marker).waitForExistence(timeout: 20), "\(section) did not open")
      snapshot(app, "dunkel-\(section)")
    }
    XCTAssertEqual(app.state, .runningForeground)
  }
}
