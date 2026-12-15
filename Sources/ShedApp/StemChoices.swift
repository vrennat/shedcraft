import ShedCore
import SwiftUI

struct StemChoices: View {
  let s: Session
  let close: () -> Void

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
    Button {
      close()
      s.separate()
    } label: {
      Text(s.p.stems.isEmpty ? "Separate Stems" : "Separate Again")
        .frame(maxWidth: .infinity)
    }
    .disabled(!s.canSeparateStems)
    .help(s.canSeparateStems ? "Detect instruments in the recording."
          : "This mix includes imported parts. Use Replace from File to change a part.")
  }

  private var replacements: [StemKind] {
    if let layout = s.p.automaticParts { return layout }
    return s.p.stems.contains { $0.external == nil } ? s.p.separationModel.slots : SeparationModel.six.slots
  }
}
