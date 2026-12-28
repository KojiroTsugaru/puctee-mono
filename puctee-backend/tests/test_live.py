"""Run only against an explicitly supplied disposable migrated PostgreSQL DB."""
import os
from datetime import datetime, timedelta, timezone
from uuid import uuid4

import psycopg2
import pytest
from fastapi import FastAPI, WebSocketDisconnect
from fastapi.testclient import TestClient
from sqlalchemy.ext.asyncio import AsyncSession, create_async_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import NullPool

from app.api.routers import live, auth as account
from app.api.routers.plans import participation
from app.db.session import get_db
from app.core.auth import create_access_token

URL = os.environ.get("MIGRATED_TEST_DB")
pytestmark = pytest.mark.skipif(not URL, reason="Needs disposable migrated PostgreSQL")


@pytest.fixture
def group(monkeypatch):
    engine = create_async_engine(URL, poolclass=NullPool)
    monkeypatch.setattr(live, "AsyncSessionLocal", sessionmaker(engine, class_=AsyncSession))
    app = FastAPI()
    app.include_router(live.router)
    app.include_router(participation.router, prefix="/api/plans")
    app.include_router(account.router, prefix="/api/auth")

    async def session():
        async with live.AsyncSessionLocal() as db:
            yield db

    app.dependency_overrides[get_db] = session
    conn = psycopg2.connect(URL.replace("+asyncpg", ""))
    conn.autocommit = True
    cursor = conn.cursor()
    users, plans, auth = [], [], []
    try:
        for _ in range(3):
            name = uuid4().hex
            cursor.execute("INSERT INTO users(username,display_name,email,hashed_password,is_active) "
                           "VALUES (%s,'Test',%s,'fixture',true) RETURNING id", (name, name+"@test.invalid"))
            users.append(cursor.fetchone()[0])
            auth.append({"Authorization": "Bearer " + create_access_token(
                {"sub": name, "uid": users[-1], "sid": name, "kind": "access"})})
        with TestClient(app) as client:
            for method in ("code", "token"):
                cursor.execute("INSERT INTO plans(title,status,start_time,host_id) VALUES "
                               "('Test','upcoming',now()+interval '10 minutes',%s) RETURNING id", (users[0],))
                plan = cursor.fetchone()[0]
                plans.append(plan)
                cursor.execute("INSERT INTO plan_participants(plan_id,user_id) VALUES (%s,%s)", (plan, users[0]))
                path = f"/api/plans/{plan}"
                settings = client.put(path + "/share", headers=auth[0],
                                      json={"action": "regenerate", "friends_only": False})
                assert settings.is_success, settings.text
                credential = {method: settings.json()[method]}
                assert client.post("/api/plans/preview", headers=auth[1], json=credential).is_success
                for actor in auth:
                    assert client.put(path + "/live", headers=actor, json=sample()).status_code == 403
                assert client.post(path + "/join", headers=auth[1], json=credential).is_success
                assert client.put(path + "/share", headers=auth[0], json={"friends_only": True}).is_success
                assert client.post(path + "/join", headers=auth[2], json=credential).status_code == 403
                assert client.put(path + "/live", headers=auth[2], json=sample()).status_code == 403
            yield client, cursor, users, plans, auth
    finally:
        cursor.execute("DELETE FROM plan_invites WHERE plan_id=ANY(%s)", (plans,))
        cursor.execute("DELETE FROM plan_participants WHERE plan_id=ANY(%s)", (plans,))
        cursor.execute("DELETE FROM plans WHERE id=ANY(%s)", (plans,))
        cursor.execute("DELETE FROM users WHERE id=ANY(%s)", (users,))
        conn.close()


def sample(**changes):
    return dict(dict(latitude=10.2, longitude=20.3, consent=True,
                     sampled_at=datetime.now(timezone.utc).isoformat()), **changes)


def test_permissions(group):
    client, cursor, users, plans, auth = group
    path = f"/api/plans/{plans[0]}/live"
    assert client.put(path, json=sample()).status_code == 401
    for headers in ({}, auth[2], {"Authorization": "Bearer invalid"}):
        with pytest.raises(WebSocketDisconnect):
            with client.websocket_connect(path, headers=headers):
                pytest.fail("Unauthorized socket")
    assert client.put(path, json=sample(), headers=auth[2]).status_code == 403
    for invalid in (sample(user_id=users[1]), sample(consent=False), sample(latitude=91),
                    sample(longitude=-181), sample(sampled_at="invalid")):
        assert client.put(path, json=invalid, headers=auth[0]).status_code == 422
    stale = sample(sampled_at="2020-01-01T00:00:00Z")
    assert client.put(path, json=stale, headers=auth[0]).status_code == 429
    for delta in (0, 901, -10):
        cursor.execute("UPDATE plans SET start_time=now()+%s*interval '1 second' WHERE id=%s",
                       (delta, plans[0]))
        assert client.put(path, json=sample(), headers=auth[0]).status_code == 403
    cursor.execute("UPDATE plans SET start_time=now()+interval '15 minutes' WHERE id=%s", (plans[0],))
    assert client.put(path, json=sample(), headers=auth[0]).status_code == 204
    cursor.execute("UPDATE plans SET status='cancelled' WHERE id=%s", (plans[0],))
    assert client.put(path, json=sample(), headers=auth[1]).status_code == 403


