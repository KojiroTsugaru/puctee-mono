# Passage C1 follow-up verification

29 December 2026 · Local candidate `8177926` on `feat/passage-c1-followup` · [Implementation plan](passage-c1-followup.md)

## Local checks

The baseline at `6af854c` returned a pending obligation to a surviving guest after a three-person meetup disappeared. The two-person control returned a completed obligation. The new deletion tests require both queries to return 404 and the survivors’ trust summaries to remain unchanged.

| Area | Result |
| --- | --- |
| Python 3.11.6 and PostgreSQL 14.17 | `bash scripts/check_migrations.sh` in the backend virtual environment passed. All 179 tests passed with 16 deprecation warnings. The disposable cluster covered clean install, upgrade from `57ac810bf9bd` and legacy rows. The only Alembic head is `d13f0a8c6b29`. |
| Deletion | Two and three participants, required, pending, approved and declined obligations, preserved trust, rollback-safe repair selection and six ordered PostgreSQL races passed. The settlement race exercises a replay of an already settled arrival. |
| Proof storage | Synthetic uploads, private bucket checks, membership and blocks, peer and solo deadlines, early retirement, failed deletion and retry, migration copy verification and rollback passed. No shared objects were accessed. |
| APNs | Tested the actual aioapns pool with a dummy key, temporary-file cleanup on success and failure, and in-memory TLS handshakes with an untrusted certificate, wrong hostname and trusted control. No push sent. |
| iOS | Xcode 27.3, iOS 18.5. All 131 Swift tests passed. The simulator Release build succeeded. Both localization tables passed plutil, three configuration tests passed and the workflow YAML parsed. |
| Welcome | On fresh iPhone SE (3rd generation) and iPhone 16 simulators, English and Japanese invitation buttons fit and opened without scrolling. Also checked large text, Japanese staging badge placement and the explicit join journey. |
| Review | The first image test stayed at Loading photo because the separate modal window lacked the foreground scene state. Forwarding that state and stabilizing the image task fixed the failure. Both phone sizes passed peer review, including receipt display, decline, resubmission and approval. The retry and automatic completion journey passed. The iPhone 16 test approved a synthetic photo, checked the image and expiry label, advanced the fixture beyond the deadline and reopened the record. The result remained approved, the expired-photo notice appeared and the image was absent. |

Tests ran throughout implementation using the local loopback journey server, simulator provider IDs and synthetic images. These are targeted simulator journeys. The entire end-to-end matrix and hosted CI remain outstanding.

## Release remains on hold

- Check the [storage rollout](../puctee-backend/README.md#private-proof-rollout) separately in staging and production. Confirm private policies, old client adoption, pending-photo limits, cleanup monitoring, backups, caches and previously issued links. The migration and historical repair tools were tested only with fixtures.
- Test Apple and Google registration, signed entitlements, callbacks, provider revocation and account isolation. Verify sandbox APNs delivery and review earlier key files and logs.
- Record a matching iOS and API revision on two signed phones with an unrelated third account. Include VoiceOver, location and background behavior, live sharing, search and the unbadged welcome layout. No hosted service, device registration or production configuration changed.
