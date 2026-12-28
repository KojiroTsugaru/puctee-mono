import SwiftUI

struct PlanEditorPenaltySection: View {
  @Bindable var vm: PlanEditorViewModel
  @State private var adding = false

  var body: some View {
    if adding || !vm.penaltyText.isEmpty {
      PassageField(label: "Late penalty", id: "editor.penalty", value: $vm.penaltyText, capitalization: .sentences)
        .submitLabel(.done)
      if let error = vm.penaltyError { EditorError(error, id: "editor.penaltyError") }
      Button("Remove penalty", systemImage: "minus") {
        vm.penaltyText = ""
        adding = false
      }
      .font(.headline)
      .foregroundStyle(Color(.accent))
      .frame(minHeight: 44)
      .accessibilityIdentifier("editor.removePenalty")
    } else {
      Button("Add penalty", systemImage: "plus") { adding = true }
        .font(.headline)
        .foregroundStyle(Color(.accent))
        .frame(minHeight: 44)
        .accessibilityIdentifier("editor.addPenalty")
    }
  }
}
