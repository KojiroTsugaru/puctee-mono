import asyncio
from datetime import datetime, timedelta, timezone
import os
from uuid import uuid4

import pytest
import pytest_asyncio
from fastapi import HTTPException
from sqlalchemy import select, text
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.api.routers.plans.arrival import reminders
from app.db.base import Base
from app.models import Location, Penalty, Plan, PlanInvite, User, UserTrustStats, plan_participants
from app.schemas import LocationCheck
from app.services.arrival import arrival_service as service
from app.services.arrival.missed_arrival_worker import sweep

pytestmark = pytest.mark.asyncio
START = datetime.now(timezone.utc).replace(microsecond=0)
END = START + service.WINDOW
HERE = LocationCheck(latitude=0, longitude=0)
AWAY = LocationCheck(latitude=1, longitude=1)


@pytest_asyncio.fixture
async def sessions():
    url = os.getenv("ARRIVAL_TEST_DB", "sqlite+aiosqlite:///:memory:")
    engine = create_async_engine(url)
    schema = "test_" + uuid4().hex if url.startswith("postgresql") else None
    engine = engine.execution_options(schema_translate_map={None: schema})
    async with engine.begin() as conn:
        if schema:
            await conn.execute(text(f"CREATE SCHEMA {schema}"))
        await conn.run_sync(Base.metadata.create_all)
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with factory.begin() as db:
            users = [User(username=str(i), display_name=str(i), email=f"u{i}@example.com", trust_stats=[UserTrustStats()]) for i in (1, 2)]
            db.add_all(users)
            await db.flush()
            db.add(Plan(title="Lunch", start_time=START, participants=users, penalties=[Penalty(content="Coffee", user_id=1)],
                        locations=[Location(name="Cafe", user_id=1, latitude=0, longitude=0)]))
        yield factory
    finally:
        if schema:
            async with engine.begin() as conn:
                await conn.execute(text(f"DROP SCHEMA {schema} CASCADE"))
        await engine.dispose()


@pytest.mark.parametrize("seconds,km,on_time", [
    (0, .099, True), (59.999, .100, True), (1, .101, False), (60, 0, False),
])
async def test_window_and_replay(sessions, monkeypatch, seconds, km, on_time):
    monkeypatch.setattr(service, "calculate_distance", lambda *args: km)
    async with sessions.begin() as db:
        result = await service.finalize(db, 1, 1, START + timedelta(seconds=seconds), HERE)
        assert result.is_arrived == on_time
        assert result.distance == (km if seconds < 60 else None)
        assert (await db.get(Plan, 1)).status == "ongoing"
    await sweep(END, sessions)
    await sweep(END, sessions)
    async with sessions.begin() as db:
        assert await service.finalize(db, 1, 1, END, AWAY) == result
        assert (await db.get(Plan, 1)).status == "completed"
        stats = (await db.scalars(select(UserTrustStats).order_by(UserTrustStats.user_id))).all()
        assert [s.total_plans for s in stats] == [1, 1]
        assert [s.late_plans for s in stats] == [int(not on_time), 1]
        assert stats[0].trust_level == result.new_trust_level
        assert result.prev_trust_level == 60
        missed = await service.finalize(db, 1, 2, END)
        assert not missed.is_arrived and missed.distance is None
        rows = (await db.execute(select(plan_participants).order_by(plan_participants.c.user_id))).all()
        assert [r.penalty_status for r in rows] == ["none" if on_time else "required", "required"]


async def test_eligibility(sessions):
    async with sessions.begin() as db:
        for user, when, location, status in [(1, START - timedelta(seconds=1), HERE, 409),
                                              (3, START, HERE, 403), (1, START, None, 409)]:
            with pytest.raises(HTTPException) as exc:
                await service.finalize(db, 1, user, when, location)
            assert exc.value.status_code == status
        db.add(PlanInvite(plan_id=1, user_id=2, status="pending"))
        await db.flush()
        assert len(await reminders("1", db)) == 1
        assert not await reminders("2", db)
    await sweep(END, sessions)
    async with sessions() as db:
        assert await db.scalar(select(UserTrustStats.total_plans).where(UserTrustStats.user_id == 2)) == 0


