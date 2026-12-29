import Foundation
import Testing
@testable import puctee

@MainActor
struct InvitationTests {
  private let code = String(repeating: "A2", count: 8)
  private let token = String(repeating: "_a9-", count: 8)
  private var keys: [Invitation.Credential] { [.code(code), .token(token)] }
  private let start = Date(timeIntervalSince1970: 2_000_000_000)

  private func preview(_ id: Int = 8, at date: Date? = nil) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "id": id, "host": "Han", "title": "Brunch", "place": "West gate",
      "start_time": ISO8601DateFormatter().string(from: date ?? start)
    ])
  }

  @Test func codeAndLinkUseServerFormats() throws {
    #expect(Invitation.Credential.typed(" a2a2 A2A2\na2a2 a2a2 ") == .code(code))
    let suffix = String(code.dropLast(2))
    let invalidCodes: [String] = [
      "", String(code.dropFirst()), code + "A", "A0" + suffix,
      "A8" + suffix, code + "=", "ß" + suffix
    ]
    for bad in invalidCodes {
      #expect(Invitation.Credential.typed(bad) == nil)
    }
    let access = InvitationAccess(friendsOnly: true, code: code, token: token)
    let link = try #require(access.link)
    #expect(link.path == "/invite" && link.query == nil && link.fragment == token)
    #expect(Invitation.token(from: link) == nil)
    #expect(InvitationAccess(friendsOnly: false, code: nil, token: nil).link == nil)
    #expect(InvitationAccess(friendsOnly: true, code: code, token: token + "/").link == nil)
  }

  @Test func signInToPreviewAndReopenNeverJoins() async {
    for key in keys {
      var requests: [String] = []
      let state = Invitation(now: { start - 30 }) { path, body in
        requests.append(path)
        #expect(body == key.fields && body.count == 1)
        return try preview()
      }
      state.receive(key, signedIn: false)
      state.didDismiss()
      await state.load()
      #expect(state.pendingSignIn && !state.presenting && requests.isEmpty)
      #expect(state.preview == nil && state.previews.isEmpty)
      state.accountChanged(from: nil, to: 11)
      #expect(state.presenting && !state.pendingSignIn)
      await state.load()
      #expect(state.preview?.id == 8 && state.preview?.penalty == nil)
      #expect(requests == ["preview"])
      for _ in 1...3 {
        state.close()
        state.didDismiss()
        #expect(state.previews.map(\.id) == [8])
        #expect(state.preview == nil && state.credential == nil && state.destination == nil)
        state.reopen(id: 8)
        #expect(state.presenting && state.preview == nil)
        await state.load()
        #expect(state.preview?.place == "West gate")
      }
      #expect(requests == Array(repeating: "preview", count: 4))
      state.discard()
      state.reopen(id: 8)
      #expect(!state.presenting && state.previews.isEmpty && state.nextExpiry == nil)
      state.accountChanged(from: 11, to: nil)
      state.receive(key, signedIn: false)
      state.discard()
      state.accountChanged(from: nil, to: 12)
      #expect(!state.presenting && state.credential == nil)
    }
  }

  @Test func expireOrChangeAccountClearsSessionOnlyEntries() async {
    for key in keys {
      for next: Int? in [nil, 4] {
        var now = start - 5
        let state = Invitation(now: { now }) { _, _ in try preview() }
        state.accountChanged(from: nil, to: 2)
        state.receive(key, signedIn: true)
        await state.load()
        #expect(state.nextExpiry == start)
        now = start
        state.expire()
        #expect(state.failure == .expired && state.nextExpiry == nil)
        #expect(state.credential == nil && state.preview == nil && state.previews.isEmpty)
        #expect(await !state.join())
        now = start - 5
        state.receive(key, signedIn: true)
        await state.load()
        #expect(state.previews.count == 1 && Invitation().previews.isEmpty)
        state.accountChanged(from: 2, to: next)
        #expect(state.credential == nil && state.preview == nil && state.previews.isEmpty)
        #expect(!state.presenting && !state.pendingSignIn && state.destination == nil)
      }
    }
  }

  @Test func accessCheckedAgainIncludingAfterTemporaryFailure() async {
    for key in keys {
      for status in [403, 404, 410, 422] {
        var failure: Int?
        let state = Invitation(now: { start - 5 }) { _, _ in
          if let failure { throw AuthError.serverError(failure) }
          return try preview()
        }
        state.accountChanged(from: nil, to: 2)
        state.receive(key, signedIn: true)
        await state.load()
        state.close()
        failure = 503
        state.reopen(id: 8)
        await state.load()
        #expect(state.failure == .network && state.preview == nil && state.previews.count == 1)
        failure = nil
        await state.load()
        #expect(state.failure == nil && state.preview?.id == 8)
        failure = status
        #expect(await !state.join())
        #expect(state.previews.isEmpty && state.credential == nil && state.preview == nil)
        #expect(state.failure == (status == 410 ? .expired : status == 403 ? .restricted : .invalid))
        #expect(state.destination == nil)
      }
    }
  }

  @Test func recheckAfterBlockDropsDeniedHostOnlyAndNeverJoins() async {
    var rechecking = false
    var offline = true
    let state = Invitation(now: { start - 30 }) { path, body in
      #expect(path == "preview")
      let first = body == self.keys[0].fields
      if rechecking && first { throw AuthError.serverError(403) }
      if rechecking && offline { throw AuthError.serverError(503) }
      return try preview(first ? 12 : 13)
    }
    state.accountChanged(from: nil, to: 2)
    for key in keys {
      state.receive(key, signedIn: true)
      await state.load()
      state.close()
    }
    #expect(state.previews.count == 2)
    rechecking = true
    await state.recheckAccess()
    #expect(state.previews.map(\.id) == [13])
    #expect(!state.presenting && state.credential == nil && state.destination == nil)
    offline = false
    state.reopen(id: 13)
    await state.load()
    #expect(state.preview?.id == 13)
  }

  @Test func samePlanHasOneEntryAndOneExplicitJoin() async {
    var joins = 0
    var state: Invitation!
    var now = start - 5
    state = Invitation(now: { now }) { path, fields in
      if path == "preview" { return try preview() }
      #expect(path == "8/join" && fields == ["token": token])
      joins += 1
      #expect(await !state.join())
      if joins == 1 { throw URLError(.networkConnectionLost) }
      now = start
      state.expire()
      return Data(#"{"id":8}"#.utf8)
    }
    state.accountChanged(from: nil, to: 9)
    for key in keys {
      state.receive(key, signedIn: true)
      await state.load()
      state.close()
    }
    #expect(state.previews.count == 1 && joins == 0)
    state.reopen(id: 8)
    await state.load()
    #expect(await !state.join())
    #expect(state.failure == .network && state.preview?.id == 8 && !state.joining)
    #expect(await state.join())
    #expect(joins == 2 && state.previews.isEmpty && !state.presenting && state.credential == nil)
    #expect(state.destination == nil)
    state.didDismiss()
    #expect(state.destination == 8)
    state.destination = nil
    state.didDismiss()
    #expect(state.destination == nil)
    #expect(await !state.join())
    state = nil
  }

  @Test func staleRepliesCannotOpenAPreviousAccountsPlan() async {
    for staleAt in ["preview", "8/join"] {
      var state: Invitation!
      state = Invitation(now: { start - 10 }) { path, _ in
        if path == staleAt { state.accountChanged(from: 2, to: 3) }
        return try preview()
      }
      state.accountChanged(from: nil, to: 2)
      state.receive(.code(code), signedIn: true)
      await state.load()
      #expect(await !state.join())
      state.didDismiss()
      #expect(state.previews.isEmpty && state.destination == nil && state.credential == nil)
      state = nil
    }
  }

  @Test func expiredAndRevokedReopensRemoveOnlyAffectedEntries() async {
    var now = start - 5
    var revoke = false
    let state = Invitation(now: { now }) { _, fields in
      if revoke { throw AuthError.serverError(404) }
      if fields["code"] != nil { return try preview(2, at: start + 10) }
      return try preview()
    }
    state.accountChanged(from: nil, to: 2)
    for key in keys {
      state.receive(key, signedIn: true)
      await state.load()
      state.close()
    }
    #expect(state.previews.map(\.id) == [8, 2])
    now = start
    state.expire()
    #expect(state.previews.map(\.id) == [2] && state.nextExpiry == start + 10)
    revoke = true
    state.reopen(id: 2)
    await state.load()
    #expect(state.failure == .invalid && state.preview == nil && state.previews.isEmpty)
  }
}
