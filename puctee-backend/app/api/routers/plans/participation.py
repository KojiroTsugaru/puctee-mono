"""Invitation preview grants no membership. Join checks the same rules under a plan lock."""
import secrets
from datetime import datetime, timezone
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Response
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.auth import get_current_username
from app.db.session import get_db
from app.services.penalty_review import complete_without_reviewers
from app.models import Location, Penalty, Plan, PlanInvite, User, blocked, plan_participants, plan_removals, user_friends

def private_response(response: Response):
    response.headers["Cache-Control"] = "private, no-store"


router = APIRouter(dependencies=[Depends(private_response)])


class Code(BaseModel):
    model_config = ConfigDict(extra="forbid")
    code: str = Field(pattern=r"^[A-Z2-7]{16}$")


class Link(BaseModel):
    model_config = ConfigDict(extra="forbid")
    token: str = Field(pattern=r"^[A-Za-z0-9_-]{32}$")


class Settings(BaseModel):
    model_config = ConfigDict(extra="forbid")
    friends_only: bool | None = None
    action: Literal["regenerate", "revoke"] | None = None


def now():
    return datetime.now(timezone.utc)


def require_upcoming(plan):
    start = plan.start_time
    if plan.status != "upcoming" or now() >= start:
        raise HTTPException(410, "This plan is no longer open")


async def actor(current_user: str = Depends(get_current_username), db: AsyncSession = Depends(get_db)):
    user = await db.scalar(select(User).where(User.username == current_user, User.is_active))
    if not user:
        raise HTTPException(401, "Sign in again")
    return user


async def locked(db, plan_id):
    plan = await db.scalar(select(Plan).where(Plan.id == plan_id).with_for_update())
    if not plan:
        raise HTTPException(404, "Plan not found")
    return plan


def host_only(plan, user):
    if plan.host_id != user.id:
        raise HTTPException(403, "Only the host can manage this plan")


def credentials(plan):
    return dict(friends_only=plan.friends_only, code=plan.share_code, token=plan.share_token)


@router.get("/{plan_id}/share")
async def share(plan_id: int, user=Depends(actor), db: AsyncSession = Depends(get_db)):
    plan = await locked(db, plan_id)
    host_only(plan, user)
    require_upcoming(plan)
    return credentials(plan)


@router.put("/{plan_id}/share")
async def configure(plan_id: int, settings: Settings, user=Depends(actor), db: AsyncSession = Depends(get_db)):
    plan = await locked(db, plan_id)
    host_only(plan, user)
    require_upcoming(plan)
    if settings.friends_only is not None:
        plan.friends_only = settings.friends_only
    if settings.action == "regenerate":
        plan.share_code = new_code()
        plan.share_token = secrets.token_urlsafe(24)
        await db.execute(delete(plan_removals).where(plan_removals.c.plan_id == plan_id))
    elif settings.action == "revoke":
        plan.share_code = plan.share_token = None
    result = credentials(plan)
    await db.commit()
    return result


def new_code():
    return "".join(secrets.choice("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567") for _ in range(16))


async def authorize(db, user, credential, plan_id=None):
    match = (Plan.share_code == credential.code if isinstance(credential, Code)
             else Plan.share_token == credential.token)
    query = select(Plan).where(match)
    if plan_id is not None:
        query = query.where(Plan.id == plan_id).with_for_update()
    plan = await db.scalar(query)
    if not plan or plan.host_id is None:
        raise HTTPException(404, "Invalid invitation")
    require_upcoming(plan)
    if await db.scalar(select(blocked(user.id, plan.host_id))):
        raise HTTPException(403, "Invitation unavailable")
    if await db.scalar(select(plan_removals.c.user_id).where(
            plan_removals.c.plan_id == plan.id, plan_removals.c.user_id == user.id)):
        raise HTTPException(403, "Invitation unavailable")
    if plan.friends_only and user.id != plan.host_id and not await db.scalar(
        select(user_friends.c.friend_id).where(user_friends.c.user_id == plan.host_id,
                                               user_friends.c.friend_id == user.id)
    ):
        raise HTTPException(403, "Only friends of the host can join")
    return plan


@router.post("/preview")
async def preview(credential: Code | Link, user=Depends(actor), db: AsyncSession = Depends(get_db)):
    plan = await authorize(db, user, credential)
    return dict(id=plan.id, title=plan.title, start_time=plan.start_time,
                host=await db.scalar(select(User.display_name).where(User.id == plan.host_id)),
                place=await db.scalar(select(Location.name).where(Location.plan_id == plan.id)),
                penalty=await db.scalar(select(Penalty.content).where(Penalty.plan_id == plan.id)))


@router.post("/{plan_id}/join")
async def join_plan(plan_id: int, credential: Code | Link, user=Depends(actor), db: AsyncSession = Depends(get_db)):
    plan = await authorize(db, user, credential, plan_id)
    # A historical declined invitation must not suppress the new member's reminder.
    await db.execute(delete(PlanInvite).where(PlanInvite.plan_id == plan.id, PlanInvite.user_id == user.id))
    if not await db.scalar(select(plan_participants.c.user_id).where(
            plan_participants.c.plan_id == plan.id, plan_participants.c.user_id == user.id)):
        await db.execute(plan_participants.insert().values(plan_id=plan.id, user_id=user.id))
    await db.commit()
    return {"id": plan_id}


async def depart(db, plan, member_id, removed):
    require_upcoming(plan)
    if member_id == plan.host_id:
        raise HTTPException(409, "The host cannot leave")
    result = await db.execute(delete(plan_participants).where(
        plan_participants.c.plan_id == plan.id, plan_participants.c.user_id == member_id,
        plan_participants.c.checked_at.is_(None)))
    if not result.rowcount:
        raise HTTPException(404, "Participant unavailable")
    await complete_without_reviewers(db, [plan.id])
    if removed:
        await db.execute(plan_removals.insert().values(plan_id=plan.id, user_id=member_id))
    await db.commit()


@router.delete("/{plan_id}/leave", status_code=204)
async def leave_plan(plan_id: int, user=Depends(actor), db: AsyncSession = Depends(get_db)):
    await depart(db, await locked(db, plan_id), user.id, False)


@router.delete("/{plan_id}/members/{member_id}", status_code=204)
async def remove(plan_id: int, member_id: int, user=Depends(actor), db: AsyncSession = Depends(get_db)):
    plan = await locked(db, plan_id)
    host_only(plan, user)
    await depart(db, plan, member_id, True)
