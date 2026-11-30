import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
  case recovery, backup, cleanup, health, tools

  var id: String { rawValue }

  var title: LocalizedStringKey {
    switch self {
    case .recovery: "Datenrettung"
    case .backup: "Backup"
    case .cleanup: "Aufräumen"
    case .health: "Zustand & Tempo"
    case .tools: "Formatieren & Löschen"
    }
  }

  var symbol: String {
    switch self {
    case .recovery: "lifepreserver"
    case .backup: "externaldrive.badge.timemachine"
    case .cleanup: "sparkles"
    case .health: "gauge.with.dots.needle.67percent"
    case .tools: "eraser"
    }
  }
}
