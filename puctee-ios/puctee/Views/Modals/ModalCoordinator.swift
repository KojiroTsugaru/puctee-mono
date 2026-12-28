//
//  ModalCoordinator =.swift
//  puctee
//
//  Created by kj on 8/21/25.
//

import SwiftUI
import Combine

final class ModalCoordinator: ObservableObject {
  static let shared = ModalCoordinator()
  
  @Published private(set) var current: ModalRoute? = nil
  
  private var queue: [ModalRoute] = []
  private var cancellables = Set<AnyCancellable>()
  
  private init(deepLink: DeepLinkHandler = .shared) {
    deepLink.$pendingPenaltyRequestId
      .compactMap { $0 }
      .receive(on: DispatchQueue.main)
      .sink { [weak self] id in self?.enqueue(.penaltyApprovalRequest(requestId: id)) }
      .store(in: &cancellables)
  }

  func clearSession() {
    queue.removeAll()
    current = nil
    DeepLinkHandler.shared.consume()
  }

  func clearArrivals() {
    queue.removeAll { if case .arrival = $0 { return true }; return false }
    if case .arrival = current { dismissCurrent() }
  }

  func enqueue(_ route: ModalRoute) {
    guard current != route, !queue.contains(route) else { return }
    if let cur = current, route.priority > cur.priority {
      queue.insert(cur, at: 0)
      withAnimation(.easeInOut) { current = route }
      return
    }
    
    // 何も表示していない → すぐ出す
    guard current != nil else {
      withAnimation(.easeInOut) { current = route }
      return
    }
    
    // それ以外はキューへ
    queue.append(route)
  }
  
  func dismissCurrent() {
    DeepLinkHandler.shared.consume() // DeepLink 状態をクリア
    if queue.isEmpty {
      withAnimation(.easeInOut) { current = nil }
    } else {
      let next = queue.removeFirst()
      withAnimation(.easeInOut) { current = next }
    }
  }
}

