# Puctee user journey test plan

Use this checklist for the SwiftUI screens and FastAPI routes. Each ID is a case family. Run each alternative separately. Expected results are acceptance criteria. Coverage indicates which assertions are automated today.

## Meetup flowchart

[![Signup, friend and plan invites, check-in, trust and penalty review](docs/meetup-journey.svg)](docs/meetup-journey.svg)

The chart follows a shared invitation and a Coffee penalty. See J01–J09 for access rules and R07–R12 for check-in timing. Peer approval completes the obligation.

## How to run

From the repository root with the backend development dependencies installed, run these commands in a subshell.

```sh
(
  cd puctee-backend &&
  source .venv/bin/activate &&
  python -m pytest tests/test_journeys.py -v -rx &&
  ./scripts/check_migrations.sh
)
```

The first run uses SQLite when MIGRATED_TEST_DB is unset. The second needs PostgreSQL tools and origin/main. It builds a disposable cluster, verifies migrations and runs all backend tests including concurrency and live location. Never set test database variables to a shared app database. The SQLite fixture only models the session and location columns needed for refresh and logout.

For the configured iOS project, use a signed-out English simulator. Substitute an installed device and runtime as needed.

```sh
cd puctee-ios
xcodebuild test -project puctee.xcodeproj -scheme puctee \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.5' \
  -parallel-testing-enabled NO \
  -only-testing:pucteeUITests/pucteeUITests/testSignupRequiresName \
  -only-testing:pucteeUITests/pucteeUITests/testLoginStartsDisabled
```

For the signed-in simulator tests, regenerate the ignored BuildEnvironment.swift with configure.py as described in the iOS README. Start the disposable fixture in a separate terminal from the repository root.

```sh
cd puctee-backend
.venv/bin/python -m scripts.journey_server
```

Run the simulator command above with `-only-testing:pucteeUITests/SignedInJourneys` in place of the two onboarding selectors. The test server listens on loopback port 18765, uses a temporary SQLite database and never starts the deployed worker. Stop it with Ctrl-C to remove fixture data. The Debug simulator uses a separate journey keychain namespace. CI starts and stops this server automatically.

**Coverage key** — UI means a simulator check. API means an in-process HTTP journey through FastAPI and the database. Existing means supporting tests in tests/test_users.py, test_plans.py, test_arrival.py, test_live.py or test_storage.py. Coverage applies only to the named assertions. Plan means manual or future automation. No current test drives the entire signed-in journey from a phone through a deployed server.

**Priorities** — P0 covers the core journey, data loss and privacy. P1 covers remaining features and recovery. P2 covers compatibility and presentation.

## First full device run

Use two staging devices or simulators with separate keychains. A hosts, B joins and C is an unrelated account. Use unique names and emails per run, synthetic images, simulated locations and test push tokens. Record the build, backend revision, UTC start T, device OS, permission state and generated plan ID. Keep invitation links, codes, passwords, tokens, photos and precise location out of reports.

1. Register A without a photo and B with a photo. Relaunch both. Check identity, initial trust totals and empty lists.
2. A finds B and sends a request. Check both pending lists. B declines. A retries and B accepts. Both see exactly one friend.
3. A schedules Lunch for T at least 20 minutes ahead with a map pin and Coffee penalty. A shares the default Friends Only link. B previews Lunch, checks that no reminder exists yet and taps Join. Repeat with a fresh plan using the invitation code. Both refresh and see the same time, pin and two participants. C sees no private plan or reminder.
4. At T minus 10 minutes let both share location. Verify each sees the other. At T verify sharing stops. Keep A active for the foreground prompt and have B open the reminder from the background. Verify neither device sends an arrival request before confirmation. Confirm both before T+60s with A at the pin and B 1 km away. Reopen results. Both totals increase once, only B is late and owes Coffee.
5. B submits a comment. A declines. B resubmits with a photo. A opens the notification and approves. Verify the same request and proof on both devices, one completion timestamp, no outstanding action and unchanged trust totals.
6. Sign B out and C in on the same device. Confirm no B profile, invite, map, reminder or proof survives in C's session. Remove test data through staging fixtures, including proof objects and pending local notifications.

## Case catalog

### Registration, sessions and account