@pytest.mark.parametrize("status,enabled", [("cancelled", True), ("upcoming", False)])
async def test_skip_cancelled_and_historical(sessions, status, enabled):
    async with sessions.begin() as db:
        plan = await db.get(Plan, 1)
        plan.status, plan.arrival_enabled = status, enabled
    await sweep(END, sessions)
    async with sessions() as db:
        assert not any(await db.scalars(select(UserTrustStats.total_plans)))


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_concurrent_retries_and_worker(sessions):
    async def submit():
        async with sessions.begin() as db:
            return await service.finalize(db, 1, 1, END, HERE)
    first, second, _ = await asyncio.gather(submit(), submit(), sweep(END, sessions))
    assert first == second and not first.is_arrived
    async with sessions() as db:
        assert list(await db.scalars(select(UserTrustStats.total_plans))) == [1, 1]


async def test_reminder_lifecycle(sessions):
    from httpx import AsyncClient, ASGITransport
    from app.main import app
    from app.core.auth import get_current_username
    from app.db.session import get_db

    async def session():
        async with sessions() as db:
            yield db

    account = "1"
    app.dependency_overrides[get_current_username] = lambda: account
    app.dependency_overrides[get_db] = session
    try:
        async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test/api/plans/") as client:
            created = await client.post("create", json={
                "title": "Park", "start_time": (START + timedelta(days=1)).isoformat(),
                "location": {"name": "Park", "latitude": 0, "longitude": 0},
                "penalty": {"content": "Coffee"},
            })
            assert created.is_success, created.text
            plan = created.json()
            pid = plan["id"]
            invite = (await client.put(f"{pid}/share", json={"friends_only": False})).json()

            async def snapshot():
                return [r for r in (await client.get("arrival-reminders")).json() if r["plan_id"] == pid]

            assert len(await snapshot()) == 1
            account = "2"
            assert not await snapshot()
            response = await client.post(f"{pid}/join", json={"code": invite["code"]})
            assert response.is_success, response.text
            assert len((await client.get(str(pid))).json()["participants"]) == 2
            assert len(await snapshot()) == 1
            account = "1"
            edit = {"title": "Lunch", "start_time": (START + timedelta(days=2)).isoformat(),
                    "location": {"name": "Cafe", "latitude": 1, "longitude": 1},
                    "penalty": {"content": "Coffee"}, "participants": [1, 2]}
            response = await client.put(str(pid), json=edit)
            assert response.is_success, response.text
            assert (await snapshot())[0]["title"] == "Lunch"
            assert (await client.delete(f"{pid}/members/2")).is_success
            account = "2"
            assert not await snapshot()
            account = "1"
            assert (await client.put(str(pid), json=dict(edit, participants=[1], status="cancelled"))).is_success
            assert not await snapshot()
            assert (await client.delete(str(pid))).is_success
            assert not await snapshot()
            result = await client.post("1/arrival", json={"latitude": 0, "longitude": 0})
            assert result.json()["is_arrived"]
            assert (await client.post("1/arrival")).json() == result.json()
            assert (await client.post("1/arrival", json={"latitude": 200, "longitude": 0})).status_code == 422
    finally:
        app.dependency_overrides.clear()


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_overlapping_plans_and_first_location_win(sessions):
    async with sessions.begin() as db:
        user = await db.get(User, 1)
        db.add(Plan(title="Second", start_time=START, participants=[user],
                    locations=[Location(name="Park", user_id=1, latitude=0, longitude=0)]))

    async def submit(pid, coordinates):
        async with sessions.begin() as db:
            return await service.finalize(db, pid, 1, START, coordinates)

    first, retry, other = await asyncio.gather(submit(1, HERE), submit(1, AWAY), submit(2, HERE))
    assert first == retry
    assert other.is_arrived
    async with sessions() as db:
        stats = await db.scalar(select(UserTrustStats).where(UserTrustStats.user_id == 1))
        assert stats.total_plans == 2
        assert stats.late_plans == int(not first.is_arrived)
        assert stats.trust_level in (first.new_trust_level, other.new_trust_level)
        assert first.prev_trust_level == other.new_trust_level or other.prev_trust_level == first.new_trust_level


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_J07_join_race(sessions):
    from app.api.routers.plans.participation import Code, Link, join_plan

    async with sessions.begin() as db:
        plan = Plan(title="Park", host_id=1, friends_only=False, share_code="A"*16, share_token="a"*32,
                    start_time=START + timedelta(days=1), participants=[await db.get(User, 1)],
                    locations=[Location(name="Park", user_id=1, latitude=0, longitude=0)])
        db.add(plan)
        await db.flush()
        pid = plan.id

    async def join(credential):
        async with sessions() as db:
            return await join_plan(pid, credential, await db.get(User, 2), db)

    assert await asyncio.gather(join(Code(code="A"*16)), join(Link(token="a"*32))) == [{"id": pid}]*2
    async with sessions() as db:
        assert sum(row["plan_id"] == pid for row in await reminders("2", db)) == 1


