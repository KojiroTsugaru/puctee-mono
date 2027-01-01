# Upcoming plan Live Activity

## Goal

For a 19:00 plan, target 18:45 for a Lock Screen and Dynamic Island countdown. Tapping it opens the plan. Request the expanded presentation at 18:45, 18:55, 18:59 and 19:00. At 19:00, show the one-minute check-in countdown for eligible participants, otherwise show “Starting now” briefly. APNs and iOS control actual delivery and dismissal. Measure timing on devices before promising precision.

## Product decisions

- Include hosts and accepted participants in upcoming plans, even when arrival checks are disabled. Exclude pending or rejected invitations, former members and cancelled plans.
- For new starts use the half-open interval [start − 15 minutes, start) in UTC. Catch up on late acceptance, creation, registration or worker recovery within that window. Never initiate a start at or after the meeting time.
- Show one countdown per installation. Choose the earliest start, breaking ties by plan ID. When it ends, reevaluate the next plan immediately. Respect dismissal for that occurrence.
- Show plan title, meeting location name, local start time and countdown on the Lock Screen and expanded Dynamic Island by default, including while locked. No app-level redaction or visibility toggle. Respect system controls. Show the app icon and timer in compact presentation and icon alone in minimal presentation.
- Tapping anywhere opens the corresponding plan detail view in every phase. During the check-in window, show “Tap to check in” beside the remaining time on the Lock Screen and expanded Dynamic Island. The tap opens the plan with the existing check-in confirmation. No buttons. Keep the existing in-app confirmation, location access, arrival reminder and trust rules unchanged.
- Under Settings → Notifications add only “Upcoming plan Live Activities”, on by default. Persist and sync the preference with the installation. Require both this preference and system authorization. Turning it off ends active displays and stops future milestone pushes without disabling ordinary reminders. Reevaluate upcoming plans when reenabled.

## Live Activity alerts

Use an ActivityKit push with an aps.alert dictionary at each milestone. On supported iPhones this requests the expanded Dynamic Island presentation. Other iPhones can show a banner. iOS controls timing and visibility. The expanded view must render the milestone from ContentState. A ticking SwiftUI timer alone cannot trigger expansion.

| Time | APNs event | Expanded view |
| --- | --- | --- |
| 18:45 | start with alert | Starts in 15 minutes + countdown |
| 18:55 | update with alert | Starts in 5 minutes + countdown |
| 18:59 | update with alert | Starts in 1 minute + countdown |
| 19:00 | update with alert | Tap to check in + countdown to 19:01, or Starting now if check-in is disabled |
| On confirmed check-in | silent update | Checked in ✓, then dismiss after a brief display |
| 19:01 | end without alert | Dismiss any remaining check-in countdown |

- Use the server’s original start + 60 seconds as the deadline even on delayed delivery. Never infer success from a tap or location submission. On confirmed success, update locally and reconcile with the worker so a delayed update cannot restore the countdown. For plans without check-in, end shortly after “Starting now”. Target five seconds for either brief display.
- Target one buzz per alert at −15, −5, −1 and start. ActivityKit has no independent vibration switch. Verify soundless alerts on physical devices. If iOS suppresses vibration, preserve silence before start and document the limitation. Avoid adding duplicate notifications to generate haptics. At start rely on the existing reminder for sound and haptics when applicable.
- Keep one activity ID. Send start to the push-to-start token and subsequent events to the activity token. Add a milestone enum to ContentState. Render remaining time from the clock so labels stay accurate after expansion. Localize alert and view copy in English and Japanese.
- Persist one dispatch per occurrence and milestone. Use short expiry windows (proposed 30 seconds, capped at the next milestone). Drop missed updates. For late joins send one start with the actual remaining time, mark earlier milestones consumed and merge any currently due alert. Never replay a burst after reconnecting.
- At T, update only a still-valid existing activity, allowing the upcoming → ongoing transition. Set stale-date to the relevant phase deadline. Keep the current check-in visible until confirmation or expiry, then reevaluate the next plan. If starts coincide, keep the original tie-break. On cancellation, removal, dismissal or time change invalidate outstanding events immediately.
- Keep Live Activity alerts soundless by default. Preserve the existing check-in reminder as the audible cue and fallback even if the activity token is missing. Two visual surfaces may appear at T. Test this explicitly before release. Do not suppress a check-in reminder based on APNs acceptance.

## 1. Prove the complete lifecycle on a device

Use ActivityKit push-to-start across the existing iOS 18.x deployment targets. This lets the server check current membership and time even when the app has not reopened after an edit. Avoid depending on a background timer or combining local and remote starts.

- Add a WidgetKit extension in puctee-ios/puctee.xcodeproj, embed and sign it in each environment, and enable NSSupportsLiveActivities on the app. Share UpcomingPlanAttributes between targets. Give each occurrence an opaque ID and plan ID. Include title, meeting point name, phase and check-in eligibility in mutable ContentState. Refresh changed display fields silently. Send only the required display data and IDs, excluding coordinates. Encode the plan start instant as integer Unix seconds in ContentState.
- Use a staging device and a short test plan to prove remote start, background registration of the per-activity token, and remote end with immediate dismissal after the four alerts while locked. Verify the installed aioapns version supports the liveactivity push type and dedicated topic. Isolate an alternative APNs transport if necessary.
- Use the app bundle ID plus .push-type.liveactivity as the topic. Send a start event with timestamp, attributes-type, attributes, content-state, localized alert, input-push-token set to 1 and initial stale-date at the plan start. Expire undelivered starts by that instant. Send end events with final content state and dismissal-date at or before delivery. Verify the payload against Swift decoding fixtures.
- A stale date changes presentation and does not dismiss the activity. Show a neutral stale state without an elapsed timer or a claim that attendance was recorded. If activity token delivery fails, end locally on the next app reconciliation. Record how long stale UI persists in the device test.

