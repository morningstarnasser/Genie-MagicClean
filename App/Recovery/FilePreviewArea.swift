import GenieMagicCleanCore
import Quartz
import SwiftUI

/// Shows what a found file actually is: the picture, the document, a playable video.
struct FilePreviewArea: View {
  let file: FoundFile
  let model: RecoveryModel
  let enlarge: (URL) -> Void

  var body: some View {
    Group {
      switch model.preview {
      case .ready(let url):
        VStack(spacing: 6) {
          QuickLookView(url: url)
            .frame(height: 210)
            .clipShape(.rect(cornerRadius: 8))
            // The preview itself is an AppKit view; this element tells assistive
            // technology and tests that it is showing, and for which file.
            .overlay(alignment: .bottom) {
              Color.clear
                .frame(height: 1)
                .accessibilityElement()
                .accessibilityLabel("Vorschau von \(file.name)")
                .accessibilityIdentifier("preview-\(file.name)")
            }
          Button("Gross ansehen", systemImage: "arrow.up.left.and.arrow.down.right") { enlarge(url) }
            .buttonStyle(.link)
            .font(.callout)
        }
      case .loading:
        placeholder {
          ProgressView().controlSize(.small)
          Text("Lade Vorschau …")
        }
        .accessibilityIdentifier("preview-loading")
      case .tooLarge:
        placeholder {
          Image(systemName: file.kind.symbol).font(.title).foregroundStyle(.tint)
          Text("\(file.size.byteCount) gross. Das Laden kann auf einer langsamen Karte dauern.")
            .multilineTextAlignment(.center)
          Button("Vorschau laden") { model.showPreview(for: file, evenIfLarge: true) }
            .accessibilityIdentifier("preview-load")
        }
      case .failed:
        placeholder {
          Image(systemName: "eye.slash").font(.title).foregroundStyle(.secondary)
          Text("Für diese Datei gibt es keine Vorschau.")
        }
      case .none:
        placeholder {
          Image(systemName: file.kind.symbol).font(.largeTitle).foregroundStyle(.tint)
        }
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func placeholder(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(spacing: 8) { content() }
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, minHeight: 120)
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
  }
}

/// Quick Look inside the window. It renders images, PDFs, Office and text documents, and
/// plays audio and video with its own controls. SwiftUI has no inline equivalent.
private struct QuickLookView: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> QLPreviewView {
    let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
    view.autostarts = false
    view.previewItem = url as NSURL
    return view
  }

  func updateNSView(_ view: QLPreviewView, context: Context) {
    if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
  }

  static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
    view.close()
  }
}