async def test_api_lifespan_starts_and_stops_missed_arrival_scan(monkeypatch):
    from app.main import app
    from app.services.arrival import missed_arrival_worker

    started = asyncio.Event()
    stopped = asyncio.Event()

    async def scan(now):
        started.set()
        try:
            await asyncio.Event().wait()
        finally:
            stopped.set()

    monkeypatch.setattr(missed_arrival_worker, "sweep", scan)
    async with app.router.lifespan_context(app):
        await asyncio.wait_for(started.wait(), timeout=2)
    assert stopped.is_set()


async def test_away_until_deadline_then_open_notification(sessions):
    """R07/R10: an ignored reminder stays actionable until the exclusive deadline."""
    async with sessions.begin() as db:
        # A opens the notification and confirms just in time. B stays away.
        confirmed = await service.finalize(db, 1, 1, END - timedelta(seconds=1), HERE)
        assert confirmed.is_arrived

    await sweep(END - timedelta(microseconds=1), sessions)
    async with sessions.begin() as db:
        stats = await db.scalar(select(UserTrustStats).where(UserTrustStats.user_id == 2))
        assert stats.total_plans == 0
        assert (await db.get(Plan, 1)).status == "ongoing"

    await sweep(END, sessions)
    async with sessions.begin() as db:
        assert (await db.get(Plan, 1)).status == "completed"
        missed = await service.finalize(db, 1, 2, END + timedelta(seconds=5))
        assert not missed.is_arrived and missed.distance is None
        assert await service.finalize(db, 1, 1, END) == confirmed
        stats = await db.scalar(select(UserTrustStats).where(UserTrustStats.user_id == 2))
        assert (stats.total_plans, stats.late_plans) == (1, 1)


