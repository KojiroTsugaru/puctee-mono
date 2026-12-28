# Penalty approval request endpoints
from typing import List
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload
from sqlalchemy import select, update
from app.core.auth import get_current_username
from app.db.session import get_db
from app.models import blocked, User, Plan, plan_participants, PenaltyApprovalRequest, Penalty
from app.schemas import (
    PenaltyApprovalRequestCreate,
    PenaltyApprovalRequestResponse,
    PenaltyApprovalStatus
)
from app.services.push_notification import send_penalty_approval_request_notification
from app.core.storage import compress_image, upload_proof_image
from fastapi import UploadFile
from io import BytesIO
from app.core.content_filter import filter_user_input
from datetime import datetime, timezone
import base64

router = APIRouter()

@router.post("/{plan_id}/penalty-approval-request", response_model=PenaltyApprovalRequestResponse)
@router.post("/{plan_id}/penalty-approval-request-solo", response_model=PenaltyApprovalRequestResponse)
async def send_penalty_approval_request(
    plan_id: int,
    request_data: PenaltyApprovalRequestCreate,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """Send penalty approval request and auto-approve if plan has only 1 participant"""
    # Get current user (requesting approval)
    result = await db.execute(
        select(User).where(User.username == current_user)
    )
    requesting_user = result.scalar_one_or_none()
    if not requesting_user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    
    # Verify the plan exists and user is a participant
    result = await db.execute(
        select(Plan)
        .options(selectinload(Plan.participants))
        .where(Plan.id == plan_id).with_for_update()
    )
    plan = result.scalar_one_or_none()
    if not plan:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Plan not found"
        )
    
    # Check if requesting user is a participant
    if requesting_user not in plan.participants:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only plan participants can request penalty approval"
        )
    
    # Check if requesting user has penalty_status 'required'
    result = await db.execute(
        select(plan_participants).where(
            plan_participants.c.plan_id == plan_id,
            plan_participants.c.user_id == requesting_user.id
        )
    )
    requesting_participant = result.first()
    if not requesting_participant or requesting_participant.penalty_status != 'required':
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Can only request approval for penalties with 'required' status"
        )
    
    # Check if there's already a pending approval request
    result = await db.execute(
        select(PenaltyApprovalRequest).where(
            PenaltyApprovalRequest.plan_id == plan_id,
            PenaltyApprovalRequest.penalty_user_id == requesting_user.id,
            PenaltyApprovalRequest.status == 'pending'
        )
    )
    existing_request = result.scalar_one_or_none()
    if existing_request:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="There is already a pending approval request for this user"
        )
    
    comment = request_data.comment
    if comment:
        valid, comment, error = filter_user_input(comment, max_length=500)
        if not valid:
            raise HTTPException(400, error)

    # Check number of participants
    participant_count = len(plan.participants)
    
    # Create penalty approval request
    approval_request = PenaltyApprovalRequest(
        plan_id=plan_id,
        penalty_user_id=requesting_user.id,
        comment=comment,
        penalty_id=await db.scalar(select(Penalty.id).where(Penalty.plan_id == plan_id).order_by(Penalty.id)),
        proof_image_url=None  # Set after the image is uploaded, if provided
    )
    
    # If only 1 participant, auto-approve immediately
    if participant_count == 1:
        approval_request.status = 'approved'
        approval_request.approver_user_id = requesting_user.id  # Self-approved
        approval_request.approved_at = datetime.now(timezone.utc)
        
        # Update penalty status to 'completed' immediately
        penalty_status = 'completed'
        penalty_completed_at = approval_request.approved_at
        
        print(f"Auto-approving penalty for single participant {requesting_user.username} in plan {plan.id}")
    else:
        # Multiple participants - keep as pending and update to pendingApproval
        penalty_status = 'pendingApproval'
        penalty_completed_at = None
        
        print(f"Penalty approval requested by {requesting_user.username} for plan {plan.id} with {participant_count} participants")
    
    # Update penalty status
    stmt = (
        update(plan_participants)
        .where(
            plan_participants.c.plan_id == plan_id,
            plan_participants.c.user_id == requesting_user.id
        )
        .values(
            penalty_status=penalty_status,
            penalty_completed_at=penalty_completed_at
        )
    )
    await db.execute(stmt)
    
    db.add(approval_request)
    await db.flush()
    if request_data.proof_image_data is not None:
        try:
            raw = base64.b64decode(request_data.proof_image_data, validate=True)
            image = await compress_image(UploadFile(file=BytesIO(raw)))
            approval_request.proof_image_url = await upload_proof_image(
                image_data=image, user_id=requesting_user.id, request_id=approval_request.id)
        except HTTPException:
            await db.rollback()
            raise
        except ValueError:
            await db.rollback()
            raise HTTPException(400, "Invalid proof image") from None
        except Exception:
            await db.rollback()
            raise HTTPException(503, "Could not upload proof. Please retry.") from None
    await db.commit()
    await db.refresh(approval_request)

    # Send notifications only if multiple participants and not auto-approved
    if participant_count > 1:
        # Get all participants except the requesting user
        other_participants = [p for p in plan.participants if p.id != requesting_user.id]
        
        # Send push notifications to all other participants
        notification_count = 0
        
        for participant in other_participants:
            if participant.push_token and not await db.scalar(select(blocked(participant.id, requesting_user.id))):
                try:
                    success = await send_penalty_approval_request_notification(
                        device_token=participant.push_token,
                        recipient_id=participant.id,
                        requesting_user_name=requesting_user.display_name,
                        request_id=approval_request.id,
                        plan_title=plan.title
                    )
                    if success:
                        notification_count += 1
                        print(f"Penalty approval notification sent to {participant.username}")
                    else:
                        print(f"Failed to send notification to {participant.username}")
                except Exception as e:
                    print(f"Failed to send notification to {participant.username}: {str(e)}")
    
    return approval_request