| ID  | Priority | Steps and expected result                                                                                                                                                                                                                                    | Coverage                                                                    |
| --- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------- |
| A01 | P0       | Fresh launch → Get Started. Empty name disables Next. Enter Alex and advance to username.                                                                                                                                                                    | UI testSignupRequiresName                                                   |
| A02 | P1       | Go back at each signup step, edit earlier values and continue. Preserve intended fields, clear stale errors and allow cancellation.                                                                                                                          | Plan                                                                        |
| A03 | P0       | Try empty, taken and available usernames, malformed and duplicate emails, then valid values. Only valid unique values advance. Race two signups for one identity and persist one account.                                                                    | API identity validation and PostgreSQL signup race |
| A04 | P0       | Require at least 8 characters including an uppercase letter, a lowercase letter and a digit. Try 7 and 8 characters, omit each required type separately and mismatch confirmation. Feedback must match the rule. Enable Next only for a valid matching pair. | API rule variants, UI valid pair and mismatch |
| A05 | P0       | Finish with no picture, chosen picture, cancelled picker and upload failure. Double tap finish or retry after timeout. Verify one usable account and correct avatar or fallback.                                                                             | UI registration without a photo, storage unit tests |
| A06 | P0       | Open Login. Email and secure password appear with submit disabled. Try short, wrong and valid credentials. Verify correct account after relaunch.                                                                                                            | UI login validation, sign-in and relaunch, API email and username login |
| A07 | P0       | Refresh a session, read profile, log out and retry refresh. Expect denial. Also test revoked session on cold launch, offline refresh and simultaneous expired requests.                                                                                      | API refresh, logout and access and refresh token denial |
| A08 | P0       | Cancel logout, confirm logout, switch accounts. Clear the old account's cached plans, profile, pending actions, reminders and live connection.                                                                                                               | UI cancel, confirm and relaunch, existing live logout. Device switching planned |
| A09 | P0       | On a disposable account cancel deletion, then confirm with friends, shared plans and requests. Verify login fails, other users retain their accounts and no orphaned action crashes a screen.                                                                | API test_A09_host_deletes_account |
| A10 | P1       | Open sidebar, My Page, friend list, another profile and trust stats. Replace photo, cancel and reload. Check initials, counts and action visibility for self versus others.                                                                                  | Plan                                                                        |

### Friends and plan membership

Keep friend search, requests, acceptance, removal, profiles and trust scores. Replace individual plan invitations with a shared link and an invitation code for the same plan. The host chooses **Friends Only** (on by default) or **Anyone with the link**. Both settings apply equally to the code. Anyone means any signed-in user with valid access, subject to blocks.

#### Test-first implementation order

Implement this change alongside its tests in the same workstream. Repeat the following cycle for each behavior, starting with the API access rules, then the SwiftUI and web entry points, then retirement of individual plan invitations.

1. **Red** — Write the failing automated test first. Run it against the unchanged implementation and verify it fails for the missing behavior. For example, preview as a friend, unfriend before Join and verify the server denies the request. Run each access case with a link and a code.
2. **Green** — Make the smallest production change that passes that test. Verify membership and reminders after refresh. Enforce access on the server even if the client skips the preview.
3. **Refactor** — Keep tests passing while consolidating shared logic. Run the affected regression suite after each cycle. Record the failing and passing runs by case ID.
4. Before removing the old flow, add failing checks for J09. Migrate the meetup fixture and dependent arrival, live map, reminder and penalty journeys to use the new join flow. Preserve friend request coverage and existing membership protections. Ship the replacement and its passing tests together.

#### Shared invitation cases

Use A as host, B as A’s friend and C as a non-friend unless a case changes the relationship. Exercise each method separately on fresh plans. For every denied join, verify no new membership, reminder, live location access or check-in obligation. The API cases in tests/test_journeys.py run with both credential types. The signed-in simulator uses the code.

