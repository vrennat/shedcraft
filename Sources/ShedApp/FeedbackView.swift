import ShedCore
import SwiftUI

struct FeedbackView: View {
  @Bindable var model: FeedbackModel
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Send feedback").font(.headline)
      if model.phase == .sent {
        Text("Sent. Thank you.")
      } else {
        form
      }
      HStack {
        status
        Spacer()
        buttons
      }
    }
    .padding(20).frame(width: 520)
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: 12) {
      TextEditor(text: $model.text)
        .font(.body).frame(height: 120)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
        .disabled(model.phase == .sending)
        .accessibilityLabel("Feedback")
      ScreenshotChoice(model: model)
      Details(model: model)
    }
  }

  @ViewBuilder private var status: some View {
    switch model.phase {
    case .sending: ProgressView().controlSize(.small)
    case .failed(let message): Text(message).foregroundStyle(.red).font(.callout)
    default: EmptyView()
    }
  }

  @ViewBuilder private var buttons: some View {
    if model.phase == .sent {
      Button("Done", action: close).keyboardShortcut(.defaultAction)
    } else {
      Button("Cancel", action: close).keyboardShortcut(.cancelAction)
      Button("Send") { Task { await model.send() } }
        .keyboardShortcut(.return, modifiers: .command).disabled(!model.canSend)
    }
  }
}

private struct ScreenshotChoice: View {
  @Bindable var model: FeedbackModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle("Include a screenshot of this window", isOn: $model.includeScreenshot)
        .disabled(model.screenshot == nil)
      if model.includeScreenshot, let image = model.preview {
        Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 110)
          .overlay(RoundedRectangle(cornerRadius: 3).stroke(.separator))
          .accessibilityLabel("Screenshot preview")
      }
    }
  }
}

/// Every field that goes along with the message, as it will be sent.
private struct Details: View {
  let model: FeedbackModel

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("Sent with your message").font(.subheadline.bold())
      ForEach(model.metadata.lines, id: \.name) { line in
        HStack(spacing: 6) {
          Text(line.name).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
          Text(line.value).textSelection(.enabled)
        }
      }
      Text("A random install ID, with no name or account. No file names, paths or audio.")
        .foregroundStyle(.secondary).padding(.top, 2)
    }.font(.caption)
  }
}
