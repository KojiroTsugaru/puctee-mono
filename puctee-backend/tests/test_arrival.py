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
from app.models import Location, Plan, PlanInvite, User, UserTrustStats, plan_participants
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
            users = [User(id=i, username=str(i), display_name=str(i), email=f"u{i}@example.com", trust_stats=[UserTrustStats()]) for i in (1, 2)]
            db.add(Plan(title="Lunch", start_time=START, participants=users,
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
                "participants": [2], "penalty": {"content": "Coffee"},
            })
            assert created.is_success, created.text
            plan = created.json()
            pid = plan["id"]
            invite = plan["invites"][0]["id"]

            async def snapshot():
                return [r for r in (await client.get("arrival-reminders")).json() if r["plan_id"] == pid]

            assert len(await snapshot()) == 1
            account = "2"
            assert not await snapshot()
            response = await client.put(f"invites/{invite}?status=accepted")
            assert response.is_success, response.text
            assert len(response.json()["plan"]["participants"]) == 2
            assert len(await snapshot()) == 1
            account = "1"
            edit = {"title": "Lunch", "start_time": (START + timedelta(days=2)).isoformat(),
                    "location": {"name": "Cafe", "latitude": 1, "longitude": 1},
                    "penalty": {"content": "Coffee"}, "participants": [1, 2]}
            response = await client.put(str(pid), json=edit)
            assert response.is_success, response.text
            assert (await snapshot())[0]["title"] == "Lunch"
            assert (await client.put(str(pid), json=dict(edit, participants=[1]))).is_success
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
async def test_conflicting_invite_responses_keep_membership_and_reminders_consistent(sessions):
    from app.api.routers.plans.invites import update_plan_invite

    async with sessions.begin() as db:
        plan = Plan(title="Park", start_time=START + timedelta(days=1),
                    locations=[Location(name="Park", user_id=1, latitude=0, longitude=0)],
                    invites=[PlanInvite(user_id=2)])
        db.add(plan)
        await db.flush()
        pid, iid = plan.id, plan.invites[0].id

    async def answer(status):
        async with sessions() as db:
            try:
                return (await update_plan_invite(iid, status, "2", db)).status
            except HTTPException as error:
                assert error.status_code == 409
                return None

    results = await asyncio.gather(answer("accepted"), answer("rejected"))
    assert results.count(None) == 1
    winner = next(result for result in results if result)
    assert await answer(winner) == winner
    async with sessions() as db:
        assert (await db.get(PlanInvite, iid)).status == winner
        member = await db.scalar(select(plan_participants.c.user_id).where(
            plan_participants.c.plan_id == pid, plan_participants.c.user_id == 2))
        scheduled = any(row["plan_id"] == pid for row in await reminders("2", db))
        assert (member == 2) == scheduled == (winner == "accepted")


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
