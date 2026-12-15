import ShedCore
import SwiftUI

/// A picker change is provisional until separation succeeds.
struct StemChoices: View {
  let s: Session
  let close: () -> Void
  @State private var selection: SeparationModel?

  init(s: Session, close: @escaping () -> Void) {
    self.s = s
    self.close = close
    _selection = State(initialValue: s.p.usesAuto ? nil : s.p.separationModel)
  }

  var body: some View {
    if !s.isolationChoices.isEmpty {
      Menu("Isolate Instrument") {
        ForEach(s.isolationChoices, id: \.self) { kind in
          Button(kind.rawValue.capitalized) {
            close()
            s.isolate(kind)
          }
        }
      }
      .help("Solo a part or separate it from Other.")
    }
    Menu("Replace from File…") {
      ForEach(replacements, id: \.self) { kind in
        Button(kind.rawValue.capitalized) {
          close()
          s.importFile(kind)
        }
      }
    }
    Divider()
    PanelRow(title: "Separation") {
      Picker("Separation", selection: $selection) {
        Text("Auto").tag(SeparationModel?.none)
        Text("Basic").tag(SeparationModel.four)
        Text("Standard").tag(SeparationModel.six)
        Text("Detailed").tag(SeparationModel.detailed)
      }
    }
    .help("Auto keeps active instruments. Basic groups guitar and piano in Other. Standard and Detailed separate them.")
    if selection == .detailed {
      Text("328 MB on first use").font(.caption).foregroundStyle(.secondary)
    }
    let hasImports = s.p.stems.contains { $0.external != nil }
    Button {
      close()
      if let selection { s.separate(selection) }
      else { s.separateAutomatically() }
    } label: {
      Text(hasImports ? "Replace All Stems…" : s.p.stems.isEmpty ? "Separate Stems…" : "Separate Again…")
        .frame(maxWidth: .infinity)
    }
    .disabled(hasImports && selection == nil)
    .help(hasImports && selection == nil ? "Auto keeps your imports. Use Isolate Instrument to add a part." : "Run separation")
  }

  private var replacements: [StemKind] {
    if let layout = s.p.automaticParts { return layout }
    return s.p.stems.contains { $0.external == nil } ? s.p.separationModel.slots : SeparationModel.six.slots
  }
}