## 2. Add registration and delivery behind a disabled flag

- Add an Alembic migration and authenticated registration routes beside /api/users/me/reminder-schedule. Follow the existing single active installation model. Store the rotating push-to-start token separately from User.push_token. Bind updates to the signed-in account, current installation and APNs environment. Reject stale registrations.
- Persist delivery records keyed by account, installation, plan and scheduled start, with occurrence ID, lifecycle state, retry time and per-activity update token. Allow idempotent token replacement and dismissal reports for the owning occurrence only. Retain enough information to end an activity after membership removal or plan deletion. Redact tokens in logs and purge them after cleanup.
- Add an independent task alongside app/services/plan_push.py in the backend lifespan. Reuse accepted_member() from arrival_service.py and filter upcoming plans by time. The arrival eligible() filter would omit plans without check-in. Index the due query and bound each batch. Keep arrival delivery independent of activity retries.
- Serialize selection per installation using database locks and unique occurrence and milestone constraints. Recheck eligibility before sending each event. Apply the start cutoff only to starts, and use each update’s own expiry. Suppress duplicate starts after APNs acceptance. Retry explicit transient failures with backoff only inside the window. Treat ambiguous timeouts as uncertain and reconcile against device reports before resending. Invalidate only the affected token on permanent token failure.
- On every pass, end invalid or elapsed occurrences before selecting replacements. A time edit retires the old occurrence and recomputes the window. Cancellation, leaving, account replacement or disabled authorization stops new sends. Queue an end if the activity token arrives late. Ignore callbacks that belong to an older occurrence when updating the current one.

## 3. Integrate iOS presentation and routing

- Start an ActivityKit coordinator early in App/pucteeApp.swift, including background launches. Observe authorization, pushToStartTokenUpdates, activityUpdates, pushTokenUpdates and activityStateUpdates. Enumerate existing activities and current tokens on launch. Wait for authenticated installation binding before uploading. Retry failed registrations on foreground and connectivity recovery.
- Reconcile against fresh authenticated plans on foreground and after edits. On logout, end local activities, stop observers for the old account and invalidate its registration. Keep ArrivalCheckCoordinator and ArrivalNotificationScheduler independent. Avoid ending activities solely because a refresh failed.
- Implement Lock Screen and expanded, compact and minimal Dynamic Island views with SwiftUI timerInterval counting down to the start between milestone pushes. Provide English and Japanese strings, VoiceOver labels, and previews for long titles, long locations, 15 minutes, 59 seconds, check-in, success and expiry.
- Route widgetURL through the app’s existing onOpenURL handler. Reuse the authenticated plan-opening path used by PLAN_UPDATED, including cold launch. Check membership before displaying details. Fall back to the plan list if unavailable. Preserve invitation and Google sign-in routing.

## 4. Verify and release

| Check | Expected result |
| --- | --- |
| Backend clock at −901, −900, −300, −60, 0 and +60 seconds | No start, one start, two countdown updates, check-in or starting-now update, silent end |
| Concurrent workers, restart, APNs rejection, late token | No duplicate accepted starts in normal retries, bounded recovery, no change to arrival pushes |
| Move earlier or later, cancel, leave, delete, overlapping plans | Old countdown retires and only the next eligible occurrence starts |
| iOS tests with fake activities and clock | Token rotation, dismissal, logout, account switching, deep links and stale rendering work |
| Physical devices with and without Dynamic Island | Record all four expansions or banners and check for duplicate alerts at T. Verify foreground, locked, suspended, terminated, force-quit, offline, permissions disabled, Focus, English and Japanese |
| Alert feedback | Record buzz and sound at all four times with Ring, Silent, haptics off and Focus. Verify no extra sound at start |
| Settings and display | Default on, correct details while locked, no buttons, tap routes to detail even during check-in, opt-out and reenable work |
| Arrival states | Test successful, failed and delayed confirmation, no check-in, expiry and screen dismissal |
| Existing arrival and notification suites | Same check-in prompt, local reminder, backup delivery, penalty and trust outcomes |

Deploy schema and inactive backend first. Enable for staging accounts after the device proof, then a small production cohort. Measure dispatch delay, observed starts, missing tokens, duplicate activities and end latency separately from APNs acceptance. Verify the arrival worker stays timely. Roll back by disabling new starts while keeping end delivery and cleanup running.

## Apple references

- [Displaying live data with Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
- [Starting and updating Live Activities with ActivityKit push notifications](https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications)
- [ActivityKit alert sounds](https://developer.apple.com/documentation/activitykit/alertconfiguration/alertsound)
- [iPhone haptic preferences](https://support.apple.com/en-lamr/guide/iphone/-iph07c867f28/ios)