| ID  | Priority | Steps and expected result                                                                                                                                                                                                                                                            | Coverage |
| --- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------- |
| J01 | P0       | A creates a shared invitation. Friends Only starts on. B opens the link or enters the code, reviews the plan and backs out. No membership changes. Repeat signed out, sign in and require an explicit Join.                                                                          | API friendship, UI preview and cancel by code |
| J02 | P0       | With Friends Only on, B joins. C cannot join even if C is friends with B. C can request friendship with A. Pending and declined requests grant no access. Once A accepts, C can return and tap Join.                                                                                 | API indirect friendship, UI decline, retry, accept and join by code |
| J03 | P0       | A selects Anyone with the link. C joins without becoming a friend. A and C see matching rosters and C receives the plan reminder.                                                                                                                                                    | API open access by token and code |
| J04 | P0       | Remove A–B friendship after preview and before Join. Friends Only denies B. Repeat after B has joined and verify B remains a participant. Test blocks in both directions before Join under both settings. Each block prevents joining.                                               | API friendship changes and both block directions |
| J05 | P0       | Only A can change access, regenerate or revoke the invitation. Switch from open to restricted after C previews and deny C at Join. Regeneration invalidates both old credentials. Revocation disables both methods. Existing members remain joined.                                  | API management |
| J06 | P0       | Links and codes stay valid until T unless revoked or regenerated. Test an eligible join just before T and deny it at or after T by server time. Reject bare plan IDs, malformed, expired or wrong-plan credentials and deleted or cancelled plans.                                   | API expiry, invalid input, cancellation and deletion |
| J07 | P0       | Double tap Join, retry after a lost response and race a link against its code for the same user. Verify one roster entry and one reminder after refresh.                                                                                                                             | API retry and PostgreSQL race |
| J08 | P0       | Before T, test voluntary departure and host removal separately. Both clear member access, reminders and live markers. After leaving voluntarily, B can rejoin with the same link or code. After host removal, B needs a regenerated link or code. Recheck eligibility in both cases. | API departure, removal and rejoin |
| J09 | P0       | Create and edit plans without a friend picker. Verify no individual plan invitation inbox, accept or decline actions or plan invitation pushes. Legacy requests cannot add members. Existing joined members retain access. Friend requests and their notifications still work.       | API retirement and editor change, device push planned |

#### Friend and plan regression cases

| ID  | Priority | Steps and expected result                                                                                                                                           | Coverage                                                |
| --- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------- |
| F01 | P1       | Find Users from empty and populated lists. Search exact, partial, empty and unknown names. Clear rapidly and verify stale results never replace the latest query.   | API partial and exact search |
| F02 | P0       | Send A→B, check sent and received, repeat and attempt sender response. Only one pending request, only B can decide.                                                 | API test_friend_lifecycle and UI inbox |
| F03 | P0       | Decline, replay, reinvite, accept and replay. Refresh both lists. Remove from B and verify removal for A too.                                                       | API test_friend_lifecycle and UI decline, retry and accept |
| F04 | P1       | Send from profile and search, race reciprocal requests, try self and existing friend. Verify one relationship at most and consistent action buttons.                | API reciprocal requests and PostgreSQL race |
| F05 | P1       | Open a shared link with and without the app installed. Check app routing, landing page and fallback. Missing or invalid credentials grant no membership.            | API landing and iOS URL parser, install fallback manual |
| G01 | P0       | Switch upcoming and past, reload, open detail, fail loading then Reload. Empty, mixed, cancelled and long lists show correct section and no duplicates.             | Existing list and read only                             |
| G02 | P0       | Submit blank or whitespace title, past time, missing name or missing pin. Show field errors and create nothing. Correct each and submit once.                       | API invalid fields |
| G03 | P1       | Search a place, change map pin, dismiss and reopen. Edit date and time across midnight, DST and different device zones. Both devices show the same instant and pin. | Plan                                                    |
| G04 | P0       | Create a solo plan, then one for sharing. Add, edit and remove penalty text. Dismiss celebration and reload. Only the creator starts joined.                        | API add, edit and remove penalty |
| G05 | P0       | Preview and cancel, then explicitly join via J01–J03. Refresh both accounts and verify full member access and reminders only after joining.                         | API and UI cancel, join and restore |
| G06 | P0       | Only the creator can edit title, location, penalty and time or remove another participant. Refresh both devices and verify J08.                                     | API access and removal |
| G07 | P0       | Cancel deletion then confirm. Open stale detail, invitation and reminder. No active plan or check-in remains.                                                       | Existing delete and reminder tests                      |
| G08 | P1       | Share with several users. One joins, one cancels preview and one ignores the link. Race a second join with a host edit. Verify roster and saved edits after reload. | PostgreSQL concurrent edit and join |

### Arrival, trust and live map

