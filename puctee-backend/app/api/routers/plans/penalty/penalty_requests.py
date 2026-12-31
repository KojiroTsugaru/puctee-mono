# Penalty approval request endpoints
import logging
from typing import List
from fastapi import APIRouter, Depends, Header, HTTPException, Response, UploadFile, status
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import select, update
from app.core.auth import get_current_username
from app.db.session import get_db
from app.models import blocked, User, Plan, plan_participants, PenaltyApprovalRequest, Penalty
from app.schemas import (
    PenaltyApprovalRequestCreate,
    PenaltyApprovalRequestResponse,
    PenaltyApprovalStatus
)
from app.services.penalty_review import complete_without_reviewers, reviewer_ids
from app.services.push_notification import send_penalty_approval_request_notification
from app.services import proof_photos
from app.core.storage import compress_image, upload_proof_image, read_proof_image
from io import BytesIO
from app.core.content_filter import filter_user_input
from datetime import datetime, timezone
import base64

logger = logging.getLogger(__name__)
router = APIRouter()

@router.post("/{plan_id}/penalty-approval-request", response_model=PenaltyApprovalRequestResponse)
@router.post("/{plan_id}/penalty-approval-request-solo", response_model=PenaltyApprovalRequestResponse)
async def send_penalty_approval_request(
    plan_id: int,
    request_data: PenaltyApprovalRequestCreate,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    """The server chooses automatic or peer review for both client routes."""
    author = await db.scalar(select(User).where(User.username == current_user))
    if not author:
        raise HTTPException(404, "User not found")
    member = plan_participants.c
    key = (member.plan_id == plan_id, member.user_id == author.id)

    async def validate(lock):
        query = select(Plan.id).where(Plan.id == plan_id)
        if not await db.scalar(query.with_for_update() if lock else query):
            raise HTTPException(404, "Plan not found")
        participant = (await db.execute(select(member.penalty_status).where(*key))).first()
        if not participant:
            raise HTTPException(403, "Only plan participants can request penalty approval")
        if participant.penalty_status != "required":
            raise HTTPException(400, "Penalty is not required")

    comment = request_data.comment
    if comment:
        valid, comment, error = filter_user_input(comment, max_length=500)
        if not valid:
            raise HTTPException(400, error)

    if request_data.proof_image_data is not None:
        await validate(lock=False)
        try:
            raw = base64.b64decode(request_data.proof_image_data, validate=True)
        except ValueError:
            raise HTTPException(400, "Invalid proof image") from None
        image = await compress_image(UploadFile(file=BytesIO(raw)))
        photo_key = await proof_photos.reserve(db)

    await validate(lock=True)
    proof = PenaltyApprovalRequest
    if await db.scalar(select(proof.id).where(
            proof.plan_id == plan_id, proof.penalty_user_id == author.id, proof.status == "pending")):
        raise HTTPException(400, "There is already a pending approval request for this user")

    request = proof(plan_id=plan_id, penalty_user_id=author.id, comment=comment,
                    penalty_id=await db.scalar(select(Penalty.id).where(Penalty.plan_id == plan_id)
                                               .order_by(Penalty.id)), status="pending")
    db.add(request)
    await db.flush()
    if request_data.proof_image_data is not None:
        try:
            await upload_proof_image(image_data=image, key=photo_key)
            request.proof_key = photo_key
        except HTTPException:
            await db.rollback()
            raise
        except ValueError:
            await db.rollback()
            raise HTTPException(400, "Invalid proof image") from None
        except Exception:
            await db.rollback()
            raise HTTPException(503, "Could not upload proof. Please retry.") from None

    await db.execute(update(plan_participants).where(*key)
                     .values(penalty_status="pendingApproval", penalty_completed_at=None))
    await db.flush()
    await complete_without_reviewers(db, [plan_id], authors=[author.id])
    await db.commit()
    if request.status == "pending":
        # Let any queued block or decision finish before selecting recipients.
        # Release the database lock before waiting for notification delivery.
        await db.scalar(select(Plan.id).where(Plan.id == plan_id).with_for_update(read=True))
        await db.commit()
    request = await db.scalar(select(proof).where(proof.id == request.id)
                              .execution_options(populate_existing=True))
    if request is None:
        raise HTTPException(404, "Request unavailable")
    if request.status == "pending":
        recipients = reviewer_ids(plan_id, author.id)
        ids = await db.scalars(select(User.id).where(
            User.id.in_(recipients), User.push_token.is_not(None)).order_by(User.id))
        for recipient_id in ids:
            # A block or a decision may arrive while delivering an earlier push.
            token = await db.scalar(select(User.push_token).where(
                User.id == recipient_id, User.id.in_(recipients),
                select(proof.id).where(proof.id == request.id, proof.status == "pending").exists()))
            if token:
                try:
                    await send_penalty_approval_request_notification(
                        device_token=token,
                        recipient_id=recipient_id,
                        request_id=request.id,
                    )
                except Exception:
                    # The proof is durable. Delivery failure must not turn into a resubmission.
                    logger.warning("Could not deliver a penalty review notification")
    return request


async def decide(db, plan_id, request_id, username, approve, photo_version=None):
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
    if not reviewer or not await db.scalar(reviewer_ids(plan_id, author).where(members.user_id == reviewer)):
        raise HTTPException(403, "Only another participant can review this request")
    if request.status != "pending":
        raise HTTPException(400, "Request already reviewed")

    if request.legacy_proof_url or (request.proof_key and photo_version != "1"):
        raise HTTPException(409, "Private photo review requires an updated client and migrated photo")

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
    if approve:
        proof_photos.approve(request, timestamp)
    else:
        proof_photos.retire(db, request)
    await db.commit()
    refreshed = await db.scalar(select(PenaltyApprovalRequest).where(
        PenaltyApprovalRequest.id == request_id).execution_options(populate_existing=True))
    if refreshed is None:
        raise HTTPException(404, "Request unavailable")
    return refreshed


@router.post("/{plan_id}/penalty-approval/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def approve_penalty(plan_id: int, request_id: int, current_user: str = Depends(get_current_username),
                          db: AsyncSession = Depends(get_db), x_proof_version: str | None = Header(None)):
    return await decide(db, plan_id, request_id, current_user, True, x_proof_version)


@router.post("/{plan_id}/penalty-decline/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def decline_penalty(plan_id: int, request_id: int, current_user: str = Depends(get_current_username),
                          db: AsyncSession = Depends(get_db), x_proof_version: str | None = Header(None)):
    return await decide(db, plan_id, request_id, current_user, False, x_proof_version)


async def member_id(db, plan_id, username):
    viewer = await db.scalar(select(User.id).where(User.username == username, User.is_active))
    if not viewer or not await db.scalar(select(Plan.id).where(Plan.id == plan_id)):
        raise HTTPException(404, "Plan unavailable")
    member = plan_participants.c
    if not await db.scalar(select(member.user_id).where(member.user_id == viewer, member.plan_id == plan_id)):
        raise HTTPException(403, "Only plan participants can view penalty approval requests")
    return viewer


@router.get("/{plan_id}/penalty-approval-requests", response_model=List[PenaltyApprovalRequestResponse])
async def get_penalty_approval_requests(
    plan_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    viewer = await member_id(db, plan_id, current_user)
    proof = PenaltyApprovalRequest
    return (await db.scalars(select(proof).where(
        proof.plan_id == plan_id, ~blocked(viewer, proof.penalty_user_id)
    ).order_by(proof.created_at.desc(), proof.id.desc()))).all()


async def read_request(db, plan_id, request_id, username):
    viewer = await member_id(db, plan_id, username)
    proof = PenaltyApprovalRequest
    request = await db.scalar(select(proof).where(proof.id == request_id, proof.plan_id == plan_id))
    if not request:
        raise HTTPException(404, "Request not found")
    if await db.scalar(select(blocked(viewer, request.penalty_user_id))):
        raise HTTPException(403, "Review unavailable")
    return request


@router.get("/{plan_id}/penalty-approval-requests/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def get_penalty_approval_request(
    plan_id: int,
    request_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    return await read_request(db, plan_id, request_id, current_user)


@router.get("/penalty-approval-requests/{request_id}", response_model=PenaltyApprovalRequestResponse)
async def get_penalty_approval_request_by_id(
    request_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    plan_id = await db.scalar(select(PenaltyApprovalRequest.plan_id).where(PenaltyApprovalRequest.id == request_id))
    if plan_id is None:
        raise HTTPException(404, "Request not found")
    return await read_request(db, plan_id, request_id, current_user)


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


@router.get("/penalty-approval-requests/{request_id}/image")
async def proof_image(request_id: int, current_user: str = Depends(get_current_username),
                      db: AsyncSession = Depends(get_db)):
    async def authorized_key():
        try:
            proof = await get_penalty_approval_request_by_id(request_id, current_user, db)
        except HTTPException as exc:
            if exc.status_code not in (403, 404):
                raise
            raise HTTPException(404, "Photo unavailable") from None
        if not proof_photos.accessible(proof):
            raise HTTPException(404, "Photo unavailable")
        return proof.proof_key

    key = await authorized_key()
    await db.rollback()
    data = await read_proof_image(key)
    # Revalidate after storage I/O in case of deletion, block or expiry.
    if await authorized_key() != key:
        raise HTTPException(404, "Photo unavailable")
    return Response(data, media_type="image/jpeg", headers={"Cache-Control": "private, no-store"})
