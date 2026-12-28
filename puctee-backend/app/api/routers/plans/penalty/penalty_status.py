# Penalty status management endpoints
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import select
from app.core.auth import get_current_username
from app.db.session import get_db
from app.models import User, Plan, plan_participants
from app.schemas import PenaltyStatusResponse

router = APIRouter()

@router.get("/{plan_id}/me/penalty-status", response_model=PenaltyStatusResponse)
async def get_my_penalty_status(
    plan_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """Get the current user's penalty status for a specific plan"""
    # Get current user
    result = await db.execute(
        select(User).where(User.username == current_user)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    
    # Verify the plan exists
    result = await db.execute(
        select(Plan).where(Plan.id == plan_id)
    )
    plan = result.scalar_one_or_none()
    if not plan:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Plan not found"
        )
    
    # Get user's penalty status from plan_participants table
    result = await db.execute(
        select(plan_participants).where(
            plan_participants.c.plan_id == plan_id,
            plan_participants.c.user_id == user.id
        )
    )
    participant = result.first()
    if not participant:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User is not a participant in this plan"
        )
    
    return PenaltyStatusResponse(
        plan_id=plan_id,
        user_id=user.id,
        penalty_status=participant.penalty_status,
        penalty_completed_at=participant.penalty_completed_at
    )