async def decide(db, plan_id, request_id, username, approve):
    # All membership mutations and request transitions take the same lock.
    # The losing reviewer reads the winner's committed status before writing.
    plan = await db.scalar(select(Plan).where(Plan.id == plan_id).with_for_update())
    if not plan:
        raise HTTPException(404, "Plan not found")
    request = await db.scalar(select(PenaltyApprovalRequest).where(
        PenaltyApprovalRequest.id == request_id, PenaltyApprovalRequest.plan_id == plan_id))
    if not request:
        raise HTTPException(404, "Request not found")
    reviewer = await db.scalar(select(User.id).where(User.username == username))
    members = plan_participants.c
    author = request.penalty_user_id
    if (not reviewer or reviewer == author or await db.scalar(select(blocked(reviewer, author)))
            or not await db.scalar(select(members.user_id).where(
                members.plan_id == plan_id, members.user_id == reviewer))):
        raise HTTPException(403, "Only another participant can review this request")
    if request.status != "pending":
        raise HTTPException(400, "Request already reviewed")

    timestamp = datetime.now(timezone.utc)
    changed = await db.execute(update(plan_participants).where(
        members.plan_id == plan_id, members.user_id == author, members.penalty_status == "pendingApproval"
    ).values(penalty_status="completed" if approve else "required",
             penalty_completed_at=timestamp if approve else None))
    if changed.rowcount != 1:
        raise HTTPException(409, "Penalty no longer pending")
    request.status = "approved" if approve else "declined"
    request.approver_user_id = reviewer
    request.updated_at = timestamp
    request.approved_at = timestamp if approve else None
    await db.commit()
    await db.refresh(request)
    return request


@router.post("/{plan_id}/penalty-approval/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def approve_penalty(plan_id: int, request_id: int, current_user: str = Depends(get_current_username),
                          db: AsyncSession = Depends(get_db)):
    return await decide(db, plan_id, request_id, current_user, True)


@router.post("/{plan_id}/penalty-decline/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def decline_penalty(plan_id: int, request_id: int, current_user: str = Depends(get_current_username),
                          db: AsyncSession = Depends(get_db)):
    return await decide(db, plan_id, request_id, current_user, False)


@router.get("/{plan_id}/penalty-approval-requests", response_model=List[PenaltyApprovalRequestResponse])
async def get_penalty_approval_requests(
    plan_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """
    Get all penalty approval requests for a specific plan
    
    Args:
        plan_id: Plan ID
        current_user: Current authenticated user
        db: Database session
    
    Returns:
        List of penalty approval requests
    """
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
    
    # Verify the plan exists and user is a participant
    result = await db.execute(
        select(Plan)
        .options(selectinload(Plan.participants))
        .where(Plan.id == plan_id)
    )
    plan = result.scalar_one_or_none()
    if not plan:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Plan not found"
        )
    
    # Check if user is a participant
    if user not in plan.participants:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only plan participants can view penalty approval requests"
        )
    
    # Get all penalty approval requests for this plan
    result = await db.execute(
        select(PenaltyApprovalRequest)
        .where(PenaltyApprovalRequest.plan_id == plan_id, ~blocked(user.id, PenaltyApprovalRequest.penalty_user_id))
        .order_by(PenaltyApprovalRequest.created_at.desc())
    )
    approval_requests = result.scalars().all()
    
    return approval_requests