@pytest.mark.parametrize("exempt", [True, False])
async def test_P08_no_obligation(sessions, exempt):
    from sqlalchemy import update, delete
    async with sessions.begin() as db:
        if exempt:
            await db.execute(update(plan_participants).where(plan_participants.c.user_id == 2)
                             .values(penalty_status="exempted"))
        else:
            await db.execute(delete(Penalty))
        result = await service.finalize(db, 1, 2, START, AWAY)
        assert not result.is_arrived
        assert await service.finalize(db, 1, 2, END) == result
        assert await db.scalar(select(plan_participants.c.penalty_status).where(
            plan_participants.c.user_id == 2)) == ("exempted" if exempt else "none")
        stats = await db.scalar(select(UserTrustStats).where(UserTrustStats.user_id == 2))
        assert stats.total_plans == stats.late_plans == 1


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_P06_concurrent_review(sessions):
    from app.api.routers.plans.penalty.penalty_requests import (
        approve_penalty, decline_penalty, send_penalty_approval_request)
    from app.schemas import PenaltyApprovalRequestCreate
    from app.models import PenaltyApprovalRequest

    async with sessions.begin() as db:
        plan = await db.get(Plan, 1)
        plan.host_id = 1
        await service.finalize(db, 1, 2, END)
        db.add(User(id=3, username="peer", display_name="Peer", email="peer@example.com"))
        await db.flush()
        await db.execute(plan_participants.insert().values(plan_id=1, user_id=3))
    async with sessions() as db:
        rid = (await send_penalty_approval_request(1, PenaltyApprovalRequestCreate(), "2", db)).id

    async def decide(action, reviewer):
        async with sessions() as db:
            try:
                result = await action(1, rid, reviewer, db)
                return result.status
            except HTTPException as error:
                assert error.status_code == 400
                return None

    results = await asyncio.gather(decide(approve_penalty, "peer"), decide(decline_penalty, "1"))
    assert results in (["approved", None], [None, "declined"])
    async with sessions() as db:
        request = await db.get(PenaltyApprovalRequest, rid)
        assert request.status == (results[0] or results[1])
        assert request.approver_user_id == (3 if results[0] else 1)
        status = await db.scalar(select(plan_participants.c.penalty_status).where(plan_participants.c.user_id == 2))
        assert status == ("completed" if results[0] else "required")


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_A03_F04_G08_races(sessions):
    from app.api.routers.auth import signup
    from app.api.routers.friends import create_friend_invite
    from app.api.routers.plans.participation import Code, join_plan
    from app.api.routers.plans.update import update_plan
    from app.schemas import UserCreate, FriendInviteCreate, PlanUpdate

    async def race(action):
        async def attempt(i):
            async with sessions() as db:
                try:
                    await action(i, db)
                    return 200
                except HTTPException as exc:
                    return exc.status_code
        return sorted(await asyncio.gather(attempt(1), attempt(2)))

    async def register(i, db):
        await signup(UserCreate(username="casey", display_name="Casey", password="Testpass1",
                                email="casey@example.com"), db)

    async def request(i, db):
        await create_friend_invite(FriendInviteCreate(receiver_id=3-i), await db.get(User, i), db)

    assert await race(register) == [200, 400]
    assert await race(request) == [200, 400]
    async with sessions.begin() as db:
        plan = Plan(title="Lunch", host_id=1, participants=[await db.get(User, 1)],
                    start_time=START+timedelta(days=1), share_code="C"*16, friends_only=False,
                    locations=[Location(name="Cafe", user_id=1, latitude=0, longitude=0)])
        db.add(plan)
        await db.flush()
        pid = plan.id

    async def change(i, db):
        if i == 1:
            await update_plan(pid, PlanUpdate(title="Dinner", start_time=START+timedelta(days=2),
                              location=dict(name="Park", latitude=1, longitude=1)), "1", db)
        else:
            await join_plan(pid, Code(code="C"*16), await db.get(User, 2), db)

    assert await race(change) == [200, 200]
    async with sessions() as db:
        assert (await db.get(Plan, pid)).title == "Dinner"
        assert set(await db.scalars(select(plan_participants.c.user_id).where(
            plan_participants.c.plan_id == pid))) == {1, 2}
        assert any(row["title"] == "Dinner" for row in await reminders("2", db))