| ID  | Priority | Steps and expected result                                                                                                                                                                                                                                                                                       | Coverage                                                                                              |
| --- | -------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| L01 | P0       | Grant Always, While Using, deny, restrict, change in Settings and return. Verify appropriate prompt, recovery and no unauthorized sharing.                                                                                                                                                                      | Plan                                                                                                  |
| L02 | P0       | Compare solo, invitation preview, joined pair and outsider before T−15m, at T−15m and at T. Only eligible participants share during the allowed interval. Block an existing participant mid-session and verify both immediately lose each other’s markers and receive no further updates from each other (M02). | Existing live permissions, expiry and block during stream |
| L03 | P0       | Open participant map, move both devices, interrupt network and reconnect. Check fresh markers, no duplicated markers and expired samples removed.                                                                                                                                                               | Existing live socket tests, map UI planned                                                            |
| L04 | P0       | Remove member, reschedule, delete or log out while connected. Verify old socket stops receiving and stale markers disappear.                                                                                                                                                                                    | Existing revocation and reschedule tests                                                              |
| R01 | P0       | Join, reschedule and remove across overlapping plans. Check notification count, title, time, destination and cancellation even outside first page.                                                                                                                                                              | Existing reminder lifecycle                                                                           |
| R02 | P0       | Submit at T−1s, T, T+59s and T+60s on fresh plans. Before T reject, during window require GPS, at expiry settle late even without GPS.                                                                                                                                                                          | Existing window tests                                                                                 |
| R03 | P0       | During window submit 99m, 100m, 101m and invalid coordinates. Up to 100m counts on time, farther counts late, malformed input never settles.                                                                                                                                                                    | Existing distance tests, API at pin and far away                                                      |
| R04 | P0       | Replay with changed position, race a retry against missed-arrival worker, then reopen. First result wins, totals change once. Skip cancelled and historical plans.                                                                                                                                              | Existing arrival tests, API pending fixture                                                           |
| R05 | P0       | Miss a reminder with app terminated or GPS denied. After worker settlement reopen results and trust page. One late result and one required penalty for a plan with Coffee.                                                                                                                                      | UI missed settlement and penalty request, API worker tests |
| R06 | P1       | Complete on time twice, late once and on time again. Compare result pager, home and profile after relaunch. Totals, current streak, best streak and score agree.                                                                                                                                                | API streak and score |
| R07 | P0       | Away at T. Test both background and terminated. Tap the notification at T+10s. After launch show one “Check in now?” modal for the correct plan. No arrival POST before confirmation. Confirm at the pin before expiry and verify one on-time result.                                                           | Swift tap and confirmation, real notification delivery planned |
| R08 | P0       | Keep the app active from T−30s through T on Home, plan detail and another screen. Show one confirmation modal at T without a notification tap, even with location allowed. Confirm 1 km away on a plan with Coffee. Expect one submission, one late result and one penalty.                                     | UI foreground prompt with decline, on-device GPS planned |
| R09 | P0       | Open the app directly at T+10s without tapping a reminder. Test resume and cold launch with location allowed. Show one confirmation modal. Only after confirmation, obtain a fresh location and send one arrival POST on a healthy network. Expect on time at the pin and late 1 km away.                       | Swift confirmation and submission with injected location, real GPS planned |
| R10 | P0       | Stay backgrounded or terminated through T+60s. Repeat with notifications denied. Verify no automatic arrival POST, no early miss and one missed result after server settlement. Open the stale reminder and verify no fresh GPS request or second trust update.                                                 | Backend test_away_until_deadline_then_open_notification covers settlement and replay. Device planned. |
| R11 | P0       | For each of R07–R09, decline or leave the prompt unanswered. Verify no silent submission and one miss at expiry if still unsubmitted. Confirm at T+59s with the request reaching the server before expiry, then repeat at T+60s. Only the first can qualify.                                                    | UI decline and API deadline |
| R12 | P0       | Race the scheduled trigger with a modal confirmation, duplicate notification tap or rapid background and resume. Delay the API response. Suppress duplicate submissions and stale prompts. Verify one result, one trust update and at most one penalty per participant per plan.                                | Swift duplicate confirmation and overlapping events, server replay |

### Check-in triggers at the scheduled start

T is the scheduled start. Use a fresh plan per variant. The server accepts a valid check-in from T inclusive until T+60 seconds exclusive. If none arrives in time, record one miss as late with no distance. A user away at T can still check in through R07 or R09 before expiry.

**Every check-in requires explicit confirmation.** Show “Check in now?” when the user taps a reminder (R07), is already in the foreground at T (R08) or opens the app directly during the window (R09). A reminder tap, app launch or location permission alone never authorizes submission. After confirmation, obtain a fresh location and submit once. Show the result separately. Declining or ignoring the prompt never triggers a fallback submission.

### Penalties and review

