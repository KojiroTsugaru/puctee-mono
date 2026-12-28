from datetime import datetime, timedelta, timezone
from math import radians, sin, cos, sqrt, atan2

from fastapi import HTTPException
from sqlalchemy import exists, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Location, Penalty, Plan, PlanInvite, UserTrustStats, plan_participants as members
from app.schemas import LocationCheck, LocationCheckResponse
from app.services.trust_level import update_trust_level

WINDOW = timedelta(seconds=60)
ACTIVE = ("upcoming", "ongoing")


def accepted_member():
    # Creators have no invite. Never charge a pending or rejected invitee.
    return ~exists().where(
        PlanInvite.plan_id == members.c.plan_id,
        PlanInvite.user_id == members.c.user_id,
        PlanInvite.status != "accepted",
    ).correlate(members)


def pending():
    return select(members.c.plan_id, members.c.user_id).where(
        members.c.checked_at.is_(None), members.c.arrival_status.is_(None), accepted_member()
    )


def eligible():
    return pending().join(Plan, Plan.id == members.c.plan_id).where(
        Plan.arrival_enabled, Plan.status.in_(ACTIVE), Plan.locations.any()
    )


def calculate_distance(lat1, lon1, lat2, lon2):
    """Haversine distance in kilometers."""
    lat1, lon1, lat2, lon2 = map(radians, (lat1, lon1, lat2, lon2))
    a = sin((lat2 - lat1) / 2)**2 + cos(lat1) * cos(lat2) * sin((lon2 - lon1) / 2)**2
    return 6371 * 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))


def stored_result(row) -> LocationCheckResponse:
    return LocationCheckResponse(is_arrived=row.arrival_status == "on_time",
                                 distance=row.distance, prev_trust_level=row.prev_trust_level,
                                 new_trust_level=row.new_trust_level)


async def finalize(db: AsyncSession, plan_id: int, user_id: int, now: datetime,
                   location: LocationCheck | None = None) -> LocationCheckResponse:
    # Lock order is identical for the API and worker. Serialize plan completion,
    # then serialize trust updates across overlapping plans for the same user.
    plan = await db.scalar(select(Plan).where(Plan.id == plan_id).with_for_update()
                           .execution_options(populate_existing=True))
    if not plan:
        raise HTTPException(404, "Plan not found")
    key = (members.c.plan_id == plan_id, members.c.user_id == user_id)
    row = (await db.execute(select(members).where(*key).with_for_update())).first()
    if not row:
        raise HTTPException(403, "Not a participant")
    if row.new_trust_level is not None:
        return stored_result(row)
    if not await db.scalar(eligible().where(*key)):
        raise HTTPException(409, "Plan is not eligible for check-in")
    start = plan.start_time
    if start.tzinfo is None:  # SQLite stores UTC without the offset
        start = start.replace(tzinfo=timezone.utc)
    if now < start:
        raise HTTPException(409, "Check-in has not started")

    distance = None
    if now < start + WINDOW:
        if location is None:
            raise HTTPException(409, "Check-in requires a location")
        destination = await db.scalar(select(Location).where(Location.plan_id == plan_id)
                                      .order_by(Location.id).limit(1))
        distance = calculate_distance(location.latitude, location.longitude,
                                      destination.latitude, destination.longitude)
    arrived = distance is not None and distance <= 0.1
    status = "on_time" if arrived else "late"

    stats = await db.scalar(select(UserTrustStats).where(UserTrustStats.user_id == user_id)
                            .with_for_update().execution_options(populate_existing=True))
    if stats is None:
        raise HTTPException(409, "Missing trust statistics")
    previous = stats.trust_level
    stats.total_plans += 1
    if arrived:
        stats.on_time_streak += 1
        stats.best_on_time_streak = max(stats.best_on_time_streak, stats.on_time_streak)
    else:
        stats.late_plans += 1
        stats.on_time_streak = 0
    update_trust_level(stats, status)
    result = LocationCheckResponse(is_arrived=arrived, distance=distance,
                                   prev_trust_level=previous, new_trust_level=stats.trust_level)
    penalty = "none"
    if row.penalty_status == "exempted":
        penalty = "exempted"
    elif not arrived and await db.scalar(select(Penalty.id).where(Penalty.plan_id == plan_id).limit(1)):
        penalty = "required"
    await db.execute(update(members).where(*key).values(
        arrival_status=status, checked_at=now, penalty_status=penalty,
        distance=distance, prev_trust_level=previous, new_trust_level=stats.trust_level,
    ))
    remaining = await db.scalar(pending().where(members.c.plan_id == plan_id).limit(1))
    plan.status = "ongoing" if remaining else "completed"
    return result