async def test_R05_R10_result_across_delayed_worker_and_historical_records(sessions, monkeypatch):
    from fastapi import FastAPI
    from httpx import ASGITransport, AsyncClient
    from app.api.routers.plans import arrival
    from app.core.auth import get_current_username
    from app.db.session import get_db

    async def session():
        async with sessions() as db:
            yield db

    class Clock:
        instant = START - timedelta(seconds=1)

        @classmethod
        def now(cls, tz):
            return cls.instant.astimezone(tz)

    monkeypatch.setattr(arrival, "datetime", Clock)
    app = FastAPI()
    app.include_router(arrival.router, prefix="/api/plans")
    app.dependency_overrides[get_db] = session
    app.dependency_overrides[get_current_username] = lambda: "1"
    path = "/api/plans/1/me/arrival-result"
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
        assert (await http.get(path)).status_code == 404
        Clock.instant = END + timedelta(days=1)
        for _ in range(2):
            assert (await http.get(path)).status_code == 202
        async with sessions() as db:
            assert not any(await db.scalars(select(UserTrustStats.total_plans)))
            assert not any(await db.scalars(select(plan_participants.c.checked_at)))
        await sweep(END, sessions)
        result = await http.get(path)
        assert result.status_code == 200
        assert result.json()["distance"] is None and not result.json()["is_arrived"]
        assert result.json()["prev_trust_level"] == 60
        await sweep(END, sessions)
        assert (await http.get(path)).json() == result.json()
        async with sessions.begin() as db:
            stats = (await db.scalars(select(UserTrustStats))).all()
            assert [(s.total_plans, s.late_plans) for s in stats] == [(1, 1), (1, 1)]
            assert list(await db.scalars(select(plan_participants.c.penalty_status))) == ["required"] * 2
            user = await db.get(User, 1)
            for enabled, status in [(False, "upcoming"), (True, "completed"), (True, "cancelled")]:
                db.add(Plan(title="Historic", arrival_enabled=enabled, status=status, participants=[user],
                            start_time=START, locations=[Location(name="Cafe", user_id=1, latitude=0, longitude=0)]))
            db.add(Plan(title="No pin", participants=[user], start_time=START))
            db.add(Plan(title="No access", participants=[user], start_time=START,
                        locations=[Location(name="Cafe", user_id=1, latitude=0, longitude=0)]))
            await db.flush()
            db.add(PlanInvite(plan_id=6, user_id=1, status="rejected"))
        for pid in range(2, 7):
            assert (await http.get(f"/api/plans/{pid}/me/arrival-result")).status_code == 404


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
@pytest.mark.parametrize("action", ["submit", "approve", "decline"])
@pytest.mark.parametrize("block_first", [True, False])
async def test_P04_P06_block_races_submission_and_review(sessions, monkeypatch, action, block_first):
    from app.api.routers.moderation import block_user
    from app.api.routers.plans.penalty import penalty_requests as proof
    from app.models import BlockedUser, PenaltyApprovalRequest as Request
    from app.schemas import BlockUserCreate, PenaltyApprovalRequestCreate
    from app.services.penalty_review import reviewer_ids

    await sweep(END, sessions)
    deliveries = []

    async def deliver(**message):
        async with sessions() as db:
            # A notification can precede a later block, never follow it.
            deliveries.append((message["recipient_id"], await db.scalar(select(BlockedUser.id))))
        return True

    monkeypatch.setattr(proof, "send_penalty_approval_request_notification", deliver)
    async with sessions.begin() as db:
        (await db.get(User, 1)).push_token = "reviewer"
        original = await db.scalar(select(UserTrustStats.trust_level).where(UserTrustStats.user_id == 2))

    async def submit(db):
        request = await proof.send_penalty_approval_request(1, PenaltyApprovalRequestCreate(comment="Done"), "2", db)
        return request.id

    if action != "submit":
        async with sessions() as db:
            rid = await submit(db)
        assert deliveries == [(1, None)]
        deliveries.clear()

    async def compete(db):
        if action == "submit":
            return await submit(db)
        try:
            response = await proof.decide(db, 1, rid, "1", action == "approve")
            return response.status
        except HTTPException as exc:
            assert exc.status_code == 403
            return "blocked"

    async def block(db):
        await block_user(BlockUserCreate(blocked_user_id=2), "1", db)

    # Ensure both orders run, with the other live transaction contending
    # for the same plan. No scheduler-dependent winner assumptions.
    async def race():
        async with sessions() as winner, sessions() as other:
            await winner.scalar(select(Plan.id).where(Plan.id == 1).with_for_update())
            await other.execute(select(1))
            first, second = (block, compete) if block_first else (compete, block)
            return await asyncio.gather(first(winner), second(other))

    result = (await asyncio.wait_for(race(), timeout=12))[int(block_first)]
    async with sessions() as db:
        request, = (await db.scalars(select(Request))).all()
        member = (await db.execute(select(plan_participants).where(plan_participants.c.user_id == 2))).one()
        if block_first or action == "submit":
            if action != "submit":
                assert result == "blocked"
            else:
                assert result == request.id
            assert request.status == "approved" and request.approver_user_id == 2
        else:
            assert request.status == result == ("approved" if action == "approve" else "declined")
            assert request.approver_user_id == 1
        approved = request.status == "approved"
        assert member.penalty_status == ("completed" if approved else "required")
        assert (member.penalty_completed_at is not None) == approved
        assert not (await db.scalars(reviewer_ids(1, 2))).all()
        assert not deliveries or (not block_first and action == "submit" and deliveries == [(1, None)])
        stats = await db.scalar(select(UserTrustStats).where(UserTrustStats.user_id == 2))
        assert stats.total_plans == stats.late_plans == 1 and stats.trust_level == original


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_N02_concurrent_first_registration_has_exactly_one_owner(sessions):
    from app.api.routers.users import update_push_token
    from app.schemas import PushTokenUpdate

    async def register(user_id):
        async with sessions() as db:
            await update_push_token(PushTokenUpdate(push_token="new-device"), None, await db.get(User, user_id), db)

    await asyncio.wait_for(asyncio.gather(register(1), register(2)), timeout=10)
    async with sessions() as db:
        owners = (await db.scalars(select(User.id).where(User.push_token == "new-device"))).all()
        assert len(owners) == 1 and owners[0] in (1, 2)