| ID  | Priority | Steps and expected result                                                                                                                                                                                                                                                | Coverage                              |
| --- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------- |
| P01 | P0       | A on time cannot submit. B late submits comment, sees pendingApproval, retries and gets no duplicate. A sees one matching request.                                                                                                                                       | API pending fixture and UI submission |
| P02 | P0       | A approves B's pending request. Expect approved, correct reviewer, completed for B and replay rejected.                                                                                                                                                                  | API test_peer_approval and UI resubmission with API reviewer |
| P03 | P0       | A declines. B returns to required, duplicate decline fails and retry creates a new pending ID.                                                                                                                                                                           | API test_decline_and_resubmit and simulator retry |
| P04 | P0       | Miss solo plan, submit solo request and reload. Verify immediate approval and completed status. Repeat as a group member with peer review required.                                                                                                                      | API test_solo_completion covers solo  |
| P05 | P1       | Try empty, comment only, proof only, both, rejected text, picker cancellation, large or invalid images and upload failure or timeout. A failed upload keeps the draft and creates no pending request. Retry successfully and verify one request with the intended proof. | API invalid proof, timeout and retry |
| P06 | P0       | Any other current participant can approve or decline. Test host and non-host reviewers. Deny self, outsider, removed member and wrong-plan reviews. Race approval against decline. The first committed decision is final for that request. Reject later decisions.       | API self, outsider, wrong plan and PostgreSQL decision race |
| P07 | P1       | Reopen pending, declined and completed requests from detail and push. Verify correct author, comment, image, timestamp and available actions after refresh.                                                                                                              | API request by ID, push manual |
| P08 | P1       | Test a late arrival with no configured penalty and repeat with an exempt participant. Verify one late result and one trust update, with no penalty obligation, submission action or review request.                                                                      | API settlement without penalty and with exemption |

### Notifications, moderation and resilience

| ID  | Priority | Steps and expected result                                                                                                                                                                                                                                                                  | Coverage                                                             |
| --- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------- |
| N01 | P0       | Allow or deny notifications. Receive and respond to friend requests, refresh and verify empty state. Denied push still permits inbox actions. Verify J09.                                                                                                                                  | Simulator friend inbox with APNs disabled, device delivery planned |
| N02 | P0       | Tap arrival or approval push in foreground, background and cold launch. Deliver twice, with missing ID, stale ID or wrong signed-in user. Open at most one authorized destination.                                                                                                         | Plan                                                                 |
| N03 | P1       | Via notification API create, list, count unread, mark one, mark all and delete. Check two accounts independently and retry missing items.                                                                                                                                                  | API notification lifecycle and account isolation |
| M01 | P1       | Report profile, plan and penalty request. Exercise each reason, optional description, cancellation, self report and duplicate. Only reporter sees own history.                                                                                                                             | API profile, plan, penalty request, duplicate, self-report and history |
| M02 | P0       | Cancel a block, confirm, retry, list, unblock and reload. Reject self-blocking. Test both directions. Keep existing memberships, hide live locations from each other and prevent direct interactions. Check search and map actions. Suppress direct requests and their pushes. Verify J04. | API block, requests, search, join and live filtering |
| M03 | P1       | Submit filtered and ordinary text in profile, plan and approval forms. Verify feedback, retained edits and consistent saved text on both devices.                                                                                                                                          | API profile filtering |
| X01 | P0       | Interrupt signup, friend response, link or code join, plan save, arrival and review before send and after server commit. Retry, refresh both accounts and count records. No duplicate side effects.                                                                                        | API plan creation retry, join retry and approval replay |
| X02 | P1       | Background or terminate during editor, picker, check-in and modal presentation. Resume on poor network. No stuck loading, stale overlay or silent double submission.                                                                                                                       | Plan                                                                 |
| X03 | P2       | Repeat onboarding, editor, map and approval with VoiceOver, largest text, dark mode, small screen, Unicode and long names. Controls remain reachable and labeled.                                                                                                                          | Plan                                                                 |

## Release checks

The simulator and isolated API tests cover only the variants identified in the tables. Run the two-device checklist before release with separate accounts, real APNs, location permissions, denied permissions, poor connectivity and storage failures. Confirm platform accessibility with VoiceOver, Dynamic Type and dark mode. The web fallback uses an App Store search until the listing URL is available.

The implementation record `journey-runs.md` sits beside the original `test_plan.md` in `code-x-plans/puctee/`. Record the case ID, build, actors, starting state, steps, expected and actual results, redacted evidence, cleanup and issue link for manual runs.
