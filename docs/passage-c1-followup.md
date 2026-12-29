# Passage C1 follow-up implementation plan

29 December 2026 · Branch `feat/passage-c1-followup` · Base `feat/passage-c1` at `b068b24` · Planning only

The December 28 issue report reviewed `ad3b2fc`. This plan starts from the seven later CI, test and iOS compatibility commits. Keep the original implementation plan and review as historical evidence. Release remains on hold.

## Decisions and acceptance criteria

| Choice | What a member should experience | Acceptance test |
| --- | --- | --- |
| 1B · Cancel obligations | When the host deletes their account, the completed meetup disappears for everyone. Nobody owes proof or a review. | Neither guest can reopen the plan or request. Badges clear. Each surviving member’s trust, streak and lateness are identical immediately before and after deletion. |
| 2B · Seven days for disputes | Authorized members can revisit approved proof for seven days, then see the outcome without the photo. | Access ends exactly 168 hours after server approval, including through an old link or a previously opened screen. A delayed cleanup job cannot extend access. |
| 3A · Compact welcome | People can reach invitation entry immediately on short phones at standard text size. | On iPhone SE and iPhone 16, the entire invitation action appears above the bottom safe area and opens without scrolling in English and Japanese. |

**Proposed edge rules.** Deletion takes precedence over the dispute window. Remove hosted proof immediately from access and queue its physical deletion, even on day one. Deleting a proof author does the same for their uploads. Preserve previously settled trust values without replaying or reversing attendance. Pending photos remain available during active review. Retire declined photos on decline and allow fresh submissions. Confirm a maximum age for abandoned pending uploads before enabling real photos. The dispute window adds no new appeal workflow.

## Implementation sequence

### 1. Capture failures and establish the migration baseline

- Extend backend tests in `tests/test_users.py`, `test_journeys.py` and `test_storage.py` under `puctee-backend`. Use an isolated database, fake private object store, controllable UTC clock and synthetic images. Record the current three-person failure with a pending request and a second run with proof still due. Include the two-person control.
- Inspect actual foreign keys, stored trust aggregates, scheduled work and approval paths. Inventory hostless completed plans and legacy proof references with a read-only count report. Missing location alone cannot establish host deletion. Quarantine ambiguous records for review.
- Capture initial welcome frames and accessibility bounds in both languages. Pin the simulator, OS, text size and badge state. Keep fixtures off staging. Record failing assertions before changing behavior.

### 2. Give proof photos a private lifecycle

Work in `app/models.py`, Alembic, `app/core/storage.py`, `app/api/routers/plans/penalty/penalty_requests.py` and `app/services/penalty_review.py`.

- Add nullable private object metadata and an indexed expiry timestamp. Add a durable deletion queue independent of the request and user rows. Use opaque unique keys per upload, including resubmissions. Keep profile pictures on their existing path.
- Route image reads through the authenticated API. Recheck account, current membership, request visibility, blocks in either direction and expiry on every fetch. Return a generic unavailable result for inaccessible images. Stream with private, no-store caching. Never return permanent storage URLs or log image data, object keys or credentials.
- Set expiry once in the approval transaction using `approved_at + 168 hours` for both peer approval and automatic completion without reviewers. Test the status explicitly. Retries, reads and edits cannot restart the clock. Keep outcome and approval time after expiry. Comment-only submissions need no object.
- Enqueue removal transactionally on early retirement. Use an indexed periodic sweep for expired objects. Retry failures with backoff, treat a missing object as success, clear references after removal and monitor oldest overdue item. Reconcile uploads left behind by failed transactions. Verify provider versioning, backups and cache retention separately.
- Test one second before, exactly at and after expiry, worker outage and restart, duplicate jobs, concurrent approval, account switches, blocking, departure and unrelated viewers. Assert zero public reads and no changes to avatar behavior.

### 3. Retire completed meetups when the host deletes their account

In `app/api/routers/users.py`, extend the existing account deletion transaction. It currently removes hosted upcoming plans and then completes requests that lose their last reviewer.