async def competing_writes(sessions, first_write, second_write):
    """Force the first write to hold the user lock while the other is waiting."""
    async with sessions() as first, sessions() as second:
        await first.scalar(select(User.id).where(User.id == 1).with_for_update())
        pid = await second.scalar(text("SELECT pg_backend_pid()"))
        attempt = asyncio.create_task(second_write(second))
        try:
            while not await first.scalar(text(
                    "SELECT pg_backend_pid() = ANY(pg_blocking_pids(:pid))"), {"pid": pid}):
                if attempt.done():
                    raise AssertionError("Second write did not wait for the user")
                await asyncio.sleep(0.01)
            return await first_write(first), await attempt
        finally:
            if not attempt.done():
                attempt.cancel()
                await asyncio.gather(attempt, return_exceptions=True)


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_M01_same_report_sent_concurrently(sessions):
    from app.api.routers.moderation import create_content_report
    from app.models import ContentReport
    from app.schemas import ContentReportCreate

    async def report(db):
        try:
            await create_content_report(ContentReportCreate(
                content_type="user_profile", reported_user_id=2, reason="spam"), "1", db)
            return 201
        except HTTPException as exc:
            return exc.status_code

    outcomes = await asyncio.wait_for(competing_writes(sessions, report, report), timeout=10)
    assert sorted(outcomes) == [201, 400]
    async with sessions() as db:
        reports = (await db.scalars(select(ContentReport))).all()
        assert len(reports) == 1 and reports[0].reported_user_id == 2


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_M02_block_races_friend_accept(sessions):
    from app.api.routers.friends import accept_friend_invite
    from app.api.routers.moderation import block_user
    from app.models import FriendInvite, user_friends
    from app.schemas import BlockUserCreate

    async with sessions.begin() as db:
        db.add(FriendInvite(sender_id=2, receiver_id=1))

    async def accept(db):
        try:
            await accept_friend_invite(1, "1", db)
        except HTTPException as exc:
            assert exc.status_code == 404

    async def block(db):
        await block_user(BlockUserCreate(blocked_user_id=2), "1", db)

    await asyncio.wait_for(competing_writes(sessions, block, accept), timeout=10)
    async with sessions() as db:
        assert not (await db.execute(select(user_friends))).all()
        assert not await db.scalar(select(FriendInvite.id).where(FriendInvite.status == "pending"))


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
@pytest.mark.parametrize("action", ["submit", "approve", "settle"])
@pytest.mark.parametrize("delete_first", [True, False])
async def test_host_deletion_serializes_with_proof(sessions, action, delete_first):
    from app.api.routers.users import delete_account
    from app.api.routers.plans.penalty import penalty_requests as proof
    from app.models import PenaltyApprovalRequest
    from app.schemas import PenaltyApprovalRequestCreate

    async with sessions.begin() as db:
        (await db.get(Plan, 1)).host_id = 1
    await sweep(END, sessions)

    async def submit(db):
        return await proof.send_penalty_approval_request(1, PenaltyApprovalRequestCreate(comment="Done"), "2", db)

    if action == "approve":
        async with sessions() as db:
            rid = (await submit(db)).id

    async def compete(db):
        try:
            if action == "submit":
                await submit(db)
            elif action == "approve":
                await proof.decide(db, 1, rid, "1", True)
            else:
                await service.finalize(db, 1, 2, END)
                await db.commit()
        except HTTPException as exc:
            assert exc.status_code == 404

    async def remove(db):
        await delete_account("1", db)

    async with sessions() as winner, sessions() as other:
        await winner.scalar(select(Plan.id).with_for_update())
        first, second = (remove, compete) if delete_first else (compete, remove)
        await asyncio.wait_for(asyncio.gather(first(winner), second(other)), timeout=12)
    async with sessions() as db:
        assert not await db.scalar(select(Plan.id))
        assert not await db.scalar(select(PenaltyApprovalRequest.id))
        assert await db.scalar(select(UserTrustStats.total_plans).where(UserTrustStats.user_id == 2)) == 1


