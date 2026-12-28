import SwiftUI

/// Both native pickers edit the same instant, including across midnight and
/// time zone changes. The controls use the phone's locale and 12/24-hour setting.
struct PlanEditorDateSection: View {
  private enum Selection: String, Identifiable {
    case date, time
    var id: String { rawValue }
    var label: LocalizedStringKey { self == .date ? "Date" : "Time" }
  }

  @Binding var start: Date
  @Environment(\.calendar) private var calendar
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var selection: Selection?

  var body: some View {
    let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12))
                                       : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
    layout {
      let thisYear = calendar.isDate(start, equalTo: .now, toGranularity: .year)
      control(.date, value: thisYear ? Text(start, format: .dateTime.month().day())
                                     : Text(start, format: .dateTime.month().day().year()))
      control(.time, value: Text(start, format: .dateTime.hour().minute()))
    }
    .sheet(item: $selection) { item in
      NavigationStack {
        ScrollView {
          Group {
            switch item {
            case .date:
              DatePicker(item.label, selection: $start, displayedComponents: .date)
                .datePickerStyle(.graphical)
            case .time:
              DatePicker(item.label, selection: $start, displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel)
            }
          }
          .labelsHidden()
          .padding()
        }
        .background(Color.passageCanvas)
        .navigationTitle(item.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { selection = nil }.accessibilityIdentifier("editor.done") }
      }
      .presentationDetents([item == .date ? .height(470) : .medium, .large])
    }
  }

  private func control(_ item: Selection, value: Text) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(item.label).font(.subheadline.weight(.semibold)).foregroundStyle(Color.passageSecondary)
        .accessibilityHidden(true)
      Button { selection = item } label: { value.bold().monospacedDigit() }
        .buttonStyle(PassageButtonStyle(.secondary))
        .accessibilityLabel(item.label)
        .accessibilityValue(item == .date ? Text(start, format: .dateTime.month().day().year()) : value)
        .accessibilityIdentifier("editor.\(item.id)")
    }
  }
}
