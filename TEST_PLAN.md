# Puctee user journey test plan

Use this checklist for the Passage iOS app and FastAPI. Each ID is a family of cases. Run each alternative separately and record exactly which assertions passed. **Release requires the local gates and signed staging review on the same candidate.** A missing provider configuration, failed privacy check or unrun device case holds release.

## Meetup flowchart

[![Signup, friend and plan invites, check-in, trust and penalty review](docs/meetup-journey.svg)](docs/meetup-journey.svg)

The chart follows a shared invitation and a Coffee penalty. See J01–J10 for access, R07–R13 for check-in timing and P04–P06 for who can approve. With no eligible reviewer, a successful submission completes the obligation automatically.

## GitHub Actions

| Event | Backend | iOS |
| --- | --- | --- |
| Pull request to any branch | All PostgreSQL migration and API tests | All Swift tests and five UI smoke tests |
| Push to `main`, including a merge | All backend tests with the previous `main` commit as the migration baseline | All Swift tests, the full UI journey suite and a simulator Release build |
| Manual workflow run | Full backend suite when running Backend | Full iOS suite and simulator Release build when running iOS |

The [PR selection](.github/workflows/ios.yml) checks login validation, signup, explicit Join after sign-in, inbox check-in consent and expiry, and the meetup journey from saved pin through proof review. The full suite also verifies the native location prompt and Settings round trip. Run affected journeys locally before opening a PR. Use the manual iOS workflow for a full check before merging a risky change. The automatic full run on `main` happens after merge.

## How to run

Use a clean worktree, Python 3.11 with [backend development dependencies](puctee-backend/requirements-dev.txt) in `puctee-backend/.venv`, PostgreSQL tools and a local `origin/main` ref. Use a signed-out dedicated iOS 18.5 simulator and Xcode 26 or later. Set `SIMULATOR_ID` to its UDID from `xcrun simctl list devices available`. Keep personal accounts and production settings out of the run.

