from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException, Response
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.auth import get_current_username
from app.db.session import get_db
from app.models import Plan, User, plan_participants
from app.schemas import ArrivalReminder, LocationCheck, LocationCheckResponse
from app.services.arrival.arrival_service import ACTIVE, WINDOW, accepted_member, eligible, finalize, stored_result

router = APIRouter()


@router.get("/arrival-reminders", response_model=list[ArrivalReminder])
async def reminders(current_user: str = Depends(get_current_username), db: AsyncSession = Depends(get_db)):
    """Complete reminder snapshot, independent of the paginated plan list."""
    rows = await db.execute(eligible().add_columns(Plan.title, Plan.start_time).where(
        plan_participants.c.user_id == select(User.id).where(User.username == current_user).scalar_subquery(),
        Plan.start_time > datetime.now(timezone.utc) - WINDOW,
    ).order_by(Plan.start_time))
    return [dict(row) for row in rows.mappings()]


@router.get("/{plan_id}/me/arrival-result", response_model=LocationCheckResponse,
            responses={202: {"description": "Awaiting settlement"}, 404: {"description": "Unavailable"}})
async def arrival_result(
    plan_id: int,
    response: Response,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """Read only the caller's stored outcome. A delayed worker still owns settlement."""
    member = plan_participants.c
    row = (await db.execute(
        select(Plan.status, member.checked_at, member.arrival_status, member.distance,
               member.prev_trust_level, member.new_trust_level)
        .select_from(plan_participants)
        .join(Plan, Plan.id == member.plan_id)
        .join(User, User.id == member.user_id)
        .where(member.plan_id == plan_id, User.username == current_user, User.is_active,
               accepted_member(), Plan.arrival_enabled, Plan.status.in_((*ACTIVE, "completed")),
               Plan.start_time <= datetime.now(timezone.utc), Plan.locations.any())
    )).one_or_none()
    privacy = {"Cache-Control": "private, no-store"}
    if row is not None:
        if (row.checked_at is not None and row.arrival_status in ("on_time", "late")
                and row.prev_trust_level is not None and row.new_trust_level is not None):
            response.headers.update(privacy)
            return stored_result(row)
        if row.status in ACTIVE and row.checked_at is None and row.arrival_status is None:
            return Response(status_code=202, headers=privacy)
    raise HTTPException(404, "Result unavailable", headers=privacy)


@router.post("/{plan_id}/arrival", response_model=LocationCheckResponse)
async def check_arrival(
    plan_id: int,
    location: LocationCheck | None = None,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    # A bodyless POST replays a result or settles an expired reminder without GPS.
    now = datetime.now(timezone.utc)
    user_id = await db.scalar(select(User.id).where(User.username == current_user))
    if user_id is None:
        raise HTTPException(404, "User not found")
    result = await finalize(db, plan_id, user_id, now, location)
    await db.commit()
    return result
