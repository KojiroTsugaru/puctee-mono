import SwiftUI

struct AuthRootView: View {
  @Bindable var vm: AuthViewModel
  @ObservedObject private var invitation = Invitation.shared
  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .largeTitle) private var headlineSize = 47

  var body: some View {
    ViewThatFits(in: .vertical) {
      welcome(.regular)
      welcome(.compact)
      welcome(.illustration)
      ScrollView {
        welcome(.minimal)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageCanvas.ignoresSafeArea())
    .toolbar(.hidden, for: .navigationBar)
  }

  private enum Layout { case regular, compact, illustration, minimal }

  private func welcome(_ layout: Layout) -> some View {
    let compact = layout != .regular
    let ticket = layout == .regular || layout == .compact
    let headline = compact ? headlineSize * 0.84 : headlineSize
    return VStack(alignment: .leading, spacing: compact ? (ticket ? 8 : 4) : 12) {
      HStack(spacing: 10) {
        PassageMark()
        Text("Puctee").font(.title2.bold())
      }
      .accessibilityElement(children: .combine)

      Text(tagline)
        .font(.system(size: japanese ? headline * 0.81 : headline, weight: .bold))
        .tracking(japanese ? -0.6 : -1.6)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, compact ? 0 : 10)
        .accessibilityAddTraits(.isHeader)

      Text("Pick a spot. Invite friends. Meet on time.")
        .foregroundStyle(Color.passageSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if invitation.pendingSignIn {
        VStack(alignment: .leading, spacing: 10) {
          Label("Plan invitation", systemImage: "envelope").font(.headline)
          Text("Sign in to preview the plan. You can decide whether to join.")
            .accessibilityIdentifier("auth.invitation")
          Button { invitation.discard() } label: {
            Text("Dismiss invitation").frame(minHeight: 44).contentShape(Rectangle())
          }
          .foregroundStyle(Color(.accent))
          .accessibilityIdentifier("auth.dismissInvitation")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.passageTicket, in: RoundedRectangle(cornerRadius: 22))
      } else if ticket {
        WelcomeTicket(compact: compact)
          .padding(.top, compact ? 2 : 6)
          .accessibilityHidden(true)
      } else if layout == .illustration {
        WelcomeIllustration(compact: true)
          .frame(height: 86)
          .clipShape(RoundedRectangle(cornerRadius: 16))
          .accessibilityHidden(true)
      }
      Spacer(minLength: compact ? 0 : 8)
      if let message = vm.error {
        Text(message).font(.subheadline).foregroundStyle(Color(.accent))
          .accessibilityIdentifier("auth.error")
      }
      if let work = vm.work {
        ProgressView { Text(work.label) }.frame(maxWidth: .infinity)
      }
      ProviderButtons(vm: vm, context: .continue)
      Button("Sign up with email") { vm.path.append(.signupName) }
        .disabled(vm.busy || vm.pendingAccount != nil)
        .buttonStyle(PassageButtonStyle())
        .accessibilityIdentifier("auth.signup")
      Button { vm.path.append(.login) } label: {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 6) { loginLabel }
            .fixedSize(horizontal: true, vertical: false)
          VStack(spacing: 4) { loginLabel }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(vm.busy || vm.pendingAccount != nil)
      .accessibilityIdentifier("auth.login")
      AuthLegalNotice()
      if !invitation.pendingSignIn {
        Button { invitation.enterCode() } label: {
          Text("Have an invitation code?")
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .foregroundStyle(Color(.accent))
        .disabled(vm.busy)
        .accessibilityIdentifier("auth.enterCode")
      }
    }
    .padding(.horizontal, 24)
    .padding(.top, compact ? 8 : 16)
    .padding(.bottom, 12)
  }

  private var japanese: Bool { locale.language.languageCode == "ja" }

  private var tagline: AttributedString {
    var line = AttributedString(localized: "See you\nat **10:30.**")
    for run in line.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
      line[run.range].foregroundColor = Color(.accent)
    }
    return line
  }

  @ViewBuilder private var loginLabel: some View {
    Text("Already have an account?").foregroundStyle(Color.passageSecondary).font(.subheadline)
    Text("Log in").foregroundStyle(Color(.accent)).font(.subheadline.bold())
  }
}

