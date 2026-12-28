"""Account-scoped reporting and blocking."""
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.auth import get_current_username, private_response
from app.db.db_users import get_current_user
from app.db.session import get_db
from app.models import (
    BlockedUser, ContentReport, FriendInvite, PenaltyApprovalRequest, Plan, User, blocked, user_friends,
)
from app.schemas import (
    BlockUserCreate, BlockedUserResponse, ContentReportCreate, ContentReportResponse, PublicUserResponse,
)
from app.services.penalty_review import complete_without_reviewers, lock_member_plans

router = APIRouter(dependencies=[Depends(private_response)])


@router.post("/reports", response_model=ContentReportResponse, status_code=status.HTTP_201_CREATED)
async def create_content_report(
    report_data: ContentReportCreate,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    # Concurrent sends from this reporter must observe the first commit before
    # checking for duplicates. NO KEY UPDATE permits unrelated FK references.
    reporter = await db.scalar(select(User).where(User.username == current_user).with_for_update(key_share=True))
    if not reporter:
        raise HTTPException(404, "User not found")

    kind = report_data.content_type
    target = report_data.content_id
    if kind == "plan":
        owner = await db.scalar(select(Plan.host_id).where(
            Plan.id == target, Plan.participants.contains(reporter)))
    elif kind == "penalty_request":
        proof = PenaltyApprovalRequest
        owner = await db.scalar(select(proof.penalty_user_id).join(Plan).where(
            proof.id == target, Plan.participants.contains(reporter),
            ~blocked(reporter.id, proof.penalty_user_id)))
    else:
        # Older builds only sent reported_user_id for profiles.
        if target is None:
            target = report_data.reported_user_id
        owner = await db.scalar(select(User.id).where(User.id == target))

    if owner is None:
        raise HTTPException(404, "Content unavailable")
    if owner == reporter.id:
        raise HTTPException(400, "Cannot report your own content")

    # Include legacy profile reports whose content_id was NULL.
    key = ContentReport.reported_user_id if kind == "user_profile" else ContentReport.content_id
    if await db.scalar(select(ContentReport.id).where(
            ContentReport.reporter_user_id == reporter.id,
            ContentReport.content_type == kind, key == target, ContentReport.status == "pending")):
        raise HTTPException(400, "You have already reported this content")

    report = ContentReport(reporter_user_id=reporter.id, reported_user_id=owner,
                           content_type=kind, content_id=target, reason=report_data.reason,
                           description=report_data.description, status="pending")
    db.add(report)
    await db.commit()
    await db.refresh(report)
    return report


@router.get("/reports/my-reports", response_model=list[ContentReportResponse])
async def get_my_reports(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    return (await db.scalars(select(ContentReport)
            .where(ContentReport.reporter_user_id == user.id)
            .order_by(ContentReport.created_at.desc(), ContentReport.id.desc()))).all()


async def lock_peers(db: AsyncSession, user_id: int, peer_id: int) -> list[int]:
    # Acquire in the same order for a simultaneous decision, block or unblock.
    plan_ids = await lock_member_plans(db, user_id, peer_id)
    ids = await db.scalars(select(User.id).where(User.id.in_([user_id, peer_id]))
                           .order_by(User.id).with_for_update())
    if len(ids.all()) != 2:
        raise HTTPException(404, "User unavailable")
    return plan_ids


@router.post("/block", response_model=BlockedUserResponse, status_code=status.HTTP_201_CREATED)
async def block_user(
    block_data: BlockUserCreate,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db),
):
    user = await get_current_user(current_user, db)
    peer = block_data.blocked_user_id
    if peer == user.id:
        raise HTTPException(400, "Cannot block yourself")

    ids = [user.id, peer]
    plan_ids = await lock_peers(db, *ids)
    if await db.scalar(select(BlockedUser.id).where(
            BlockedUser.blocker_user_id == user.id, BlockedUser.blocked_user_id == peer)):
        raise HTTPException(400, "User is already blocked")

    entry = BlockedUser(blocker_user_id=user.id, blocked_user_id=peer, reason=block_data.reason)
    await db.execute(delete(FriendInvite).where(FriendInvite.sender_id.in_(ids),
                     FriendInvite.receiver_id.in_(ids), FriendInvite.status == "pending"))
    await db.execute(delete(user_friends).where(user_friends.c.user_id.in_(ids), user_friends.c.friend_id.in_(ids)))
    db.add(entry)
    await db.flush()
    await complete_without_reviewers(db, plan_ids, authors=ids)
    await db.commit()
    await db.refresh(entry)
    return entry


@router.delete("/block/{blocked_user_id}", status_code=status.HTTP_204_NO_CONTENT)
async def unblock_user(
    blocked_user_id: int,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    await lock_peers(db, user.id, blocked_user_id)
    result = await db.execute(delete(BlockedUser).where(
        BlockedUser.blocker_user_id == user.id, BlockedUser.blocked_user_id == blocked_user_id))
    if not result.rowcount:
        raise HTTPException(404, "Block entry not found")
    # Unblocking does not reopen closed requests or restore old friendships.
    await db.commit()


@router.get("/blocked-users", response_model=list[PublicUserResponse])
async def get_blocked_users(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    return (await db.scalars(select(User)
            .join(BlockedUser, BlockedUser.blocked_user_id == User.id)
            .where(BlockedUser.blocker_user_id == user.id)
            .order_by(BlockedUser.created_at.desc(), BlockedUser.id.desc()))).all()


@router.get("/is-blocked/{user_id}")
async def check_if_blocked(
    user_id: int,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    mine = select(BlockedUser.id).where(
        BlockedUser.blocker_user_id == user.id, BlockedUser.blocked_user_id == user_id).exists()
    row = (await db.execute(select(mine, blocked(user.id, user_id)).where(User.id == user_id))).first()
    if row is None:
        raise HTTPException(404, "User unavailable")
    return {"user_id": user_id, "is_blocked": row[0], "interaction_allowed": not row[1] and user_id != user.id}
