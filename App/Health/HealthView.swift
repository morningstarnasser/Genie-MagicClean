import GenieMagicCleanCore
import SwiftUI

struct HealthView: View {
  @Bindable var model: HealthModel
  @Environment(AppModel.self) private var app

  private var drive: Drive? {
    app.drives.first { $0.id == model.driveID } ?? app.drives.first
  }

  var body: some View {
    Page(
      title: "Zustand & Tempo",
      subtitle: "Was das Laufwerk über sich selbst meldet, und wie schnell es wirklich liest und schreibt."
    ) {
      Picker("Laufwerk", selection: $model.driveID) {
        ForEach(app.drives) { drive in
          Text("\(drive.displayName) (\(drive.size.byteCount))").tag(Drive.ID?.some(drive.id))
        }
      }
      .frame(maxWidth: 380)
      .accessibilityIdentifier("health-drive")

      if let drive {
        DriveFactsView(drive: drive)
        VolumesView(drive: drive)
        BenchmarkCard(model: model, drive: drive)
      } else {
        ContentUnavailableView("Kein Laufwerk", systemImage: "externaldrive.badge.questionmark")
      }
    }
    .navigationTitle("Zustand & Tempo")
    .onChange(of: app.drives, initial: true) { _, drives in
      if !drives.contains(where: { $0.id == model.driveID }) { model.driveID = drives.first?.id }
    }
  }
}

private struct DriveFactsView: View {
  let drive: Drive

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Image(systemName: statusSymbol)
          .font(.title)
          .foregroundStyle(statusColor)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(statusTitle).font(.headline)
          Text(statusDetail).font(.callout).foregroundStyle(.secondary)
        }
      }
      Divider()
      Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
        row("Modell", drive.mediaName.isEmpty ? "–" : drive.mediaName)
        row("Kapazität", drive.size.byteCount)
        row("Anschluss", drive.busProtocol.isEmpty ? "–" : drive.busProtocol)
        row(
          "Bauart",
          drive.isDiskImage
            ? String(localized: "Disk-Image")
            : drive.isSolidState ? "SSD" : String(localized: "Festplatte oder Flash-Speicher"))
        row("Einbau", placement)
        row("Gerät", "/dev/\(drive.id)")
      }
    }
    .card()
    .accessibilityIdentifier("health-facts")
  }

  private var placement: String {
    if drive.isFixedInternal { return String(localized: "Intern") }
    if drive.isInternal && drive.isRemovable { return String(localized: "Eingebauter Kartenleser") }
    return String(localized: "Extern")
  }

  private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
    GridRow {
      Text(label).foregroundStyle(.secondary)
      Text(value).textSelection(.enabled)
    }
  }

  private var isVerified: Bool { drive.smartStatus == "Verified" }
  private var isFailing: Bool { drive.smartStatus == "Failing" }

  private var statusSymbol: String {
    isVerified
      ? "checkmark.seal.fill" : isFailing ? "exclamationmark.triangle.fill" : "questionmark.circle.fill"
  }

  private var statusColor: Color { isVerified ? .green : isFailing ? .red : .secondary }

  private var statusTitle: LocalizedStringKey {
    isVerified
      ? "S.M.A.R.T.: in Ordnung" : isFailing ? "S.M.A.R.T.: Ausfall droht" : "S.M.A.R.T.: nicht verfügbar"
  }

  private var statusDetail: LocalizedStringKey {
    if isVerified { return "Das Laufwerk meldet keine Fehler." }
    if isFailing { return "Sichere deine Daten sofort und ersetze das Laufwerk." }
    return
      "Dieses Laufwerk liefert keine Selbstdiagnose. Das ist bei USB-Sticks, SD-Karten und Disk-Images normal."
  }
}

private struct VolumesView: View {
  let drive: Drive

  /// Volumes a person works with. Hidden system volumes (Preboot, Recovery, VM) are left out.
  private var volumes: [Volume] {
    let visible = drive.volumes.filter { volume in
      guard let mountPoint = volume.mountPoint else { return volume.fileSystem != "APFS" }
      return mountPoint == "/" || mountPoint.hasPrefix("/Volumes/")
    }
    return visible.isEmpty ? drive.volumes : visible
  }

  var body: some View {
    if !volumes.isEmpty {
      VStack(alignment: .leading, spacing: 12) {
        Text("Volumes").font(.headline)
        ForEach(volumes) { volume in
          VStack(alignment: .leading, spacing: 5) {
            HStack {
              Text(volume.name.isEmpty ? volume.id : volume.name)
              Badge(text: LocalizedStringKey(volume.fileSystem))
              Spacer()
              if let free = volume.freeSpace {
                Text("\(free.byteCount) frei von \(volume.size.byteCount)")
                  .font(.callout)
                  .monospacedDigit()
                  .foregroundStyle(.secondary)
              } else {
                Text(volume.mountPoint == nil ? "nicht eingehängt" : volume.size.byteCount)
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
            }
            if let free = volume.freeSpace, volume.size > 0 {
              UsageBar(fraction: 1 - Double(min(free, volume.size)) / Double(volume.size))
            }
          }
        }
      }
      .card()
    }
  }
}

private struct BenchmarkCard: View {
  @Bindable var model: HealthModel
  let drive: Drive

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Geschwindigkeitstest").font(.headline)
          Text("Schreibt und liest 512 MB am Systemcache vorbei. Die Testdatei wird danach gelöscht.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        Spacer()
        if model.isTesting {
          Button("Abbrechen", role: .cancel) { model.cancel() }
        } else {
          Button("Test starten", systemImage: "speedometer") { model.runBenchmark(on: drive) }
            .buttonStyle(.borderedProminent)
            .disabled(model.testFolder(on: drive) == nil)
            .accessibilityIdentifier("benchmark-start")
        }
      }
      if model.isTesting {
        ProgressView(value: model.progress)
        Text(model.progress < 0.5 ? "Schreibe …" : "Lese …").font(.callout).foregroundStyle(.secondary)
      }
      if model.testFolder(on: drive) == nil {
        Notice(
          level: .info, text: "Der Test braucht ein eingehängtes, beschreibbares Volume auf diesem Laufwerk.")
      }
      if let message = model.errorMessage {
        Notice(level: .error, text: LocalizedStringKey(message))
      }
      if let result = model.result, model.testedVolume == drive.displayName {
        HStack(spacing: 12) {
          StatTile(value: speed(result.writeSpeed), label: "Schreiben", symbol: "arrow.down.to.line")
          StatTile(value: speed(result.readSpeed), label: "Lesen", symbol: "arrow.up.to.line")
        }
        .accessibilityIdentifier("benchmark-result")
      }
    }
    .card()
  }

  private func speed(_ value: Double) -> String {
    "\(value.formatted(.number.precision(.fractionLength(0)))) MB/s"
  }
}