In a fresh checkout only, generate the ignored simulator settings from the public examples in [iOS CI](.github/workflows/ios.yml). Preserve any existing files. For a signed staging build use the [iOS setup](puctee-ios/README.md) and [provider registration](puctee-backend/README.md#provider-sign-in) instead.

```bash
(
  set -euo pipefail
  cd puctee-ios
  for file in BuildEnvironment.swift GoogleStaging.xcconfig GoogleProduction.xcconfig; do
    test ! -e "puctee/Environment/$file" || exit 1
  done
  python3.11 -m unittest test_configure
  sed -n '/^          {$/,/^          }$/p' ../.github/workflows/ios.yml | python3.11 configure.py
)
```

Check that port 18765 is free. Start one fixture from the repository root in a separate terminal **before both Swift and UI tests**. Restart after API or fixture changes. Stop only this instance with Ctrl-C when done.

```sh
cd puctee-backend
.venv/bin/python -m scripts.journey_server
```

The fixture uses a temporary SQLite database on loopback. It runs no worker. Its schedule, expire, fault and submission controls exist only in the test server. The Debug simulator uses the separate journey Keychain namespace. Run one UI suite at a time against each fixture because a settlement sweep can resolve other expired plans.

Run the gates from the repository root. The HTTP journeys use isolated SQLite. The migration check starts a disposable PostgreSQL cluster, verifies clean and upgrade paths and runs the full backend suite including races. Never point either suite at shared data.

```bash
(
  set -euo pipefail
  : "${SIMULATOR_ID:?Set the dedicated simulator UDID}"
  unset MIGRATED_TEST_DB ARRIVAL_TEST_DB
  curl -fsS http://127.0.0.1:18765/ready
  (
    cd puctee-backend
    source .venv/bin/activate
    export DATABASE_URL=postgresql://localhost/unused SECRET_KEY=ci-only
    export APNS_TEAM_ID=test APNS_AUTH_KEY_ID=test APNS_BUNDLE_ID=test
    export APNS_USE_SANDBOX=true APNS_AUTH_KEY="" ENVIRONMENT=development
    export SUPABASE_URL="" SUPABASE_SECRET_KEY="" SUPABASE_SERVICE_ROLE_KEY=""
    python -m pytest tests/test_journeys.py -q
    ./scripts/check_migrations.sh
  )
  cd puctee-ios
  python3.11 -m unittest test_configure
  xcrun simctl bootstatus "$SIMULATOR_ID" -b
  project=(-project puctee.xcodeproj -scheme puctee -disableAutomaticPackageResolution
           -destination "platform=iOS Simulator,id=$SIMULATOR_ID")
  xcodebuild "${project[@]}" -parallel-testing-enabled NO -only-testing:pucteeTests test
  xcodebuild "${project[@]}" -parallel-testing-enabled NO \
    -only-testing:pucteeUITests/SignedInJourneys \
    -only-testing:pucteeUITests/pucteeUITests/testSignupRequiresName \
    -only-testing:pucteeUITests/pucteeUITests/testLoginStartsDisabled test
  xcodebuild "${project[@]}" -configuration Release build
)
```

Verify discovery, zero failures, zero skips and no expected failures. Include `ArrivalReminderTests`, `LiveMapTests`, `SharedInvitationTests`, `CheckInConsentTests`, `testPreviewJoinAndRestore` and `testSignupAndPasswordRules`. Check both callback schemes, entitlement, localized permission strings and push keys in the built app. Check Release for the absence of fixture launch arguments, loopback endpoints and sample assets.

**Coverage key** — Swift means model, coordination or hosted view tests. UI means XCUITest against the isolated app. API means in-process HTTP tests. PostgreSQL includes concurrency and migration tests. Device means verification on a signed build is required. Coverage applies only to the named assertions. The [backend tests](puctee-backend/tests), [Swift tests](puctee-ios/pucteeTests) and [UI journeys](puctee-ios/pucteeUITests/pucteeUITests.swift) are the executable cases.

**Priorities** — P0 covers the core journey, data loss and privacy. P1 covers remaining features and recovery. P2 covers compatibility and presentation.

## Simulator matrix

Run the same candidate on an iPhone 16 at 393 × 852 in light appearance and an iPhone SE (3rd generation) at 375 × 667 in dark appearance. Repeat language, appearance and text-size variants. Use English and Japanese, default text, large Dynamic Type and accessibility sizes, including the largest for onboarding. Set appearance with `xcrun simctl ui "$SIMULATOR_ID" appearance dark` or `light` before launching. Compare the synthetic attachments against the pinned review at `3566218:docs/ios-ui-exploration/passage-c1-locations.html`. Apply the privacy requirements below wherever examples differ.

| Group | Executable checks | Visual and interaction review |
| --- | --- | --- |
| Schedule and detail | `ScheduleTests`, `PlanDetailTests`, `testScheduleAndAccountAtAccessibilitySize`, `testNearestTicketOpensMapsSeparatelyFromDetails`, `testMeetupSettlementRefreshesOwnerBeforeOpeningResult` | Nearest ticket and Route are independent. Check empty, loading, retry, Later, In progress, pending actions, Past and lost access. |
| Login and signup | `PassageAppearanceTests`, `EmailOnboardingTests`, `ProviderSignInTests`, `testWelcomeAtAccessibilitySize`, `testAccessibleFormFieldsAndDismissal` | Long labels, keyboard, assertions for disabled controls, retry and cancellation, no provider simulation in Release. |
| Arrival | `ArrivalResultTests`, `testArrivalOverEditorAndInvitationRetainsDraft`, `testMissedResultBeforeAndAfterSettlementAndRelaunch` | Active prompt over sheets, return to draft, result then trust, retry with no fabricated distance. |
| Location and permissions | `LiveMapConsentTests`, `PassageLocalizationTests`, `testLiveMapStartsPrivateAndClosesAfterReschedule`, `testCheckInRequestsLocationAfterConsentAndHandlesDenial` | Position, focus, compact map, empty stream, sharing off by default, localized OS purposes. Check that only confirmation triggers the permission alert and denial sends no reading. |
| Create and edit | `PlanEditorTests`, `LocationPickerTests`, `PlaceSearchTests`, `testCreateRetryEditAndReload`, `testEditorAccessibilityAndSearchLabels`, `testPickerSearchAndCustomPin` | Dismiss a selection, reuse history, long labels, search cancellation, offline retry, same-ID edit and reload. |
| Invitations | `InvitationTests`, `testMeetupCodeWaitsForExplicitJoin`, `testHostInvitationControls`, `testInboxRetainsOnlyRevalidatedInvitations` | Preview name without a pin, policy changes, both native share sheets, explicit Join, removal and session lifetime. |
| Proof and review | `PenaltyProofTests`, `testProofRetryAndAutomaticCompletionAfterLastBlock`, `testPeerReviewRevalidationAndDecisions` | Photos cancellation, keyboard, retained draft, waiting, stale decision and one final status. |
| Friends and notifications | `InboxTests`, `testInboxSeparatesMessagesFriendsAndProof`, `testFindPeopleAndRefreshFriendship` | Independent counts, empty lists, stale responses, partial failures, retry, no peer statistics. |
| Account and safety | `ProfileTests`, `AccountSafetyTests`, `testOnlyOwnerSeesOneSharedRecord`, `testReportBlockAndUnblock`, `testLogoutFailureAndSessionSwitch` | Drawer, photo, identity, owner metrics, reports, confirmation, sign-out and deletion recovery. |

**Integrated case C01** — Run `testCompleteMeetupFromSavedPinToPeerReview`. Complete a meetup, make its former guest the new host and preserve both coordinate values through reuse, save and edit. Change access, switch accounts, reopen the preview from Notifications, explicitly join and open Maps. Expire the new plan with the app closed. Relaunch, read a missed result, submit proof, switch back, approve once and compare profile totals and membership with HTTP reads. Only the author's obligation completes. Run the separate scheduled settlement, consent, no-reviewer and concurrent decision cases too.

For each group inspect labels, reading order, disabled controls, target size of at least 44 × 44 pt, focus after dismissal, Reduce Motion, contrast, truncation and keyboard dismissal. Check slow or failed responses, background, relaunch and account changes. Automation can inspect the accessibility tree. Confirm actual VoiceOver speech, focus movement, gesture order and permission changes manually. Use synthetic content and omit links, invitation codes, photos of people, credentials and exact locations from attachments and reports.

## First full device run

**Pending until signed staging verification.** Use two physical staging phones with separate accounts plus an unrelated account C. Record the exact iOS and API revisions, build number, OS, language, permissions and UTC start T. Verify signing entitlements, callback routing, provider allowlists and separate staging and production session namespaces. Use disposable accounts and synthetic images. Verify push transport and storage access controls before testing with hosted services.

1. Run A11–A13 independently for Apple and Google from welcome, login and signup. Verify Apple relay, chooser or system-sheet cancellation, recovery, signed-out invitation continuation and provider binding removal. Repeat email signup without a photo and with a photo. Relaunch and check initial identity, metrics and lists.
2. A finds B and sends a request. Check both pending lists. B declines. A retries and B accepts. Verify exactly one friendship. Inspect B from A, C and a blocked account. Only B receives B's email, metrics or arrival result, including in the accessibility tree and API.
3. A schedules Lunch for T at least 20 minutes ahead with a pin and Coffee penalty. Turn on Friends only and copy the link. B previews the meeting point name, closes the sheet and reopens from Notifications. Confirm no exact pin, map, route, membership or reminder before explicit Join. Repeat by code, dismissal, sign-out, revocation, changed policy and expiry. After Join check the exact pin and roster on both phones and directions with and without Google Maps installed. C has no access.
4. At T−10 minutes opt in on both phones. Test foreground and background access, turning sharing off, blocking and loss of permission. At T verify cutoff. Keep A active and open B's reminder from the background. Repeat with a cold launch and denied notifications. No arrival POST before confirmation. Confirm both before T+60 seconds with A at the pin and B far away. Each total increases once and only B owes Coffee.
5. Check In progress through settlement and then Past. On a separate plan miss check-in, relaunch and read the stored outcome without a prompt, new location fix or POST. Reuse the completed pin and verify it survives an edit and reload.
6. B submits a comment. A declines. B resubmits with a synthetic image. A opens the sandbox push and approves. Verify one completion timestamp, no outstanding action and unchanged trust totals. Repeat with no eligible reviewers and with the last eligible reviewer removed during review.
7. Sign B out and C in on the same phone. Confirm no B profile, email, invitation, map, reminder, proof or push action survives. Verify the same boundary on deletion. Clean up disposable accounts, images, test memberships and pending notifications through approved staging procedures.

## Case catalog

### Registration, sessions and account

| ID | Priority | Steps and expected result | Coverage |
| --- | --- | --- | --- |
| A01 | P0 | Fresh launch → Sign up with email. Empty and whitespace names disable Next. Enter Alex and advance to username. | UI testSignupRequiresName |
| A02 | P1 | Go back at each signup step, edit earlier values and continue. Preserve intended fields, clear stale errors and allow cancellation. | Swift EmailOnboardingTests and UI back navigation |
| A03 | P0 | Try empty, taken and available usernames, malformed and duplicate emails, then valid values. Only valid unique values advance. Race two signups for one identity and persist one account. | UI availability, API identity validation and PostgreSQL race |
| A04 | P0 | Require at least 8 characters including an uppercase letter, a lowercase letter and a digit. Try 7 and 8 characters, omit each required type separately and mismatch confirmation. Feedback must match the rule. Enable Next only for a valid matching pair. | API rule variants, UI valid pair and mismatch |
| A05 | P0 | Finish with no picture, chosen picture, cancelled picker and upload failure. Double tap finish or retry after timeout. Verify one usable account and correct avatar or fallback. | Swift retry, skip and double tap. UI registration and picker. Device hosted upload |
| A06 | P0 | Open Login. Email and secure password appear with submit disabled. Try short, wrong and valid credentials. Verify correct account after relaunch. | UI testLoginStartsDisabled, testSignupAvailabilityAndFailedLogin, restore and API login |
| A07 | P0 | Refresh a session, read profile, log out and retry refresh. Expect denial. Also test revoked session on cold launch, offline refresh and simultaneous expired requests. | API refresh, logout and access and refresh token denial |
| A08 | P0 | Cancel logout, confirm logout, switch accounts. Clear the old account's cached plans, profile, pending actions, reminders and live connection. | UI testLogoutFailureAndSessionSwitch, Swift session cleanup and API logout |
| A09 | P0 | On a disposable account cancel deletion, then confirm with friends, shared plans and requests. Verify login fails, other users retain their accounts and no orphaned action crashes a screen. | UI testAccountPhotoCancelAndDeleteRecovery and API test_A09_host_deletes_account. Recheck completed group plans after host deletion |
| A10 | P1 | Open the account drawer, My profile and a friend’s profile. Replace the owner photo, cancel and reload. Verify names, initials, counts and owner-only actions. | UI owner, drawer and photo recovery. Swift AccountSafetyTests |
| A11 | P0 | For Apple and Google independently, create a new account with a verified email. Accept a verified Apple relay address. Missing or unverified email stops signup without saving a user, identity or trust record. Allow retry or email signup. | Provider API, Swift ProviderSignInTests and UI fallback. Device real providers |
| A12 | P0 | Return with a valid linked identity and no repeated name or email. Verify the same account, email and session after relaunch. Deny password login for provider-only accounts. Reject a collision without merging. Cancel, retry and resume an invitation without joining. | API identity and deletion, Swift cancellation, continuation and session save. Device callback and revocation |
| A13 | P0 | Reject invalid issuer, signature, audience, nonce, expired or replayed challenge and duplicate enrollment. Race two signups. Confirm one identity and one trust record. Delete and check binding removal and revocation failure guidance. | API, PostgreSQL concurrency, migration and privilege checks. Swift callback isolation |
| A14 | P0 | Only the owner receives their email, including a relay address, and can open trust, streak, lateness and arrival history. Inspect responses, roster, peer views and accessibility output before and after switching users. No extra owner read from a peer view. | API redaction, Swift ProfileTests and UI testOnlyOwnerSeesOneSharedRecord. Device VoiceOver |

### Friends and plan membership

Shared links and codes have the same access policy. The host chooses **Friends Only** by default or **Anyone with the link**. Both require sign-in and a valid credential. A block in either direction overrides access. Test the server rules before the UI, reproduce failures before changing behavior and rerun the cases after refactoring.

#### Shared invitation cases

Use A as host, B as A’s friend and C as a non-friend unless a case changes the relationship. Exercise each method separately on fresh plans. For every denied join, verify no new membership, reminder, live location access or check-in obligation. The API cases in tests/test_journeys.py run with both credential types. The simulator joins by code. URL parsing and callback routing also have Swift coverage.

| ID | Priority | Steps and expected result | Coverage |
| --- | --- | --- | --- |
| J01 | P0 | A creates a shared invitation. On iOS, Friends only starts off. Copy the link and check for “Copied”. B opens the link or enters the code, reviews the plan and backs out. No membership changes. Open a shared link while signed out, sign in and require an explicit Join. | API, signed-in code preview UI, Swift link callback |
| J02 | P0 | With Friends Only on, B joins. C cannot join even if C is friends with B. C can request friendship with A. Pending and declined requests grant no access. Once A accepts, C can return and tap Join. | API indirect friendship, UI decline, retry, accept and join by code |
| J03 | P0 | A selects Anyone with the link. C joins without becoming a friend. A and C see matching rosters and C receives the plan reminder. | API open access by token and code |
| J04 | P0 | Remove A–B friendship after preview and before Join. Friends Only denies B. Repeat after B has joined and verify B remains a participant. Test blocks in both directions before Join under both settings. Each block prevents joining. | API friendship changes and both block directions |
| J05 | P0 | Only A can change access, regenerate or revoke the invitation. Switch from open to restricted after C previews and deny C at Join. Regeneration invalidates both old credentials. Revocation disables both methods. Existing members remain joined. | API and UI testHostInvitationControls including native share cancellation |
| J06 | P0 | Links and codes stay valid until T unless revoked or regenerated. Test an eligible join just before T and deny it at or after T by server time. Reject bare plan IDs, malformed, expired or wrong-plan credentials and deleted or cancelled plans. | API expiry, invalid input, cancellation and deletion |
| J07 | P0 | Double tap Join, retry after a lost response and race a link against its code for the same user. Verify one roster entry and one reminder after refresh. | API retry and PostgreSQL race |
| J08 | P0 | Before T, test voluntary departure and host removal separately. Both clear member access, reminders and live markers. After leaving voluntarily, B can rejoin with the same link or code. After host removal, B needs a regenerated link or code. Recheck eligibility in both cases. | API leave and removal, UI detail recovery and lost membership |
| J09 | P0 | Create and edit plans without a friend picker. Verify no individual plan invitation inbox, accept or decline actions or plan invitation pushes. Legacy requests cannot add members. Existing joined members retain access. Friend requests and their notifications still work. | API retirement and editor regression. Device push |
| J10 | P0 | Before joining show only title, host, start, meeting point name and penalty. No map, coordinates, roster or directions. Close to keep one in-memory row per plan, reopen from Notifications, revalidate and await explicit Join. Keep retry after outage. Clear on Join, dismissal, sign-out, account change, relaunch, expiry or confirmed invalidity. | Swift InvitationTests, UI retention, retry and expiry, API preview contract. Device real link |

#### Friend and plan regression cases

| ID | Priority | Steps and expected result | Coverage |
| --- | --- | --- | --- |
| F01 | P1 | Find people from empty and populated lists. Search exact, partial, punctuation, empty and unknown names. Clear rapidly. Blocked people and stale results stay hidden. | API search, Swift InboxTests and UI Japanese retry |
| F02 | P0 | Send A→B, check sent and received, repeat and attempt sender response. Only one pending request, only B can decide. | API test_friend_lifecycle and UI inbox |
| F03 | P0 | Decline, replay, reinvite, accept and replay. Refresh both lists. Remove from B and verify removal for A too. | API test_friend_lifecycle and UI decline, retry and accept |
| F04 | P1 | Send from profile and search, race reciprocal requests, try self and existing friend. Verify one relationship at most and consistent action buttons. | UI search and profile, API reciprocal requests and PostgreSQL acceptance and block race |
| F05 | P1 | Open a shared link with and without the app installed. Check app routing, landing page and fallback. Missing or invalid credentials grant no membership. | API landing and iOS URL parser, install fallback manual |
| G01 | P0 | Switch upcoming and past, reload, open detail, fail loading then Reload. Empty, mixed, cancelled and long lists show correct section and no duplicates. | Swift ScheduleTests and UI host, guest, unavailable, retry and account switch |
| G02 | P0 | Submit blank or whitespace title, past time, missing name or missing pin. Show field errors and create nothing. Correct each and submit once. | API and Swift validation. UI filtered title correction |
| G03 | P1 | Search a place, change map pin, dismiss and reopen. Edit date and time across midnight, DST and different device zones. Both devices show the same instant and pin. | Swift date and search, UI picker, history and offline retry. Device live ranking, DST and time zone change |
| G04 | P0 | Create a solo plan, then one for sharing. Add, edit and remove penalty text. Close the sharing sheet and reload. Only the creator starts joined. | API add, edit and remove. UI testCreateRetryEditAndReload |
| G05 | P0 | Preview and cancel, then explicitly join via J01–J03. Refresh both accounts and verify full member access and reminders only after joining. | API and UI cancel, join and restore |
| G06 | P0 | Only the creator can edit title, location, penalty and time or remove another participant. Refresh both devices and verify J08. | API access, UI host controls and guest roster |
| G07 | P0 | Cancel deletion then confirm. Open stale detail, invitation and reminder. No active plan or check-in remains. | UI host deletion recovery, API deletion and Swift reminders |
| G08 | P1 | Share with several users. One joins, one cancels preview and one ignores the link. Race a second join with a host edit. Verify roster and saved edits after reload. | PostgreSQL concurrent edit and join |
| G09 | P0 | Across more than 50 plans order by start and ID, show one nearest future ticket and keep Later chronological after append or edit. Route from ticket or detail to the exact saved point. No invented default pin. No route in Past. | Swift ScheduleTests, PlanDetailTests and UI Apple Maps. Device Google Maps |
| G10 | P0 | At T move an active meetup into In progress. Keep it there through the viewer’s check-in, other members’ window and delayed settlement. Exclude historical disabled records. At completion or cancellation show it in Past once, with actionable rows first. Refresh the owner summary without opening a result. | Swift schedule transitions, API per-viewer fields and bounded queries, UI settlement |
| G11 | P0 | Use only the owner’s completed visits. Keep the newest label per six-decimal coordinate key and preserve the original precision. A cancellation, back gesture, denied location or stale search cannot change the saved pair. Confirm reuse after edit, reload and account switch. | Swift LocationPickerTests and PlaceSearchTests, UI history and C01 |

### Arrival, trust and live map

| ID | Priority | Steps and expected result | Coverage |
| --- | --- | --- | --- |
| L01 | P0 | Grant Always, While Using, deny, restrict, change in Settings and return. Verify appropriate prompt, recovery and no unauthorized sharing. | Swift LiveMapConsentTests, UI denial and settings guidance. Device permission changes, background access and restrictions |
| L02 | P0 | Compare solo, invitation preview, joined pair and outsider before T−15m, at T−15m and at T. Only eligible participants share during the allowed interval. Block an existing participant mid-session and verify both immediately lose each other’s markers and receive no further updates from each other (M02). | Swift exact cutoff and block, PostgreSQL live tests. Device end to end |
| L03 | P0 | Open participant map, move both devices, interrupt network and reconnect. Check fresh markers, no duplicated markers and expired samples removed. | Swift snapshots, UI offline, PostgreSQL socket tests. Device real relay and reconnection |
| L04 | P0 | Remove member, reschedule, delete or log out while connected. Verify old socket stops receiving and stale markers disappear. | UI reschedule, Swift session cleanup, PostgreSQL stream revocation |
| R01 | P0 | Join, reschedule and remove across overlapping plans. Check notification count, title, time, destination and cancellation even outside first page. | Swift reminder lifecycle, API all pages. Device OS scheduling |
| R02 | P0 | Submit at T−1s, T, T+59s and T+60s on fresh plans. Before T reject, during window require GPS, at expiry settle late even without GPS. | Existing window tests |
| R03 | P0 | During window submit 99m, 100m, 101m and invalid coordinates. Up to 100m counts on time, farther counts late, malformed input never settles. | Existing distance tests, API at pin and far away |
| R04 | P0 | Replay with changed position, race a retry against missed-arrival worker, then reopen. First result wins, totals change once. Skip cancelled and historical plans. | PostgreSQL settlement races, API repeat reads and Swift replay |
| R05 | P0 | Miss a reminder with app terminated or GPS denied. After worker settlement reopen results and trust page. One late result and one required penalty for a plan with Coffee. | UI missed result, settlement and penalty. API worker and result reads. Device GPS denied |
| R06 | P1 | Complete on time twice, late once and on time again. Compare result pager, home and profile after relaunch. Totals, current streak, best streak and score agree. | API streak and score, Swift ProfileTests and UI summary refresh |
| R07 | P0 | Away at T. Test both background and terminated. Tap the notification at T+10s. After launch show one “Check in now?” modal for the correct plan. No arrival POST before confirmation. Confirm at the pin before expiry and verify one on-time result. | Swift tap and confirmation, real notification delivery planned |
| R08 | P0 | Keep the app active from T−30s through T on Home, plan detail and another screen. Show one confirmation modal at T without a notification tap, even with location allowed. Confirm 1 km away on a plan with Coffee. Expect one submission, one late result and one penalty. | UI foreground prompt above editor or invitation and decline. Swift injected fixes. Device GPS |
| R09 | P0 | Open the app directly at T+10s without tapping a reminder. Test resume and cold launch with location allowed. Show one confirmation modal. Only after confirmation, obtain a fresh location and send one arrival POST on a healthy network. Expect on time at the pin and late 1 km away. | Swift confirmation and submission with injected location, real GPS planned |
| R10 | P0 | Stay backgrounded or terminated through T+60s. Repeat with notifications denied. Verify no automatic arrival POST, no early miss and one missed result after server settlement. Open the stale reminder and verify no fresh GPS request or second trust update. | API worker and replay, UI missed-result relaunch, Swift stale tap. Device delivery |
| R11 | P0 | For each of R07–R09, decline or leave the prompt unanswered. Verify no silent submission and one miss at expiry if still unsubmitted. Confirm at T+59s with the request reaching the server before expiry, then repeat at T+60s. Only the first can qualify. | UI decline and API deadline |
| R12 | P0 | Race the scheduled trigger with a modal confirmation, duplicate notification tap or rapid background and resume. Delay the API response. Suppress duplicate submissions and stale prompts. Verify one result, one trust update and at most one penalty per participant per plan. | Swift duplicate confirmation and overlapping events, server replay |
| R13 | P0 | Read GET /api/plans/{plan_id}/me/arrival-result from detail and an expired reminder. Expect 202 before settlement, 200 for the member’s stored result and 404 for unavailable, historical or unauthorized records. Missing distance stays absent. Repeat after relaunch with zero GPS calls, zero arrival POSTs and unchanged totals. | API authorization, Swift ArrivalResultTests and UI read and submission counts |

### Check-in triggers at the scheduled start

T is the scheduled start. Use a fresh plan per variant. The server accepts a valid check-in from T inclusive until T+60 seconds exclusive. If none arrives in time, record one miss as late with no distance. A user away at T can still check in through R07 or R09 before expiry.

**Every check-in requires explicit confirmation.** Show “Check in now?” when the user taps a reminder (R07), is already in the foreground at T (R08) or opens the app directly during the window (R09). A reminder tap, app launch or location permission alone never authorizes submission. After confirmation, obtain a fresh location and submit once. Show the result separately. Declining or ignoring the prompt never triggers a fallback submission.

### Penalties and review

| ID | Priority | Steps and expected result | Coverage |
| --- | --- | --- | --- |
| P01 | P0 | A on time cannot submit. B late submits comment, sees pendingApproval, retries and gets no duplicate. A sees one matching request. | API pending fixture and UI submission |
| P02 | P0 | A approves B's pending request. Expect approved, correct reviewer, completed for B and replay rejected. | UI testPeerReviewRevalidationAndDecisions and C01. API and PostgreSQL replay |
| P03 | P0 | A declines. B returns to required, duplicate decline fails and retry creates a new pending ID. | API test_decline_and_resubmit and simulator retry |
| P04 | P0 | Submit with zero eligible reviewers, including solo and all peers blocked in either direction. Expect approved, completed once and no push. Failed submission stays required. Removing the last reviewer auto-completes only submitted pending proof. Unblocking never reopens it. | API and PostgreSQL final-block races. UI retry with no reviewer |
| P05 | P1 | Try empty, comment only, proof only, both, rejected text, picker cancellation, large or invalid images and upload failure or timeout. A failed upload keeps the draft and creates no pending request. Retry successfully and verify one request with the intended proof. | API upload failure and timeout. Swift image processing and retained draft. UI native picker cancellation and retry. Device hosted upload |
| P06 | P0 | A current participant other than the author with no block in either direction can review. Try host and guest. Deny self, outsider, removed member, blocked peer and wrong plan. Keep a request pending while one eligible reviewer remains. Race decisions and the last block. Only the first committed outcome counts and trust stays unchanged. | API eligibility, PostgreSQL races, Swift rights and UI fresh decision checks |
| P07 | P1 | Reopen pending, declined and completed requests from detail and push. Verify correct author, comment, image, timestamp and available actions after refresh. | API request by ID, Swift push routing and UI detail and inbox. Device push |
| P08 | P1 | Test a late arrival with no configured penalty and repeat with an exempt participant. Verify one late result and one trust update, with no penalty obligation, submission action or review request. | API settlement without penalty and with exemption |

### Notifications, moderation and resilience

| ID | Priority | Steps and expected result | Coverage |
| --- | --- | --- | --- |
| N01 | P0 | Allow or deny notifications. Receive and respond to friend requests, refresh and verify empty state. Denied push still permits inbox actions. Verify J09. | UI request decisions and offline retry, API authorization. Device permission and APNs |
| N02 | P0 | Tap arrival or approval push in foreground, background and cold launch. Deliver twice, with missing ID, stale ID or wrong signed-in user. Open at most one authorized destination. | Swift InboxTests, PenaltyProofTests and ArrivalResultTests. API recipient and device registration. Device APNs and reminder tap |
| N03 | P1 | Via notification API create, list, count unread, mark one, mark all and delete. Check two accounts independently and retry missing items. | API lifecycle, Swift paging and UI account isolation |
| N04 | P0 | Register two signed iPhones with sandbox APNs. A edits a shared plan’s time, destination, title and penalty. B receives an alert without private details, A receives none. Check B’s open detail, background refresh and cold tap. Verify B’s local reminder moves to the new time and fires once. | API edit delivery and deduplication, Swift InboxTests, device APNs |
| N05 | P0 | With B’s background refresh disabled, move the start earlier. Verify a backup at the new start if B has no matching local confirmation. Open the alert and confirm no location collection before consent. Repeat after leaving and after expiry to verify no backup. Reopen to clear any obsolete local reminder. | API eligibility, retry and expiry, device APNs |
| N04 | P0 | Track active check-ins, eligible proof reviews, retained invitation previews and incoming requests separately from unread account messages. Close, retry, approve, dismiss or expire one row. Verify counts, no duplicate destination and no actions for a previous account. | Swift InboxTests, UI inbox and push coordinator tests |
| M01 | P1 | Report profile, plan and penalty request. Exercise each reason, optional description, cancellation, self report and duplicate. Only reporter sees own history. | API validation and history, UI all targets and PostgreSQL duplicate report race |
| M02 | P0 | Cancel a block, confirm, retry, list, unblock and reload. Reject self-blocking. Test both directions. Keep existing memberships, hide live locations from each other and prevent direct interactions. Check search and map actions. Suppress direct requests and their pushes. Verify J04. | API filtering, Swift live block, UI removal from search and inbox. PostgreSQL block races |
| M03 | P1 | Submit filtered and ordinary text in profile, plan and approval forms. Verify feedback, retained edits and consistent saved text on both devices. | API filters, Swift drafts and UI testFilteredPlanDraftCanBeCorrected |
| X01 | P0 | Interrupt signup, friend response, link or code join, plan save, arrival and review before send and after server commit. Retry, refresh both accounts and count records. No duplicate side effects. | API retries, Swift registration, save, arrival and review, UI failure recovery. Device packet loss |
| X02 | P1 | Background or terminate during editor, picker, check-in and modal presentation. Resume on poor network. No stuck loading, stale overlay or silent double submission. | UI interrupted check-in and relaunch, Swift stale response checks. Device poor network |
| X03 | P2 | Repeat onboarding, editor, map and approval with VoiceOver, largest text, dark mode, small screen, Unicode and long names. Controls remain reachable and labeled. | Simulator matrix, accessibility assertions and synthetic attachments. Device manual VoiceOver and motion checks |

## Release checks

Record every signed result with the case ID, build and server revisions, actors, state, start time, expected and actual behavior, redacted evidence, cleanup and any issue. Keep local and signed results separate. Older clients must continue to decode rosters, plans and redacted profiles. The web fallback uses an App Store search until a listing URL exists.

Verify any open privacy, push transport, proof retention and account deletion findings before release. In particular, test a completed three-person plan after the host deletes their account while a guest still needs peer review. A missing plan with an unresolved obligation needs a product and privacy decision. No simulator build, local verifier or isolated HTTP test can substitute for live Apple and Google sign-in, signed device delivery, real permissions, external routing, storage and socket verification.