1. Lock affected plans in the same order as submission, settlement and review. Identify hosted completed plans before the host foreign key becomes null. Preserve upcoming cancellation and cover ongoing and cancelled states with explicit regression tests. Avoid expanding the completed-meetup policy to other states.
2. Collect object keys and enqueue cleanup before removing rows. Remove all related approval requests before penalties and plans because request foreign keys can prevent deletion. Clear dependent invitations, memberships, reminders and queued review notifications. Check that reusable locations owned by others survive.
3. Remove the hosted plans and exclude their IDs from `complete_without_reviewers`. Forgiveness must never create a synthetic approval or a trust event. Preserve ordinary guest deletion and final-reviewer behavior on surviving plans. Commit cleanup intent and database changes together. Perform storage I/O after commit.
4. Test two and three members across required, pending, declined and approved states. Race deletion against submission, decision and settlement on PostgreSQL. Verify rollback retains access and creates no destructive job. After commit, assert no list item, detail, request by ID, image, badge or actionable stale notification for either guest. Compare stored and displayed trust stats after relaunch.
5. Dry-run repair for verified historical cases using the same retirement routine. Require reviewed counts and a recovery plan before any shared-data repair.

### 4. Update iOS review and history

- Update the proof model and authenticated image loader, `PlanPenaltyApprovalView`, request sheet, plan detail and inbox. Preserve current authorization checks. On confirmed removal dismiss stale actions, refresh schedule and counts, and show “This meetup is no longer available.” Keep retry for transient failures.
- Show the localized expiration date for an approved photo and retain the outcome after expiry. Distinguish expired photos from comment-only proof. Clear visible images and memory caches on expiry, lost access or account change. Recheck on foreground and discard late responses. Never persist proof to disk.
- Exercise deep links, notification taps, open sheets and relaunch with two surviving accounts. Verify English and Japanese copy, VoiceOver order and large text. Explain the loss of hosted meetups in account deletion confirmation.

### 5. Fit welcome actions on short displays

This work can proceed independently after the baseline. Edit `puctee-ios/puctee/Views/Auth/AuthRootView.swift`. The existing height threshold of 700 points misses some overflowing layouts.

- Select the roomiest layout that fits the actual safe area and content. Reduce gaps and shrink the decorative WelcomeTicket first. Omit decoration if needed. Keep the Passage styling, provider order, legal links, login and invitation actions. Preserve the pending invitation card and its dismissal.
- Keep a single scrollable fallback for large text, errors, progress and long translations. Preserve Dynamic Type, full labels and at least 44-point hit areas. Avoid duplicate accessible controls.
- In `pucteeUITests.swift`, assert the full initial button frame is inside the usable viewport before tapping. Verify code entry, preview without joining, back navigation and pending-invitation recovery. Test Debug with badge and Release without it, both languages, light and dark, default and largest accessible text. At the largest size require scroll reachability and no clipping. Save before and after captures.

## Rollout and remaining release gates

1. **Compatibility and migration.** Determine whether any supported build uses `upload_penalty_proof` in `penalties.py`, which currently reports success without persisting the image. Route supported callers through the same protected path or retire the route with an explicit upgrade response. Test old clients against missing plans and nullable image fields. Gate unsupported photo flows before cutover.
2. **Staging rehearsal.** Apply additive schema changes first. Deploy protected reads, cleanup and compatible clients before enabling private writes. Rehearse migration with synthetic data. Use original approval times for backfill, purge already expired images and isolate unknown timestamps. Verify private copies, retire public originals and invalidate caches. Test saved links separately from API access. Never change a shared avatar bucket wholesale.
3. **Push transport.** In `notificationClient.py` restore certificate and hostname verification, confirm the APNs library uses that context, and remove persistent temporary keys. Test rejected certificates, hostname mismatch, failure cleanup and redacted logs before signed staging delivery. Review legacy files and query logs with operations.
4. **Identity and signed builds.** Verify environment-specific Apple entitlements, profiles, server audiences, Google client IDs and callbacks. Run real signup, return, cancellation, interrupted enrollment, invitation recovery, revocation and deletion for both providers. Confirm staging isolation.
5. **Candidate verification.** Run backend, PostgreSQL concurrency, iOS unit, simulator journey and hosted CI checks on the candidate. Use two signed staging phones plus an unrelated account on matching revisions. Cover revocation, deleted plans, push routing after account changes, location permission recovery, background check-in, live rescheduling, search, VoiceOver and welcome layout. Record build IDs, API revision, outcomes and redacted evidence. Keep every unverified gate open.

**Stop and rollback.** On unexpected deletions, trust drift, unauthorized reads or cleanup backlog, disable affected writes and pause destructive jobs. Keep access checks and expiry enforced. Roll back only to compatible clients and server code. Never restore public proof URLs. Physical deletion is irreversible. Review dry-run counts and approve shared changes separately before executing them.

**Completion evidence.** Track each section against a commit, test command, result and remaining blocker in a follow-up run log. Local checks can close implementation tasks. Release requires verified storage policy, signed provider and device evidence, push verification and a passing candidate.
