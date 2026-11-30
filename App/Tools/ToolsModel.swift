import Foundation
import GenieMagicCleanCore
import Observation

/// Formatting and secure erasing. Every action passes through `SafetyPolicy`.
@Observable
final class ToolsModel {
  enum Action: String, Identifiable {
    case format, erase
    var id: String { rawValue }
  }

  /// The pending destructive request the confirmation sheet is asking about.
  struct Request: Identifiable {
    let action: Action
    let drive: Drive
    var id: String { action.rawValue + drive.id }
  }

  var request: Request?
  var fileSystem = FormatFileSystem.exFAT
  var volumeName = "UNBENANNT"
  var eraseLevel = EraseLevel.zeros
  var confirmation = ""
  var isRunning = false
  var errorMessage: String?
  var successMessage: String?

  func begin(_ action: Action, on drive: Drive) {
    confirmation = ""
    errorMessage = nil
    request = Request(action: action, drive: drive)
  }

  func isConfirmed(for drive: Drive) -> Bool {
    confirmation.trimmingCharacters(in: .whitespacesAndNewlines) == drive.displayName
  }

  /// Runs the pending request, then reports back and refreshes the drive list.
  func perform(refresh: @escaping () async -> Void) {
    guard let request else { return }
    let fileSystem = fileSystem
    let volumeName = volumeName
    let level = eraseLevel
    let confirmation = confirmation
    isRunning = true
    errorMessage = nil
    successMessage = nil

    Task {
      defer { isRunning = false }
      do {
        try await Background.run {
          let clearance = try SafetyPolicy.clear(request.drive, confirmation: confirmation)
          switch request.action {
          case .format: try DiskTools.format(clearance, as: fileSystem, name: volumeName)
          case .erase: try DiskTools.secureErase(clearance, level: level)
          }
        }
        successMessage =
          request.action == .format
          ? String(localized: "\(request.drive.displayName) wurde formatiert.")
          : String(localized: "\(request.drive.displayName) wurde vollständig überschrieben.")
        self.request = nil
      } catch let denial as SafetyPolicy.Denial {
        errorMessage = Self.message(for: denial)
      } catch DiskToolError.invalidVolumeName {
        errorMessage = String(localized: "Dieser Name ist für das gewählte Dateisystem nicht erlaubt.")
      } catch {
        errorMessage = String(
          localized:
            "macOS hat den Vorgang abgelehnt. Ist das Laufwerk noch angeschlossen und nicht in Benutzung?")
      }
      await refresh()
    }
  }

  static func message(for denial: SafetyPolicy.Denial) -> String {
    switch denial {
    case .internalDrive:
      String(localized: "Interne Laufwerke sind gesperrt.")
    case .systemVolume:
      String(localized: "Das System verwendet ein Volume auf diesem Laufwerk.")
    case .readOnly:
      String(localized: "Das Laufwerk ist schreibgeschützt.")
    case .confirmationMismatch:
      String(localized: "Der eingetippte Name stimmt nicht mit dem Laufwerk überein.")
    case .driveChanged:
      String(localized: "Das Laufwerk hat sich seit der Auswahl geändert. Bitte neu auswählen.")
    }
  }
}