def test_duplex_reconnect_and_revocation(group):
    client, cursor, users, plans, auth = group
    path = f"/api/plans/{plans[0]}/live"
    for headers in auth[:2]:
        body = sample()
        assert client.put(path, json=body, headers=headers).status_code == 204
        assert client.put(path, json=body, headers=headers).status_code == 429
    with client.websocket_connect(f"/api/plans/{plans[1]}/live", headers=auth[1]) as other:
        assert other.receive_json() == []
    for viewer in [0, 1, 0]:
        with client.websocket_connect(path, headers=auth[viewer]) as stream:
            rows = stream.receive_json()
            assert [row["user_id"] for row in rows] == [users[1-viewer]]
            assert rows[0]["expires_at"] > datetime.now(timezone.utc).timestamp()
    with client.websocket_connect(path, headers=auth[1]) as stream:
        assert stream.receive_json()
        assert client.delete(path, headers=auth[0]).status_code == 204
        assert stream.receive_json() == []
        assert client.delete(f"/api/plans/{plans[0]}/members/{users[1]}", headers=auth[0]).status_code == 204
        with pytest.raises(WebSocketDisconnect):
            stream.receive_json()
    cursor.execute("SELECT count(*) FROM location_shares WHERE plan_id=%s", (plans[0],))
    assert cursor.fetchone() == (0,)
    assert client.put(path, json=sample(), headers=auth[0]).status_code == 403


def test_refresh_logout_and_expiry(group):
    client, cursor, users, plans, auth = group
    path = f"/api/plans/{plans[0]}/live"
    cursor.execute("SELECT username FROM users WHERE id=%s", (users[0],))
    name, = cursor.fetchone()
    claims = {"sub": name, "uid": users[0], "sid": name, "kind": "access"}
    expired = create_access_token(claims, expires_delta=timedelta(seconds=-10))
    refresh = account.create_refresh_token({**claims, "kind": "refresh"})
    for invalid in (expired, refresh):
        assert client.put(path, headers={"Authorization": "Bearer "+invalid}, json=sample()).status_code == 401
    response = client.post("/api/auth/refresh", json={"refresh_token": refresh})
    assert response.status_code == 200
    tokens = response.json()
    headers = {"Authorization": "Bearer "+tokens["access_token"]}
    assert client.put(path, headers=headers, json=sample()).status_code == 204
    try:
        with client.websocket_connect(path, headers=headers) as socket:
            assert socket.receive_json() == []
            body = {"refresh_token": tokens["refresh_token"]}
            assert client.post("/api/auth/logout", json=body, headers=headers).status_code == 200
            assert client.post("/api/auth/refresh", json=body).status_code == 401
            with pytest.raises(WebSocketDisconnect):
                socket.receive_json()
        assert client.put(path, headers=headers, json=sample()).status_code == 403
        cursor.execute("SELECT count(*) FROM location_shares WHERE plan_id=%s", (plans[0],))
        assert cursor.fetchone() == (0,)
    finally:
        cursor.execute("DELETE FROM revoked_live_sessions WHERE sid=%s", (name,))


def test_expiry_and_reschedule(group):
    import asyncio

    client, cursor, users, plans, auth = group
    for plan in plans:
        path = f"/api/plans/{plan}/live"
        assert client.put(path, headers=auth[0], json=sample()).status_code == 204
    cursor.execute("UPDATE location_shares SET updated_at=now()-interval '46 seconds', "
                   "expires_at=now()-interval '1 second' WHERE plan_id=%s", (plans[0],))
    cursor.execute("UPDATE plans SET start_time=start_time+interval '1 minute' WHERE id=%s", (plans[1],))
    for plan in plans:
        with client.websocket_connect(f"/api/plans/{plan}/live", headers=auth[1]) as stream:
            assert stream.receive_json() == []
    asyncio.run(live.purge_once())
    cursor.execute("SELECT count(*) FROM location_shares WHERE plan_id=ANY(%s)", (plans,))
    assert cursor.fetchone() == (0,)


