import secrets

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.db.session import get_db
from app.models import Location, Penalty, Plan, User
from app.schemas import Plan as PlanSchema, PlanCreate
from .participation import actor, new_code

router = APIRouter()


@router.post("/create", response_model=PlanSchema)
async def create_plan(plan: PlanCreate, user: User = Depends(actor), db: AsyncSession = Depends(get_db)):
    # Serialize retries for the same creator, including a lost first response.
    key = str(plan.request_id) if plan.request_id else None
    if key:
        await db.execute(select(User.id).where(User.id == user.id).with_for_update())
        previous = await db.scalar(select(Plan).where(
            Plan.host_id == user.id, Plan.request_id == key
        ).options(selectinload(Plan.participants), selectinload(Plan.locations), selectinload(Plan.penalties)))
        if previous:
            return previous

    created = Plan(host_id=user.id, request_id=key, title=plan.title, start_time=plan.start_time,
                   friends_only=plan.friends_only, share_code=new_code(), share_token=secrets.token_urlsafe(24), participants=[user],
                   locations=[Location(user_id=user.id, **plan.location.model_dump())],
                   penalties=[Penalty(user_id=user.id, content=plan.penalty.content)] if plan.penalty else [])
    db.add(created)
    await db.commit()
    return created