class ActivityRecorder:
    def __init__(self):
        self.events = []

    async def send(self, token, aps, ttl):
        from aioapns.common import NotificationResult
        self.events.append((token, aps, ttl))
        return NotificationResult("test", "200")


async def activity_device(sessions, enabled=True):
    from app.api.routers.users import register_activity
    from app.schemas import PlanActivityRegistration
    registration = PlanActivityRegistration(recipient_id=1, installation=uuid4(), token="ab" * 32)
    async with sessions.begin() as db:
        user = await db.get(User, 1)
        user.reminder_device = {"installation": str(registration.installation), "starts": {}}
        (await db.get(Plan, 1)).arrival_enabled = enabled
        await db.flush()
        await register_activity(registration, user, db)
    return registration


async def activity_tick(sessions, offset, sender):
    from app.services import plan_activity
    now = START + timedelta(seconds=offset)
    async with sessions.begin() as db:
        reserved = await plan_activity.reserve(db, now)
    async with sessions.begin() as db:
        await plan_activity.deliver_one(db, now, sender)
    return reserved


async def register_update(sessions, registration, sender, token):
    from app.api.routers.users import register_activity
    from app.models import PlanActivity
    from app.schemas import PlanActivityRegistration
    occurrence = sender.events[0][1]["attributes"]["occurrence"]
    change = PlanActivityRegistration(recipient_id=1, installation=registration.installation,
                                      occurrence=occurrence, token=token)
    async with sessions.begin() as db:
        await register_activity(change, await db.get(User, 1), db)
    if token:
        async with sessions.begin() as db:
            (await db.get(PlanActivity, occurrence)).next_check = START - timedelta(minutes=15)


@pytest.mark.parametrize("enabled", [True, False])
async def test_activity_milestones(sessions, enabled):
    registration = await activity_device(sessions, enabled)
    sender = ActivityRecorder()
    assert not await activity_tick(sessions, -901, sender)
    assert await activity_tick(sessions, -900, sender)
    assert sender.events[0][0] == registration.token
    first = sender.events[0][1]
    assert first["attributes-type"] == "UpcomingPlanAttributes"
    assert first["content-state"]["location"] == "Cafe"
    assert first["content-state"]["title"] == "Lunch"
    await register_update(sessions, registration, sender, "cd" * 32)
    for offset in [-899, -302, -300, -295, -60, -2, 0, 2, 60]:
        assert not await activity_tick(sessions, offset, sender)
    assert [event["event"] for _, event, _ in sender.events] == ["start", "update", "update", "update", "end"]
    assert [event["content-state"]["milestone"] for _, event, _ in sender.events[:4]] == [900, 300, 60, 0]
    assert all("alert" in event and "sound" not in event["alert"] for _, event, _ in sender.events[:4])
    assert all(token == "cd" * 32 for token, _, _ in sender.events[1:])
    assert sender.events[3][1]["alert"]["body"] == ("Tap to check in" if enabled else "Starting now")
    assert "alert" not in sender.events[-1][1]