def test_private_tables_reject_direct_clients():
    tables = ("users", "plans", "plan_participants", "plan_invites", "plan_removals",
              "alembic_version", "location_shares", "revoked_live_sessions",
              "provider_attempts", "provider_identities")
    conn = psycopg2.connect(URL.replace("+asyncpg", ""))
    try:
        with conn.cursor() as cursor:
            for table in tables:
                cursor.execute("""
                    SELECT relrowsecurity, NOT EXISTS (
                        SELECT FROM pg_roles WHERE rolname IN ('anon','authenticated')
                        AND (has_table_privilege(oid, %s, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
                             OR has_any_column_privilege(oid, %s, 'SELECT,INSERT,UPDATE,REFERENCES'))
                    ) FROM pg_class WHERE oid = %s::regclass
                """, (table, table, table))
                assert cursor.fetchone() == (True, True), table
            cursor.execute("""
                SELECT pubname FROM pg_publication_tables
                WHERE schemaname='public' AND tablename='location_shares'
            """)
            assert not cursor.fetchall()
    finally:
        conn.close()


@pytest.mark.asyncio
async def test_snapshot_burst(group, capsys):
    """Exercise a synchronized tick with the production pool limits on local PG."""
    import asyncio
    from time import perf_counter

    client, _, users, plans, headers = group
    path = f"/api/plans/{plans[0]}/live"
    response = client.put(path, headers=headers[1], json=sample())
    assert response.is_success, response.text
    engine = create_async_engine(
        URL, pool_size=3, max_overflow=5, pool_pre_ping=True,
        connect_args={"prepared_statement_cache_size": 0, "statement_cache_size": 0},
    )

    async def read():
        async with AsyncSession(engine) as db:
            rows = await db.scalar(live.READ, dict(plan=plans[0], uid=users[0], sid="viewer"))
            assert [row["user_id"] for row in rows] == [users[1]]

    try:
        start = perf_counter()
        await asyncio.gather(*(read() for _ in range(100)))
        with capsys.disabled():
            print(f"100 concurrent snapshot reads in {perf_counter() - start:.3f}s")
    finally:
        await engine.dispose()


def test_L02_block_filters_both_streams(group):
    client, cursor, users, plans, auth = group
    path = f"/api/plans/{plans[0]}/live"
    for headers in auth[:2]:
        assert client.put(path, json=sample(), headers=headers).status_code == 204
    with client.websocket_connect(path, headers=auth[1]) as stream:
        assert stream.receive_json()
        cursor.execute("INSERT INTO blocked_users(blocker_user_id, blocked_user_id) VALUES (%s,%s)", users[:2])
        assert stream.receive_json() == []
    with client.websocket_connect(path, headers=auth[0]) as stream:
        assert stream.receive_json() == []


def test_L04_previous_sharing_consent_does_not_follow_new_start(group):
    """Moving between two eligible times must end the old stream and sender."""
    client, cursor, users, plans, auth = group
    plan = plans[0]
    path = f"/api/plans/{plan}/live"
    cursor.execute("SELECT floor(extract(epoch FROM start_time))::bigint FROM plans WHERE id=%s", (plan,))
    previous = str(cursor.fetchone()[0])
    viewer = {**auth[0], "X-Plan-Start": previous}
    with client.websocket_connect(path, headers=viewer) as stream:
        assert stream.receive_json() == []
        cursor.execute("UPDATE plans SET start_time=start_time+interval '1 minute' WHERE id=%s", (plan,))
        assert client.put(path, json=sample(), headers=auth[1]).status_code == 204
        with pytest.raises(WebSocketDisconnect):
            stream.receive_json()
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(path, headers=viewer):
            pytest.fail("Stale subscription")
    assert client.put(path, json=sample(), headers=viewer).status_code == 403
    current = {**viewer, "X-Plan-Start": str(int(previous) + 60)}
    assert client.put(path, json=sample(), headers=current).status_code == 204
    assert client.delete(path, headers=viewer).status_code == 204
    with client.websocket_connect(path, headers=auth[1]) as stream:
        assert [row["user_id"] for row in stream.receive_json()] == [users[0]]
    assert client.delete(path, headers=current).status_code == 204
    with client.websocket_connect(path, headers=current) as stream:
        assert [row["user_id"] for row in stream.receive_json()] == [users[1]]
        assert client.delete(f"/api/plans/{plan}/leave", headers=auth[1]).status_code == 204
        with pytest.raises(WebSocketDisconnect):
            stream.receive_json()
    assert client.put(path, json=sample(), headers=current).status_code == 403