struct AuthLegalNotice: View {
  var body: some View {
    Text("By using Puctee, you agree to the Terms of Use and Privacy Policy.")
      .font(.footnote)
      .multilineTextAlignment(.center)
      .foregroundStyle(Color.passageSecondary)
      .frame(maxWidth: .infinity)
      .fixedSize(horizontal: false, vertical: true)
  }
}

private struct WelcomeTicket: View {
  let compact: Bool

  var body: some View {
    PassageTicket {
      WelcomeIllustration(compact: compact).frame(height: compact ? 86 : 130)
    } footer: {
      HStack(spacing: 12) {
        HStack(spacing: -9) {
          ForEach([Color.passageWash, .passageTrack], id: \.self) { color in
            Image(systemName: "person.fill").foregroundStyle(Color.passageSecondary)
              .font(.system(size: 17))
              .frame(width: 35, height: 35)
              .background(color, in: Circle())
              .overlay(Circle().stroke(.passageTicket, lineWidth: 2))
          }
        }
        Text("Hachikō Exit").font(.headline)
        Spacer(minLength: 0)
        Image(systemName: "mappin.circle").foregroundStyle(Color(.accent))
      }
      .padding(.vertical, compact ? 6 : 11)
      .padding(.horizontal, 20)
    }
  }
}

/// A decorative illustration, independent of device location and any real meetup.
private struct WelcomeIllustration: View {
  let compact: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ZStack {
      Canvas { context, size in
        context.scaleBy(x: size.width / 345, y: size.height / 130)
        let night = scheme == .dark
        let bounds = CGRect(x: 0, y: 0, width: 345, height: 130)
        context.fill(Path(bounds), with: .color(night ? Color(white: 0.24) : .passageTrack))
        func line(_ points: [CGPoint], _ color: Color, _ width: CGFloat) {
          var path = Path()
          path.addLines(points)
          context.stroke(path, with: .color(color), style: .init(lineWidth: width, lineJoin: .round))
        }
        line([.init(x: 304, y: -8), .init(x: 327, y: 48), .init(x: 305, y: 114),
              .init(x: 311, y: 138)], .teal.opacity(0.38), 7)
        line([.init(x: -10, y: 79), .init(x: 31, y: 55)], .green.opacity(0.25), 37)
        let street = night ? Color.white.opacity(0.18) : Color.passageTicket
        for x in stride(from: -40, to: 360, by: 35) {
          let start = CGFloat(x)
          line([.init(x: start, y: 0), .init(x: start + 65, y: 130)], street, 2)
        }
        for y in stride(from: 30, to: 310, by: 22) {
          let start = CGFloat(y)
          line([.init(x: 0, y: start), .init(x: 345, y: start - 147)], street, 3)
        }
        line([.init(x: 110, y: -5), .init(x: 170, y: 62), .init(x: 355, y: 45)], street, 9)
        line([.init(x: 73, y: 140), .init(x: 170, y: 62), .init(x: 188, y: -15)], street, 8)
        line([.init(x: 0, y: 60), .init(x: 140, y: -5)], street, 6)
        line([.init(x: -8, y: 134), .init(x: 160, y: 87), .init(x: 350, y: 128)], street, 6)
        for x in [224.0, 231.0] {
          line([.init(x: x, y: 0), .init(x: x + 19, y: 130)], .passageSecondary.opacity(0.48), 4)
        }
        context.draw(Text("Shibuya Sta.").font(.system(size: 10).bold())
          .foregroundStyle(Color.passageSecondary), at: CGPoint(x: 275, y: 94))
      }
      VStack(spacing: 4) {
        Text("Hachikō Exit").font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 5)
          .background(Color(red: 0.16, green: 0.21, blue: 0.19), in: RoundedRectangle(cornerRadius: 8))
        PassagePin()
      }
      .offset(x: 15, y: compact ? 0 : -10)
    }
  }
}

#Preview { AuthRootView(vm: .init()) }
