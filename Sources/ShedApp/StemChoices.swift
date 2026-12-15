import ShedCore
import SwiftUI

/// Preview the count locally. Only a successful separation changes the project.
struct StemChoices: View {
  let s: Session
  let close: () -> Void
  @State private var selection: SeparationModel

  init(s: Session, close: @escaping () -> Void) {
    self.s = s
    self.close = close
    _selection = State(initialValue: s.p.separationModel)
  }

  var body: some View {
    Picker("Separation", selection: $selection) {
      Text("4 stems").tag(SeparationModel.four)
      Text("6 stems").tag(SeparationModel.six)
      Text("6 · Detailed").tag(SeparationModel.detailed)
    }
    .labelsHidden().pickerStyle(.segmented)
    if selection == .detailed {
      Text("Isolate quiet piano · 328 MB model")
        .font(.caption).foregroundStyle(.secondary)
        .help("BS-RoFormer separates all six parts. The model downloads on first use.")
    }
    Button {
      close()
      s.separate(selection)
    } label: {
      Text(s.p.stems.isEmpty ? "Separate Stems…" : "Separate Again…").frame(maxWidth: .infinity)
    }
    Divider()
    Text("Replace a stem with a file").foregroundStyle(Color.ink)
    replacements
  }

  private var replacements: some View {
    // A generated four-part Other already includes guitar and piano.
    let generated = s.p.stems.contains { $0.external == nil }
    let kinds = generated ? s.p.separationModel.slots : StemKind.allCases
    let columns = kinds.count > 4 ? 3 : 2
    return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns)) {
      ForEach(kinds, id: \.self) { kind in
        Button {
          close()
          s.importFile(kind)
        } label: {
          Text(kind.rawValue.capitalized).frame(maxWidth: .infinity)
        }
      }
    }
  }
}
