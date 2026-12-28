import SwiftUI

struct PlanEditorPenaltySection: View {
  @Bindable var vm: PlanEditorViewModel
  @State private var adding = false

  var body: some View {
    let editing = adding || !vm.penaltyText.isEmpty
    if editing {
      PassageField(label: "Late penalty", id: "editor.penalty", value: $vm.penaltyText, capitalization: .sentences)
        .submitLabel(.done)
      if let error = vm.penaltyError { EditorError(error, id: "editor.penaltyError") }
    }
    Button {
      if editing { vm.penaltyText = "" }
      adding = !editing
    } label: {
      Label(editing ? "Remove penalty" : "Add penalty", systemImage: editing ? "minus" : "plus")
        .font(.headline)
        .foregroundStyle(Color(.accent))
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
    .accessibilityIdentifier(editing ? "editor.removePenalty" : "editor.addPenalty")
  }
}
