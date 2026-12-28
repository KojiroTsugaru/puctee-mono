import SwiftUI

struct PlanEditorTitleTextfield: View {
  @Bindable var vm: PlanEditorViewModel

  var body: some View {
    PassageField(label: "Plan name", id: "editor.title", value: $vm.titleText, capitalization: .sentences)
      .submitLabel(.done)
    if let error = vm.titleError { EditorError(error, id: "editor.titleError") }
  }
}
