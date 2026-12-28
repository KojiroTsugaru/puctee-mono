"""Short-lived plan positions, independent of arrival and penalty records."""
import asyncio
import logging
from contextlib import asynccontextmanager, suppress
from typing import Literal

from fastapi import APIRouter, Depends, Header, HTTPException, Response, WebSocket, WebSocketDisconnect
from fastapi.security.utils import get_authorization_scheme_param
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field
from sqlalchemy import text

from jose import jwt, JWTError
from app.core.auth import oauth2_scheme
from app.core.config import settings
from app.db.session import AsyncSessionLocal

router = APIRouter(prefix="/api/plans")
logger = logging.getLogger(__name__)


def identity(token: str = Depends(oauth2_scheme)):
    try:
        claims = jwt.decode(token, settings.SECRET_KEY, algorithms=[settings.ALGORITHM],
                            options={"require_exp": True})
        if claims.get("kind") != "access" or not claims.get("sid") or not claims.get("uid"):
            raise JWTError()
        return {"uid": claims["uid"], "sid": claims["sid"]}
    except JWTError:
        raise HTTPException(401, "Access token required") from None


class Position(BaseModel):
    model_config = ConfigDict(extra="forbid", allow_inf_nan=False)
    latitude: float = Field(ge=-90, le=90, strict=True)
    longitude: float = Field(ge=-180, le=180, strict=True)
    sampled_at: AwareDatetime
    consent: Literal[True]


# Each operation uses one statement snapshot, including the authorization check.
ELIGIBLE = """
    WITH viewer AS (
        SELECT p.id AS plan_id, u.id AS user_id, p.start_time
        FROM plans p
        JOIN plan_participants m ON m.plan_id = p.id
        JOIN users u ON u.id = m.user_id
        WHERE p.id = :plan AND u.id = :uid AND u.is_active
          AND NOT EXISTS (SELECT FROM revoked_live_sessions WHERE sid = :sid)
          AND p.status = 'upcoming'
          AND p.start_time > statement_timestamp()
          AND p.start_time <= statement_timestamp() + interval '15 minutes'
          AND EXISTS (SELECT FROM plan_participants other
                      WHERE other.plan_id = p.id AND other.user_id <> m.user_id)
    )
"""

# A reschedule can leave both dates inside the same 15-minute window.
# Bind new senders to the start they opted into, without changing the sample
# shape for installed clients. The socket also pins its exact first DB value.
START_HEADER = Header(None, alias="X-Plan-Start", ge=0, le=253402300799)
WRITE = text(ELIGIBLE + """
    , consented AS (
        SELECT * FROM viewer
        WHERE CAST(:expected_start AS bigint) IS NULL
           OR floor(extract(epoch FROM start_time)) = :expected_start
    )
    , saved AS (
        INSERT INTO location_shares
            (plan_id, user_id, latitude, longitude, sampled_at, plan_start, expires_at)
        SELECT plan_id, user_id, :lat, :lon, :sample, start_time,
               least(start_time, statement_timestamp() + interval '45 seconds')
        FROM consented
        WHERE CAST(:sample AS timestamptz) BETWEEN
              statement_timestamp() - interval '30 seconds'
              AND statement_timestamp() + interval '5 seconds'
        ON CONFLICT (plan_id, user_id) DO UPDATE SET
            latitude = excluded.latitude, longitude = excluded.longitude,
            sampled_at = excluded.sampled_at, updated_at = excluded.updated_at,
            plan_start = excluded.plan_start, expires_at = excluded.expires_at
        WHERE location_shares.sampled_at < excluded.sampled_at
          AND location_shares.updated_at <= excluded.updated_at - interval '5 seconds'
        RETURNING user_id
    )
    SELECT EXISTS(SELECT FROM saved) FROM consented
""")