@pytest.mark.parametrize("action", ["cancel", "dismiss", "logout", "move", "checkin", "disable"])
async def test_activity_cleanup(sessions, action):
    registration = await activity_device(sessions)
    sender = ActivityRecorder()
    assert await activity_tick(sessions, -180, sender)
    assert sender.events[0][1]["alert"]["body"] == "Open plan"
    await register_update(sessions, registration, sender, None if action == "dismiss" else "cd" * 32)
    async with sessions.begin() as db:
        plan = await db.get(Plan, 1)
        if action == "cancel":
            plan.status = "cancelled"
        elif action == "move":
            plan.start_time = START + timedelta(hours=1)
        elif action == "checkin":
            await service.finalize(db, 1, 1, START, HERE)
        elif action in ("logout", "disable"):
            user = await db.get(User, 1)
            user.reminder_device = None if action == "logout" else {"installation": str(registration.installation)}
    assert not await activity_tick(sessions, 1 if action == "checkin" else -120, sender)
    if action == "dismiss":
        assert len(sender.events) == 1
    else:
        assert sender.events[-1][1]["event"] == "end"
        assert sender.events[-1][1]["content-state"]["phase"] == ("confirmed" if action == "checkin" else "ended")


async def test_activity_registration_bound_to_device(sessions):
    from app.api.routers.users import register_activity
    registration = await activity_device(sessions)
    registration.installation = uuid4()
    async with sessions.begin() as db:
        with pytest.raises(HTTPException) as exc:
            await register_activity(registration, await db.get(User, 1), db)
        assert exc.value.status_code == 409


async def test_activity_preempts_for_nearer_meetup(sessions):
    registration = await activity_device(sessions)
    sender = ActivityRecorder()
    assert await activity_tick(sessions, -600, sender)
    await register_update(sessions, registration, sender, "cd" * 32)
    async with sessions.begin() as db:
        db.add(Plan(title="Earlier", start_time=START - timedelta(minutes=2),
                    participants=[await db.get(User, 1)], arrival_enabled=False))
    assert not await activity_tick(sessions, -500, sender)
    assert sender.events[-1][1]["event"] == "end"
    assert await activity_tick(sessions, -499, sender)
    assert sender.events[-1][1]["content-state"]["title"] == "Earlier"
    assert not await activity_tick(sessions, -100, sender)
    assert await activity_tick(sessions, -99, sender)
    assert sender.events[-1][1]["content-state"]["title"] == "Lunch"


async def test_activity_late_token_does_not_replay_alerts(sessions):
    registration = await activity_device(sessions)
    sender = ActivityRecorder()
    assert await activity_tick(sessions, -900, sender)
    assert not await activity_tick(sessions, -300, sender)
    await register_update(sessions, registration, sender, "cd" * 32)
    assert not await activity_tick(sessions, -150, sender)
    assert "alert" not in sender.events[-1][1]
    assert not await activity_tick(sessions, -60, sender)
    assert sender.events[-1][1]["alert"]["body"] == "Starts in 1 minute"


@pytest.mark.skipif(not os.getenv("ARRIVAL_TEST_DB", "").startswith("postgresql"), reason="requires row locks")
async def test_activity_concurrent_reservations(sessions):
    from app.services.plan_activity import reserve
    await activity_device(sessions)
    async with sessions.begin() as first, sessions.begin() as second:
        assert await reserve(first, START - timedelta(minutes=15))
        assert not await reserve(second, START - timedelta(minutes=15))


async def test_activity_sender_uses_dedicated_topic_and_push_type(monkeypatch):
    from unittest.mock import AsyncMock
    from app.services.plan_activity import ActivitySender, settings

    sender = ActivitySender()
    transport = AsyncMock()
    topics = []

    def initialize(topic):
        topics.append(topic)
        sender.client = transport

    monkeypatch.setattr(sender, "_initialize_client", initialize)
    await sender.send("ab" * 32, {"event": "update"}, 15)
    assert topics == [settings.APNS_BUNDLE_ID + ".push-type.liveactivity"]
    request = transport.send_notification.await_args.args[0]
    assert request.push_type.value == "liveactivity"
    assert request.message == {"aps": {"event": "update"}}
    assert request.time_to_live == 15
    assert request.priority == 10


async def test_activity_ambiguous_start_never_duplicates(sessions):
    from unittest.mock import AsyncMock

    await activity_device(sessions)
    sender = AsyncMock()
    sender.send.side_effect = asyncio.TimeoutError()
    assert await activity_tick(sessions, -900, sender)
    assert not await activity_tick(sessions, -890, sender)
    assert not await activity_tick(sessions, -300, sender)
    sender.send.assert_awaited_once()
