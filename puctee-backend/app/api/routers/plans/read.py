from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import select
from sqlalchemy.orm import selectinload
from typing import List
from app.core.auth import get_current_username
from app.db.session import get_db
from app.models import User, Plan, plan_participants, PenaltyApprovalRequest
from app.schemas import Plan as PlanSchema, PlanListRequest, PlanListItem
from app.services.penalty_review import eligible_reviewer
from fastapi import status as http_status

router = APIRouter()

@router.post("/list", response_model=List[PlanListItem])
async def read_plans(
    params: PlanListRequest,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    viewer = await db.scalar(select(User.id).where(User.username == current_user))
    if viewer is None:
        raise HTTPException(404, "User not found")

    # A single membership per viewer and plan keeps the page boundary independent
    # of the number of proof requests. Read the viewer's own obligation here.
    member = plan_participants.c
    rows = (await db.execute(
        select(Plan, member.penalty_status)
        .join(plan_participants, member.plan_id == Plan.id)
        .options(selectinload(Plan.participants), selectinload(Plan.locations), selectinload(Plan.penalties))
        .where(member.user_id == viewer, Plan.locations.any(), Plan.status.in_(params.plan_status))
        .order_by(Plan.start_time.desc(), Plan.id.desc())
        .offset(params.skip)
        .limit(params.limit)
    )).all()
    if not rows:
        return []

    reviews = {plan.id: [] for plan, _ in rows}
    request = PenaltyApprovalRequest
    pending = await db.execute(
        select(request.plan_id, request.id)
        .join(plan_participants, eligible_reviewer(request.plan_id, request.penalty_user_id))
        .where(request.plan_id.in_(reviews.keys()), request.status == "pending", member.user_id == viewer)
        .order_by(request.id)
    )
    for plan_id, request_id in pending:
        reviews[plan_id].append(request_id)

    return [
        PlanListItem(**{field: getattr(plan, field) for field in PlanSchema.model_fields},
                     arrival_enabled=plan.arrival_enabled, viewer_penalty_status=obligation or "none",
                     pending_review_ids=reviews[plan.id])
        for plan, obligation in rows
    ]


@router.get("/{plan_id}", response_model=PlanSchema)
async def read_plan(
    plan_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    # Get current user
    result = await db.execute(
        select(User).where(User.username == current_user)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=http_status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )

    # Get plan
    result = await db.execute(
        select(Plan).options(
            selectinload(Plan.participants), selectinload(Plan.locations),
            selectinload(Plan.penalties)
        ).where(
            Plan.id == plan_id,
            Plan.locations.any(), Plan.participants.contains(user)
        )
    )
    plan = result.scalar_one_or_none()
    if not plan:
        raise HTTPException(
            status_code=http_status.HTTP_404_NOT_FOUND,
            detail="Plan not found"
        )
    return plan
