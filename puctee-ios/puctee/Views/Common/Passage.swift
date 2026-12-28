import SwiftUI

struct PassageButtonStyle: ButtonStyle {
  enum Kind { case primary, secondary, quiet }
  let kind: Kind
  @Environment(\.isEnabled) private var enabled

  init(_ kind: Kind = .primary) {
    self.kind = kind
  }

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, minHeight: kind == .quiet ? 44 : 52)
      .foregroundStyle(kind == .primary ? Color.passageOnAccent : Color(.accent))
      .background(fill, in: RoundedRectangle(cornerRadius: 16))
      .contentShape(Rectangle())
      .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.52)
  }

  private var fill: Color {
    switch kind {
    case .primary: Color(.accent)
    case .secondary: .passageWash
    case .quiet: .clear
    }
  }
}

/// One paper surface on both sides of the perforation. Its position follows
/// the content when labels wrap or the user changes their text size.
struct PassageTicket<Content: View, Footer: View>: View {
  @ViewBuilder let content: Content
  @ViewBuilder let footer: Footer

  var body: some View {
    VStack(spacing: 0) {
      content
      PassageDivider()
      footer
    }
    .frame(maxWidth: .infinity)
    .foregroundStyle(Color.passageInk)
    .background(Color.passageTicket)
    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    .shadow(color: .black.opacity(0.045), radius: 2, y: 2)
  }
}

private struct PassageDivider: View {
  var body: some View {
    Canvas { context, size in
      let midY = size.height / 2
      var path = Path()
      path.move(to: CGPoint(x: 10, y: midY))
      path.addLine(to: CGPoint(x: size.width - 10, y: midY))
      context.stroke(path, with: .color(.passageSecondary.opacity(0.32)),
                     style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
      for x in [0, size.width] {
        context.fill(Path(ellipseIn: CGRect(x: x - 11, y: midY - 11, width: 22, height: 22)),
                     with: .color(.passageCanvas))
      }
    }
    .frame(height: 22)
    .padding(.vertical, -10.5)
    .accessibilityHidden(true)
  }
}

struct PassageMark: View {
  var size: CGFloat = 35

  var body: some View {
    Image(.passageMark)
      .resizable()
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

struct PassagePin: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 36, y: size.height / 44)
      var pin = Path()
      pin.move(to: CGPoint(x: 18, y: 42))
      pin.addCurve(to: CGPoint(x: 2, y: 18),
                   control1: CGPoint(x: 18, y: 42), control2: CGPoint(x: 2, y: 29))
      pin.addArc(center: CGPoint(x: 18, y: 18), radius: 16,
                 startAngle: .degrees(180), endAngle: .zero, clockwise: false)
      pin.addCurve(to: CGPoint(x: 18, y: 42),
                   control1: CGPoint(x: 34, y: 29), control2: CGPoint(x: 18, y: 42))
      pin.closeSubpath()
      context.fill(pin, with: .color(scheme == .dark ? Color(red: 0.87, green: 0.47, blue: 0.29) : Color(.accent)))
      context.stroke(pin, with: .color(.white), lineWidth: 2.5)
      context.fill(Path(ellipseIn: CGRect(x: 12, y: 12, width: 12, height: 12)), with: .color(.white))
    }
    .frame(width: 34, height: 42)
    .accessibilityHidden(true)
  }
}

struct PassageField: View {
  let label: LocalizedStringKey
  let id: String
  @Binding var value: String
  var secure = false
  var capitalization: TextInputAutocapitalization = .never
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.passageSecondary)
        .accessibilityHidden(true)
      Group {
        if secure {
          SecureField(label, text: $value)
        } else {
          TextField(label, text: $value)
        }
      }
      .focused($focused)
      .autocorrectionDisabled()
      .textInputAutocapitalization(capitalization)
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .frame(minHeight: 48)
      .contentShape([.interaction, .accessibility], Rectangle())
      .onTapGesture { focused = true }
      .accessibilityLabel(Text(label))
      .accessibilityIdentifier(id)
      .overlay(RoundedRectangle(cornerRadius: 11)
        .stroke(focused ? Color(.accent) : .passageSecondary.opacity(0.55),
                lineWidth: focused ? 2 : 1))
    }
  }
}

struct PassageSearchField: View {
  let placeholder: LocalizedStringKey
  let fieldID: String
  let clearID: String
  @Binding var text: String
  var focused: FocusState<Bool>.Binding
  let clear: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(Color.passageSecondary)
        .accessibilityHidden(true)
      TextField(placeholder, text: $text)
        .focused(focused)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .submitLabel(.search)
        .onSubmit { focused.wrappedValue = false }
        .frame(minHeight: 48)
        .contentShape([.interaction, .accessibility], Rectangle())
        .onTapGesture { focused.wrappedValue = true }
        .accessibilityLabel(Text(placeholder))
        .accessibilityIdentifier(fieldID)
      if !text.isEmpty {
        Button(action: clear) {
          Label("Clear search", systemImage: "xmark")
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier(clearID)
      }
    }
    .padding(.leading, 14)
    .padding(.trailing, 6)
    .background(Color.passageTicket, in: RoundedRectangle(cornerRadius: 15))
    .overlay(RoundedRectangle(cornerRadius: 15)
      .stroke(focused.wrappedValue ? Color(.accent) : Color.passageSecondary.opacity(0.35)))
  }
}

struct PassageListRow: View {
  let label: LocalizedStringKey
  let icon: String
  var value: Text?
  var chevron = true
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                              : AnyLayout(HStackLayout(spacing: 10))
    return VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(systemName: icon).dynamicTypeSize(...DynamicTypeSize.xxLarge)
          .frame(width: 24).foregroundStyle(Color(.accent)).accessibilityHidden(true)
        layout {
          Text(label).frame(maxWidth: .infinity, alignment: .leading)
          if let value { value.font(.subheadline.bold()).monospacedDigit().foregroundStyle(Color(.accent)) }
        }
        if chevron {
          Image(systemName: "chevron.forward").font(.footnote).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .foregroundStyle(Color.passageSecondary).accessibilityHidden(true)
        }
      }
      .padding(.vertical, 14).frame(minHeight: 56)
      .contentShape(Rectangle())
      Divider()
    }
    .padding(.horizontal, 20)
  }
}

struct PassageSheetHeader: View {
  let title: Text
  let closeID: String
  let close: () -> Void

  var body: some View {
    HStack {
      title.font(.title3.bold()).accessibilityAddTraits(.isHeader)
      Spacer()
      Button(action: close) {
        Image(systemName: "xmark").frame(width: 48, height: 48)
          .background(Color.passageTrack, in: Circle())
      }
      .accessibilityLabel("Close")
      .accessibilityIdentifier(closeID)
    }
    .foregroundStyle(Color.passageInk)
    .padding(.horizontal, 20)
    .padding(.top, 18)
  }
}
