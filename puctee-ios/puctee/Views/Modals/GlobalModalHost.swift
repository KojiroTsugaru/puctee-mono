import SwiftUI

/// Attach to the originating scene. A normal SwiftUI overlay is behind
/// presented sheets and covers, which would hide a one-minute check-in.
struct ModalWindow<Content: View>: UIViewRepresentable {
  let visible: Bool
  @ViewBuilder let content: Content

  func makeUIView(context: Context) -> Anchor {
    let anchor = Anchor()
    anchor.isUserInteractionEnabled = false
    return anchor
  }

  func updateUIView(_ anchor: Anchor, context: Context) {
    anchor.update(visible ? content : nil)
  }

  static func dismantleUIView(_ anchor: Anchor, coordinator: ()) {
    anchor.update(nil)
  }

  final class Anchor: UIView {
    private var content: Content?
    private var overlay: UIWindow?
    private weak var previous: UIWindow?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      update(content)
    }

    func update(_ value: Content?) {
      content = value
      guard let value, let window, let scene = window.windowScene else {
        if overlay?.isKeyWindow == true { previous?.makeKey() }
        overlay?.isHidden = true
        overlay = nil
        previous = nil
        return
      }
      if let host = overlay?.rootViewController as? UIHostingController<Content> {
        host.rootView = value
        return
      }
      let host = UIHostingController(rootView: value)
      host.view.backgroundColor = .clear
      host.view.accessibilityViewIsModal = true
      let layer = UIWindow(windowScene: scene)
      layer.windowLevel = .normal + 1
      layer.backgroundColor = .clear
      layer.rootViewController = host
      previous = scene.keyWindow ?? window
      previous?.endEditing(true)
      overlay = layer
      layer.makeKeyAndVisible()
    }
  }
}

struct GlobalModalHost: View {
  @EnvironmentObject private var modal: ModalCoordinator
  @EnvironmentObject private var arrivals: ArrivalCheckCoordinator
  @Environment(\.accountManager) private var account

  var body: some View {
    if let reminder = arrivals.prompts.first {
      ArrivalPrompt(reminder: reminder)
    } else if let active = arrivals.checking.values.min(by: { $0.deadline < $1.deadline }) {
      PassageDialog {
        VStack(spacing: 16) {
          ProgressView("Checking in…")
          Text(active.title).font(.headline)
        }
        .accessibilityIdentifier("arrival.progress")
      }
    } else if let notice = arrivals.notice {
      ArrivalNotice(notice: notice)
    } else if case let .penaltyApprovalRequest(requestId) = modal.current {
      let route = ModalRoute.penaltyApprovalRequest(requestId: requestId)
      PenaltyApprovalModal(approvalRequestId: requestId, isPresented: Binding(
        get: { modal.current == route },
        set: { if !$0 && modal.current == route && !arrivals.presenting { modal.dismissCurrent() } }
      )).id(route.id)
    } else if let reading = arrivals.reading, reading.reminder.userId == account.currentUser?.id {
      ArrivalReadStatus(reading: reading)
    } else if case let .arrival(reminder, result) = modal.current, reminder.userId == account.currentUser?.id {
      ArrivalPagerView(reminder: reminder, result: result) {
        if modal.current == .arrival(reminder, result) { modal.dismissCurrent() }
      }
      .id(reminder.identifier)
    }
  }
}
