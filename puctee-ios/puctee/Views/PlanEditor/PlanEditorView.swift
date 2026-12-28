import SwiftUI

struct PlanEditorView: View {
  private let onCreate: (Plan) -> Void
  @State private var vm: PlanEditorViewModel
  @Environment(\.planManager) private var plans
  @Environment(\.dismiss) private var dismiss

  init(plan: Plan? = nil, onCreate: @escaping (Plan) -> Void = { _ in }) {
    _vm = State(initialValue: PlanEditorViewModel(plan: plan))
    self.onCreate = onCreate
  }

  var body: some View {
    NavigationStack {
      ScrollViewReader { reader in
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            Text("Where shall we meet?")
              .font(.title.bold())
              .accessibilityAddTraits(.isHeader)
            PassageTicket {
              VStack(alignment: .leading, spacing: 16) {
                PlanEditorLocationSection(vm: vm)
                  .id("location")
                PlanEditorDateSection(start: $vm.startTime)
                  .id("date")
                if let error = vm.dateError { EditorError(error, id: "editor.dateError") }
              }
              .padding(18)
            } footer: {
              VStack(alignment: .leading, spacing: 12) {
                PlanEditorTitleTextfield(vm: vm).id("title")
                PlanEditorPenaltySection(vm: vm)
              }
              .padding(18)
            }

            if vm.saveFailed {
              EditorError("Couldn’t save the plan. Please try again.", id: "editor.saveError")
            }
            Button {
              Task {
                await vm.save(send: plans.save, created: onCreate)
                if vm.saved { dismiss() }
                else if vm.locationError != nil { reader.scrollTo("location", anchor: .top) }
                else if vm.dateError != nil { reader.scrollTo("date", anchor: .top) }
                else if vm.titleError != nil { reader.scrollTo("title", anchor: .center) }
              }
            } label: {
              if vm.busy {
                ProgressView().tint(Color.passageOnAccent).accessibilityLabel("Saving plan…")
              } else {
                Text(vm.planId == nil ? "Create plan" : "Save changes")
              }
            }
            .buttonStyle(PassageButtonStyle())
            .accessibilityIdentifier("editor.submit")
          }
          .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color.passageInk)
        .background(Color.passageCanvas)
        .navigationTitle(vm.planId == nil ? "Create plan" : "Edit plan")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.passageCanvas, for: .navigationBar)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", systemImage: "xmark") { dismiss() }
              .labelStyle(.iconOnly)
              .frame(minWidth: 44, minHeight: 44)
              .accessibilityIdentifier("editor.cancel")
          }
        }
      }
    }
    .disabled(vm.busy || vm.saved)
    .interactiveDismissDisabled(vm.busy)
  }
}

struct EditorError: View {
  let message: LocalizedStringKey
  let id: String

  init(_ message: LocalizedStringKey, id: String) {
    self.message = message
    self.id = id
  }

  var body: some View {
    Label(message, systemImage: "exclamationmark.circle")
      .font(.subheadline.weight(.medium))
      .foregroundStyle(Color(.accent))
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier(id)
  }
}

#Preview { PlanEditorView() }
