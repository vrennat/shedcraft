import AppKit
import PDFKit
import ShedCore
import UniformTypeIdentifiers

/// Draw text and rules directly in the print context, one page at a time.
final class ChartPrintView: NSView {
  private let project: Project
  private let rows: [ChartRow]
  private let pageHeight: CGFloat = 704
  private let perPage = 13
  let pages: Int
  override var isFlipped: Bool { true }

  init(_ project: Project) {
    self.project = project
    rows = ChartRow.rows(project)
    pages = max(1, (rows.count + perPage - 1) / perPage)
    super.init(frame: NSRect(x: 0, y: 0, width: 516, height: pageHeight * CGFloat(pages)))
  }
  required init?(coder: NSCoder) { nil }

  override func knowsPageRange(_ range: NSRangePointer) -> Bool {
    range.pointee = NSRange(location: 1, length: pages)
    return true
  }
  override func rectForPage(_ page: Int) -> NSRect {
    NSRect(x: 0, y: CGFloat(page - 1) * pageHeight, width: bounds.width, height: pageHeight)
  }

  override func draw(_ dirtyRect: NSRect) {
    func text(
      _ string: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
      _ size: CGFloat, bold: Bool = false
    ) {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font, .paragraphStyle: style, .foregroundColor: NSColor.black,
      ]
      (string as NSString).draw(
        in: NSRect(x: x, y: y, width: width, height: size + 6),
        withAttributes: attrs)
    }
    for page in 1...pages where rectForPage(page).intersects(dirtyRect) {
      let y = rectForPage(page).minY
      text(project.primarySource.name, 0, y, 440, 19, bold: true)
      text("\(page) / \(pages)", 455, y + 4, 61, 11)
      let start = (page - 1) * perPage
      let frame = rows.indices.contains(start) ? rows[start].cells[0].start : 0
      let key = project.key(at: frame)?.name(semitones: project.semitones) ?? "Key unset"
      text(
        "\(project.chordDisplayMode.rawValue.capitalized)    ·    \(key)    ·    \(project.semitones) st",
        0, y + 26, 500, 11)
      for (i, row) in rows.dropFirst(start).prefix(perPage).enumerated() {
        let top = y + 49 + CGFloat(i) * 50
        NSColor.lightGray.setFill()
        NSRect(x: 0, y: top, width: bounds.width, height: 0.5).fill()
        let change = row.cells[0].keyChange
        if let change {
          text(change.name(semitones: project.semitones), 433, top + 2, 82, 10)
        }
        if let section = row.section {
          text(section.label, 0, top + 2, 140, 11, bold: true)
          text(
            project.romanProgression(in: section).joined(separator: " – "),
            145, top + 2, change == nil ? 370 : 280, 10)
        }
        text(row.bar == 0 ? "In" : String(row.bar), 0, top + 24, 40, 11)
        var x: CGFloat = 44
        for (cell, width) in row.layout(in: bounds.width - x) {
          let label = cell.chord.map { project.chordLabel($0, at: cell.start) } ?? "–"
          let fontSize = min(16, width / max(1, CGFloat(label.count) * 0.72))
          text(label, x, top + 21, max(0, width - 2), fontSize, bold: true)
          x += width
        }
      }
    }
  }

  func pdf() throws -> Data {
    // pdfOperation renders the requested rectangle as one PDF page,
    // independently of the page range used by the interactive print panel.
    let document = PDFDocument()
    for page in 1...pages {
      let data = NSMutableData()
      let op = NSPrintOperation.pdfOperation(with: self, inside: rectForPage(page), to: data)
      op.showsPrintPanel = false
      op.showsProgressPanel = false
      guard op.run(), let sheet = PDFDocument(data: data as Data)?.page(at: 0) else {
        throw CocoaError(.fileWriteUnknown)
      }
      document.insert(sheet, at: page - 1)
    }
    guard let result = document.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
    return result
  }
}

enum ChartFormat: String, CaseIterable {
  case musicXML = "musicxml"
  case midi = "mid"
  case pdf = "pdf"
  var title: String {
    switch self {
    case .musicXML: "MusicXML 4.0"
    case .midi: "MIDI"
    case .pdf: "PDF"
    }
  }
}

extension Session {
  func printChart() {
    guard !suspended, !p.chords.isEmpty else {
      message = "Analyze chords and sections before printing."
      return
    }
    let info = NSPrintInfo.shared.copy() as! NSPrintInfo
    info.horizontalPagination = .fit
    NSPrintOperation(view: ChartPrintView(p), printInfo: info).run()
  }

  func exportChart(_ format: ChartFormat) {
    guard !suspended, !p.chords.isEmpty else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .data]
    panel.nameFieldStringValue =
      (p.primarySource.name as NSString).deletingPathExtension
      + "." + format.rawValue
    panel.message = "Choose a new file for the full chart."
    guard panel.runModal() == .OK, let url = panel.url, !suspended else { return }
    do {
      let data: Data
      switch format {
      case .musicXML: data = try ChartScore(p).musicXML()
      case .midi: data = try ChartScore(p).midi()
      case .pdf: data = try ChartPrintView(p).pdf()
      }
      try data.write(to: url, options: .withoutOverwriting)
      message = "Exported \(url.lastPathComponent)"
    } catch { NSAlert(error: error).runModal() }
  }
}