READ = text(ELIGIBLE + """
    SELECT coalesce(json_agg(json_build_object(
        'plan_id', s.plan_id, 'user_id', s.user_id, 'display_name', u.display_name,
        'profile_image_url', u.profile_image_url, 'latitude', s.latitude,
        'longitude', s.longitude, 'updated_at', s.updated_at,
        'expires_at', extract(epoch FROM s.expires_at)
    )) FILTER (WHERE u.id IS NOT NULL), '[]') AS positions, v.start_time
    FROM viewer v LEFT JOIN location_shares s ON s.plan_id = v.plan_id
        AND s.user_id <> v.user_id AND s.expires_at > statement_timestamp()
        AND s.plan_start = v.start_time
        AND NOT EXISTS (SELECT FROM blocked_users b WHERE
            (b.blocker_user_id=v.user_id AND b.blocked_user_id=s.user_id) OR
            (b.blocker_user_id=s.user_id AND b.blocked_user_id=v.user_id))
    LEFT JOIN users u ON u.id = s.user_id AND u.is_active
    GROUP BY v.user_id, v.start_time
""")


@router.put("/{plan_id}/live", status_code=204)
async def publish(plan_id: int, position: Position, session=Depends(identity),
                  expected_start: int | None = START_HEADER):
    async with AsyncSessionLocal.begin() as db:
        saved = await db.scalar(WRITE, dict(plan=plan_id, **session,
                                           lat=position.latitude, lon=position.longitude,
                                           sample=position.sampled_at, expected_start=expected_start))
        if saved is None:
            raise HTTPException(403, "Sharing unavailable")
        if not saved:
            raise HTTPException(429, "Wait for a fresh sample")
    return Response(status_code=204)


@router.delete("/{plan_id}/live", status_code=204)
async def withdraw(plan_id: int, session=Depends(identity), expected_start: int | None = START_HEADER):
    async with AsyncSessionLocal.begin() as db:
        await db.execute(text("""
            DELETE FROM location_shares WHERE plan_id = :plan
              AND user_id = :uid
              AND (CAST(:expected_start AS bigint) IS NULL
                   OR floor(extract(epoch FROM plan_start)) = :expected_start)
              AND NOT EXISTS (SELECT FROM revoked_live_sessions WHERE sid = :sid)
        """), dict(plan=plan_id, **session, expected_start=expected_start))
    return Response(status_code=204)


@router.websocket("/{plan_id}/live")
async def stream(socket: WebSocket, plan_id: int, expected_start: int | None = START_HEADER):
    scheme, token = get_authorization_scheme_param(socket.headers.get("authorization"))
    if scheme.lower() != "bearer":
        await socket.close(code=1008)
        return
    try:
        # Ordered full snapshots also propagate withdrawals and expired markers.
        # Never hold a pool connection while waiting for the next tick.
        subscribed_start = None
        while True:
            session = identity(token)
            async with AsyncSessionLocal() as db:
                row = (await db.execute(READ, dict(plan=plan_id, **session))).one_or_none()
            if (row is None or
                    (subscribed_start is not None and subscribed_start != row.start_time) or
                    (expected_start is not None and expected_start != int(row.start_time.timestamp()))):
                await socket.close(code=1008)
                return
            if subscribed_start is None:
                await socket.accept()
                subscribed_start = row.start_time
            await asyncio.wait_for(socket.send_json(row.positions), timeout=5)
            try:
                message = await asyncio.wait_for(socket.receive(), timeout=3)
            except asyncio.TimeoutError:
                continue
            if message["type"] != "websocket.disconnect":
                await socket.close(code=1008)
            return
    except HTTPException:
        await socket.close(code=1008)
    except (WebSocketDisconnect, OSError, asyncio.TimeoutError):
        return


async def purge_once():
    async with AsyncSessionLocal.begin() as db:
        await db.execute(text("DELETE FROM revoked_live_sessions WHERE expires_at <= now()"))
        await db.execute(text("""
            DELETE FROM location_shares s USING plans p
            WHERE s.plan_id = p.id AND (s.expires_at <= statement_timestamp()
                OR p.status <> 'upcoming' OR p.start_time <> s.plan_start)
        """))


async def purge():
    while True:
        try:
            await purge_once()
        except Exception:
            logger.error("Live position cleanup failed")
        await asyncio.sleep(30)


@asynccontextmanager
async def live_cleanup():
    task = asyncio.create_task(purge())
    try:
        yield
    finally:
        task.cancel()
        with suppress(asyncio.CancelledError):
            await task