@router.get("/{plan_id}/penalty-approval-requests/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def get_penalty_approval_request(
    plan_id: int,
    request_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """
    Get a specific penalty approval request
    
    Args:
        plan_id: Plan ID
        request_id: Approval request ID
        current_user: Current authenticated user
        db: Database session
    
    Returns:
        Penalty approval request details
    """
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
    
    # Verify the plan exists and user is a participant
    result = await db.execute(
        select(Plan)
        .options(selectinload(Plan.participants))
        .where(Plan.id == plan_id)
    )
    plan = result.scalar_one_or_none()
    if not plan:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Plan not found"
        )
    
    # Check if user is a participant
    if user not in plan.participants:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only plan participants can view penalty approval requests"
        )
    
    # Get the specific approval request
    result = await db.execute(
        select(PenaltyApprovalRequest).where(
            PenaltyApprovalRequest.id == request_id,
            PenaltyApprovalRequest.plan_id == plan_id
        )
    )
    approval_request = result.scalar_one_or_none()
    if not approval_request:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Penalty approval request not found"
        )
    
    if await db.scalar(select(blocked(user.id, approval_request.penalty_user_id))):
        raise HTTPException(403, "Review unavailable")
    return approval_request

@router.get("/penalty-approval-requests/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def get_penalty_approval_request_by_id(
    request_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """
    Get a specific penalty approval request by ID only
    
    Args:
        request_id: Approval request ID
        current_user: Current authenticated user
        db: Database session
    
    Returns:
        Penalty approval request details
    """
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
    
    # Get the specific approval request with penalty information
    result = await db.execute(
        select(PenaltyApprovalRequest)
        .options(selectinload(PenaltyApprovalRequest.penalty))
        .where(PenaltyApprovalRequest.id == request_id)
    )
    approval_request = result.scalar_one_or_none()
    if not approval_request:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Penalty approval request not found"
        )
    
    # Verify the plan exists and user is a participant
    result = await db.execute(
        select(Plan)
        .options(selectinload(Plan.participants))
        .where(Plan.id == approval_request.plan_id)
    )
    plan = result.scalar_one_or_none()
    if not plan:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Plan not found"
        )
    
    # Check if user is a participant
    if user not in plan.participants:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only plan participants can view penalty approval requests"
        )
    
    if await db.scalar(select(blocked(user.id, approval_request.penalty_user_id))):
        raise HTTPException(403, "Review unavailable")
    # Create response with penalty_name
    response_data = {
        "id": approval_request.id,
        "plan_id": approval_request.plan_id,
        "penalty_user_id": approval_request.penalty_user_id,
        "penalty_name": approval_request.penalty.content if approval_request.penalty else None,
        "comment": approval_request.comment,
        "proof_image_url": approval_request.proof_image_url,
        "status": approval_request.status,
        "approver_user_id": approval_request.approver_user_id,
        "approved_at": approval_request.approved_at,
        "created_at": approval_request.created_at,
        "updated_at": approval_request.updated_at,
    }
    
    return PenaltyApprovalRequestResponse(**response_data)

@router.get("/{plan_id}/penalty-approval-status/{penalty_user_id}", response_model=PenaltyApprovalStatus)
async def get_penalty_approval_status(
    plan_id: int,
    penalty_user_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """
    Get penalty approval status for a specific user in a plan
    
    Args:
        plan_id: Plan ID
        penalty_user_id: User ID who has the penalty
        current_user: Current authenticated user
        db: Database session
    
    Returns:
        Penalty approval status information
    """
    # Verify the plan exists
    result = await db.execute(
        select(Plan).where(Plan.id == plan_id, Plan.participants.any(User.username == current_user))
    )
    plan = result.scalar_one_or_none()
    if not plan:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Plan not found"
        )
    
    viewer = await db.scalar(select(User.id).where(User.username == current_user))
    if await db.scalar(select(blocked(viewer, penalty_user_id))):
        raise HTTPException(403, "Review unavailable")
    # Check if approval exists
    result = await db.execute(
        select(PenaltyApprovalRequest).where(
            PenaltyApprovalRequest.plan_id == plan_id,
            PenaltyApprovalRequest.penalty_user_id == penalty_user_id,
            PenaltyApprovalRequest.status == 'approved'
        )
    )
    approval = result.scalar_one_or_none()
    
    if approval:
        return PenaltyApprovalStatus(
            plan_id=plan_id,
            penalty_user_id=penalty_user_id,
            has_approval=True,
            approver_user_id=approval.approver_user_id,
            approved_at=approval.approved_at
        )
    else:
        return PenaltyApprovalStatus(
            plan_id=plan_id,
            penalty_user_id=penalty_user_id,
            has_approval=False
        )
