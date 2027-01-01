# Puctee Backend API

A FastAPI-powered backend service for lateness prevention iOS application. This project demonstrates modern backend development practices, complex database relationships, real-time notifications, and location-based services.

> 📱 **Frontend Repository**: The iOS app for this backend is on [puctee](https://github.com/KojiroTsugaru/puctee).

## 🚀 Project Overview

Puctee Backend is a comprehensive social planning API that helps friends coordinate meetups with built-in accountability features. Users can create plans, invite friends, set penalties for tardiness, and track attendance through location-based check-ins. The platform promotes punctuality and reliability through gamified trust scoring and social accountability.

## 🛠️ Tech Stack

- **Framework**: FastAPI (Python 3.11+)
- **Database**: PostgreSQL (Supabase) with SQLAlchemy (Async ORM)
- **Authentication**: JWT tokens with bcrypt password hashing
- **Notifications**: Apple Push Notification service (APNs)
- **Server**: Railway
- **Live location** using authenticated FastAPI WebSockets
- **Storage**: Supabase Storage
- **Testing**: pytest with FastAPI TestClient
- **Documentation**: Auto-generated OpenAPI/Swagger docs

## 🏗️ Architecture

The Puctee backend follows a modern cloud architecture using Railway and Supabase.

```mermaid
flowchart LR
    user["iOS App (SwiftUI)"]
    
    subgraph Railway ["Railway"]
        API["FastAPI Server"]
        Env["Environment Variables"]
    end
    
    subgraph Database ["Database"]
        Supabase["Supabase PostgreSQL"]
    end
    
    subgraph Storage ["Storage"]
        ObjectStorage["Supabase Storage"]
    end

    APNs["Apple Push Notification Service"]

    %% Request flow
    user -- "HTTPS / JSON" --> API
    API -- "SQL (Async)" --> Supabase
    API -- "Authorized live snapshots (WSS)" --> user
    API -- "Object Operations" --> ObjectStorage
    API -- "Read Secrets" --> Env
    user -- "Download public images" --> ObjectStorage

    %% Notification flow
    API -- "Send Push Notification" --> APNs
    APNs -- "Push Message" --> user
```

## ✨ Features

- **User Authentication**: JWT-based secure authentication and user management
- **Friend System**: Send/accept friend requests with bidirectional relationship management
- **Plan Management**: Create events, share a link or code, track attendance status
- **Location Services**: GPS-based check-ins for plan verification
- **Accountability System**: Penalty management with proof submission for tardiness
- **Trust Scoring**: Gamified reliability tracking based on punctuality history
- **Real-time Notifications**: Local iOS arrival reminders and APNs for friend requests and penalty reviews
- **Complex Relationships**: Advanced SQLAlchemy patterns with eager loading optimization

### Provider sign-in

Configure each deployment independently. Missing client settings return a recoverable 503. Keep the signing key and the encryption key in the server secret store. Use different values for staging and production.

| Provider | Configuration |
|---|---|
| Apple | Set `APPLE_CLIENT_ID` to the authorized App ID’s bundle identifier. Set `APPLE_TEAM_ID`, `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY` from the Sign in with Apple key. Set `APPLE_TOKEN_KEY` to a separate stable Fernet key for encrypting the refresh token. Preserve it across deploys. Follow [Apple’s account deletion guidance](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple). |
| Google | Set `GOOGLE_IOS_CLIENT_ID` to the native client and `GOOGLE_SERVER_CLIENT_ID` to the matching web client. Both are checked on the [Google ID token](https://developers.google.com/identity/sign-in/ios/backend-auth). Google consent is disconnected through the app’s SDK on deletion. |

1. POST the provider to `/api/auth/provider/challenge`. Keep the returned challenge in memory. Pass the returned nonce unchanged to the provider.
2. POST the provider, challenge, identity token and Apple authorization code where applicable to `/api/auth/provider/exchange`. A known subject gets the usual Puctee token pair. A new subject with a verified address gets a single-use enrollment and the read-only email. A collision requires signing in with the original method.
3. POST the enrollment, username and display name to `/api/auth/provider/enroll`. A name conflict can be retried. Restart authorization if either five-minute step expires. Never log request or response bodies. Both private tables require the API database role.

Run `python -m pytest tests/test_providers.py` with isolated test settings and the full migration gate before merging. These checks use local signing keys and mocked network responses. Signed device tests with the intended clients are required before release.

### Supabase Storage setup

Use the public `images` bucket only for avatars. Create a **separate private** bucket for proof photos. Deny direct anonymous and authenticated object access, including list, download and signed URL creation. Only the backend service should have access. Verify policies and retained links separately in each environment.

```env
SUPABASE_URL=https://your-project-ref.supabase.co
SUPABASE_SECRET_KEY=sb_secret_...
SUPABASE_STORAGE_BUCKET=images
SUPABASE_PROOF_BUCKET=private-proofs
```

The secret key belongs only in the backend environment. Do not add it to the iOS app or commit it to source control. A legacy `SUPABASE_SERVICE_ROLE_KEY` is also supported.

### Private proof rollout

Apply Alembic revision `d13f0a8c6b29` before starting the new API. Leaving `SUPABASE_PROOF_BUCKET` empty disables photo uploads. A shared or public bucket fails closed. Keep bucket identities stable while references or jobs exist. Check server and proxy logging for request paths, query strings and storage keys before enabling real photos.

- The iOS app reads `has_proof_image` and `proof_expires_at`. It fetches bytes through `GET /api/plans/penalty-approval-requests/{request_id}/image` with normal account authentication. Photo decisions require `X-Proof-Version: 1`. The old URL upload endpoint returns 410. Coordinate client upgrades before allowing photos.
- Approval starts a 168-hour window. Access ends at the deadline even during worker downtime. Decline, proof-author deletion and hosted meetup removal revoke access earlier. The minute worker retries failed removals with backoff. Monitor pending jobs, retry attempts and overdue rows in `proof_deletions`. Verify provider cache, version and backup retention independently. Pending photos last through review. Set an abandoned-review policy before real use.
- Run `python -m scripts.migrate_proofs` for counts on the intended database. Review unknown references and approval timestamps first. Rehearse with synthetic data. With a separately approved cutover, pause legacy writes and use `--apply` to verify copies, preserve original deadlines and queue removal of recognized public originals. Check the queue drains, invalidate caches and confirm old links stop working. The API cannot revoke a previously public link on its own.
- Historical host deletion repair is a separate mode. Verify each deleted host independently. Use `python -m scripts.migrate_proofs --reviewed-host-deletion PLAN_ID` with one flag per reviewed plan to preview the batch. Only add `--apply` after review and a recovery plan. The tool rejects the batch if any plan still has a host or is no longer completed. It never infers deletion from a missing location.
- Stop writes on unexpected deletions, trust changes or unauthorized access. Keep expiry enforced. Pause the cleanup worker before investigating unexpected removals. Roll back only to compatible code. Never republish proof objects.

## 📚 API Documentation

### Key Endpoints
- **Authentication**: `/auth/login`, `/auth/signup`, `/auth/refresh`
- **Users**: `/users/me`, `/users/me/trust-stats`
- **Friends**: `/friends/invite`, `/friends/accept/{invite_id}`, `/friends/{friend_id}`
- **Plans**: `/plans/`, `/plans/list`, `/plans/{plan_id}/checkin`

## 🚀 Getting Started

### Local development

Install Python 3.11 and PostgreSQL server tools. Make sure `pg_config` points to the installation containing `initdb` and `pg_ctl`. From `puctee-backend`, run:

```bash
python3.11 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements-dev.txt
cp -n .env.example .env
./scripts/local_db.sh start
python -m alembic upgrade head
uvicorn app.main:app --reload
```

The local database listens on localhost port 55432. The script stores its data under `~/.local/share/puctee/postgres` by default. Use `./scripts/local_db.sh stop` to stop it and `./scripts/local_db.sh start` to restart it. The data persists between runs.

The generated, ignored `.env.local` overrides `.env` with the local database URL and blanks the APNs and storage server keys. Exported shell variables take precedence over both files. Keep `DATABASE_URL` unset in your shell for local development. Use separate test credentials for remote integrations.

### Changing the database

Alembic owns the schema. Update the models, generate a revision against an up-to-date local database, then inspect the generated operations for unrelated changes or data loss.

```bash
python -m alembic revision --autogenerate -m "describe the change"
# Review the new file under alembic/versions before applying it.
python -m alembic upgrade head
git fetch origin main
./scripts/check_migrations.sh
```

Commit model changes and new migrations together. Leave migrations on `main` intact. Make additions compatible with the running application and remove old columns only after all callers have switched.

The [pull request workflow](../.github/workflows/backend.yml) runs the same script. It checks for one head, rejects changes to migrations already on `origin/main`, and exercises two paths in a temporary PostgreSQL cluster. One database starts empty. The other first migrates to the revision on `origin/main`, then upgrades to the proposed head. The full test suite runs with PostgreSQL, including API tests against the upgraded schema. The cluster uses a private Unix socket and is removed on exit. No Supabase credentials are needed.

### Production

Railway builds `puctee-backend` from `main`. The [start command](railway.json) runs `alembic upgrade head` against the configured database before Uvicorn starts. Check the migration job before merging. The CI baseline assumes production tracks `main`. If a deployment failed, verify the actual revision before the next rollout.

Keep PR deployments disabled until each preview has an isolated database and credentials. The arrival worker can write to the database even without an incoming request. Treat staging as shared until its database and Storage project are confirmed separate from production.

## 📝 License

This project is part of a portfolio showcase. Feel free to use as reference for your own projects.

## 🤝 Contributing

This is a portfolio project demonstrating advanced FastAPI development patterns, complex database relationships, and real-time notification systems.

---

**Built with ❤️ using FastAPI, SQLAlchemy, and modern Python development practices**

## Shared invitations

Create a plan with `POST /api/plans/create`. Reuse the same optional UUID `request_id` when retrying a save. The iOS app sends `friends_only: false` so anyone with the link can join. Omitting the field keeps the friends-only default for older clients. Only the creator joins at creation. Legacy participant lists are ignored. Read or change credentials through `GET` or `PUT /api/plans/{id}/share` as host. The update accepts `friends_only` and an optional `action` of `regenerate` or `revoke`. Legacy plans with one uninvited participant use that participant as host and require generation before sharing. Verify ambiguous legacy ownership before rollout.

Share `/invite#TOKEN` or the code. Send exactly one of `token` and `code` as JSON to `POST /api/plans/preview`, then to `POST /api/plans/{id}/join` after explicit consent. Only active plans before their start accept joins. Leave through `DELETE /api/plans/{id}/leave`. Host removal uses `DELETE /api/plans/{id}/members/{user_id}` and prevents rejoining until regeneration. Old invitation endpoints are retired. Coordinate the iOS and server release.

## Arrival check-in rollout

The app schedules a local notification at the confirmed plan start. Sound and vibration follow the device settings. Opening Puctee within the first minute, tapping a reminder or keeping the app active at the start presents a confirmation prompt. Only confirmation starts location collection for check-in. A host edit through `PUT /api/plans/{id}` queues an alert for other accepted participants with a registered token. The alert includes `content-available` so iOS can refresh the authenticated schedule before the user opens the app. APNs receives a generic change description and routing IDs. Tapping an edit opens the plan with a fresh membership check.

Revision `ba4516df4820` adds the plan notification worker. With APNs configured, the worker checks for pending edits and due check-ins every two seconds while idle. It rechecks membership, start time, and eligibility, prioritizes arrivals and retries failed sends. The arrival alert expires at the end of the one-minute check-in window. The separate missed-arrival worker still settles missed check-ins.

Updated iOS clients register an installation UUID with the device token and report the pending local plan IDs and start times in Unix seconds to `PUT /api/users/me/reminder-schedule`. Only the current registration can confirm its schedule. The server sends a backup if that device has no confirmed local reminder for the current start. Older registrations keep their local-only check-in behavior. An account has one active push registration.

APNs delivery and background execution are best effort. An offline or force-quit phone may retain an old local alert until it refreshes. A lost schedule report can cause duplicate alerts. Neither a notification nor a background wake confirms attendance or changes the penalty rules.

- Coordinate the client and server release. Before deployment, check for future plans and make sure participants can update and sync before the start time. The worker can penalize participants even if their phones have never scheduled a reminder. Keep APNs configured for edits, check-ins, invitations and penalty requests.
- Apply `alembic upgrade head` before starting the new server. Railway already does this. Revision `ae91fb0123cd` excludes existing plans that have started at migration time. Existing future plans and new plans are eligible.
- Keep the API running continuously with lifespan enabled. The single Uvicorn process in `railway.json` starts the missed-arrival worker immediately and rescans every 30 seconds after the previous run. Downtime delays missed results until restart. Additional API processes also scan, with PostgreSQL row locks preventing double counting.
- `GET /api/plans/arrival-reminders` returns the authenticated participant’s pending schedule. `POST /api/plans/{plan_id}/arrival` accepts latitude and longitude from start inclusive until 60 seconds exclusive, using server time. It returns distance in kilometers, arrival status and both trust levels. A bodyless POST replays the original result or finalizes a miss after expiry. A missed check has null distance. If a response is lost, iOS retains the reminder metadata for that account across launches and retries on reopening. It clears this metadata on confirmation or logout and never persists check-in coordinates.
- Run `python -m pytest tests/test_arrival.py` with the development dependencies. Set `ARRIVAL_TEST_DB` to an isolated PostgreSQL asyncpg URL to include concurrency tests. Tests use a temporary schema per case.

Before release, verify alert presentation, haptics, cold launch, dismissal, denied location access, overlapping plans, logout and background location sharing on an iPhone. Confirm that an ignored reminder results in one required penalty without reopening the app.

## Live location sharing

Revision `9bc7150ae421` joins the arrival and live location revisions. Revision `b271dc0817ca` adds plan ownership and shared invitations.
Apply migrations as the backend table owner. Verify that the runtime database role
can read and write the protected tables before enabling the service. Keep
`location_shares` out of the Realtime publication. The app uses its Puctee
access token in the Authorization header for all three operations at
`/api/plans/{plan_id}/live`.

- A WebSocket receives the current peer snapshot on connection and every three
  seconds. Each snapshot rechecks token expiry, logout, membership, participant
  count, plan status and the 15-minute window. Budget one database query per
  connection per tick. Test expected concurrency before release.
- PUT requires explicit consent and a recent timestamped device fix. DELETE
  withdraws the caller's marker. Positions expire within 45 seconds or at plan
  start, whichever comes first. The cleanup worker runs every 30 seconds.
- Older tokens acquire session claims at the next refresh or sign-in. Coordinate
  the client version switch between sharing windows. Legacy clients cannot see
  relay updates. Do not pause the legacy project until the retirement checks
  and approval are complete.

## Railway staging

Keep the staging service stopped and its deployment trigger disconnected until
the database, Storage and authentication settings are isolated. Configure only
`staging-1` with `ENVIRONMENT=staging`. Set `STAGING_SUPABASE_PROJECT_REF` from
the new project dashboard independently of the connection string.

- Use the direct PostgreSQL host or Supabase **session** pooler on port 5432
  with database `postgres`, no query parameters and a URL-encoded password.
- Set `SUPABASE_URL` to the project origin and `SUPABASE_JWKS_URL` to that origin
  plus `/auth/v1/.well-known/jwks.json`. Use a staging server secret, no inherited
  service-role key, a unique JWT secret and an isolated or empty Redis URL.
- Use the public `images` bucket with anonymous writes denied. Verify synthetic
  uploads and confirm the database is empty before the first migration.
- Use sandbox APNs for `com.ktsugaru.puctee`. Keep the signing key on Railway.

Alembic and the app import the same settings guard before connecting. Recreating
the Railway environment requires reviewing its ID in `app/core/staging.py`.
After isolation and CI checks, deploy the reviewed `develop` SHA with root
`/puctee-backend`. Restore the staging trigger for `develop` and verify
`/health`, the migration revision and worker logs. Record the SHA before
device testing. Stop staging immediately if production data appears.

### Upcoming plan Live Activities

Apply Alembic revision `c26b61ac1001` before starting the API. The app preference in Notifications defaults to on. New server starts are gated separately by `PLAN_ACTIVITIES_ENABLED`, which defaults to false. Use the correct APNs sandbox or production credentials and the **app** bundle ID. The activity sender appends `.push-type.liveactivity` to the topic. Keep the lifespan worker running to handle changes and dismissals, including when disabling new starts.

The authenticated `PUT /api/users/me/plan-activity` accepts the current installation UUID, recipient_id and a hex token. Without an occurrence UUID the token registers push-to-start. With one it registers that activity’s update token. Omitting the token disables starts or reports dismissal respectively. The regular reminder token and check-in endpoint remain independent.

On a signed test iPhone, verify the embedded `com.ktsugaru.puctee.PlanActivity` extension, open the app to register, enable starts on the isolated backend and create a plan more than 15 minutes away. Test locked and unlocked at 15, 5 and 1 minute before start and at start. Check that the one-minute timer counts from the scheduled time, and that tapping opens the correct plan without submitting an arrival. Verify a successful result, expiry, cancellation, overlapping plans, logout and opt-out. APNs acceptance does not guarantee presentation or haptics. See [the implementation plan](../docs/upcoming-plan-live-activity.md).
