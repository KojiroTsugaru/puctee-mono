from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.auth import get_current_username
from app.db.session import get_db
from app.models import Plan, User, plan_participants
from app.schemas import ArrivalReminder, LocationCheck, LocationCheckResponse
from app.services.arrival.arrival_service import WINDOW, eligible, finalize

router = APIRouter()


@router.get("/arrival-reminders", response_model=list[ArrivalReminder])
async def reminders(current_user: str = Depends(get_current_username), db: AsyncSession = Depends(get_db)):
    """Complete reminder snapshot, independent of the paginated plan list."""
    rows = await db.execute(eligible().add_columns(Plan.title, Plan.start_time).where(
        plan_participants.c.user_id == select(User.id).where(User.username == current_user).scalar_subquery(),
        Plan.start_time > datetime.now(timezone.utc) - WINDOW,
    ).order_by(Plan.start_time))
    return [dict(row) for row in rows.mappings()]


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
