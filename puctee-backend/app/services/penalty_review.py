"""Eligibility shared by list actions, review decisions and notifications."""
from datetime import datetime, timezone

from sqlalchemy import and_, delete, select, update

from app.services import proof_photos
from app.models import PenaltyApprovalRequest, Plan, blocked, plan_participants


def eligible_reviewer(plan_id, author_id):
    """Predicate on a membership row. Accepts values or request columns for batch queries."""
    member = plan_participants.c
    return and_(member.plan_id == plan_id, member.user_id != author_id,
                ~blocked(member.user_id, author_id))


def reviewer_ids(plan_id, author_id):
    return select(plan_participants.c.user_id).where(eligible_reviewer(plan_id, author_id))


async def lock_member_plans(db, user_id: int, other_id: int | None = None) -> list[int]:
    """Lock plans before user rows, in the same order for both sides of a block.

    Include plans without a pending request. A simultaneous submission may
    create one while we're waiting, so inspect the proofs only after locking.
    """
    member = plan_participants.c

    def joined(uid):
        return Plan.id.in_(select(member.plan_id).where(member.user_id == uid))

    scope = joined(user_id) & joined(other_id) if other_id is not None else (joined(user_id) | (Plan.host_id == user_id))
    return list(await db.scalars(select(Plan.id).where(scope).order_by(Plan.id).with_for_update()))


async def retire_meetups(db, plans, departing_user=None):
    """Caller holds plan locks. Preserve trust and retire proof before deleting its parents."""
    proof = PenaltyApprovalRequest
    removed = proof.plan_id.in_([plan.id for plan in plans])
    if departing_user is not None:
        removed = removed | (proof.penalty_user_id == departing_user)
    for request in await db.scalars(select(proof).where(removed).order_by(proof.id).with_for_update()):
        proof_photos.retire(db, request)
    await db.execute(delete(proof).where(removed))
    for plan in plans:
        await db.delete(plan)
    await db.flush()


async def complete_without_reviewers(db, plan_ids, *, authors=None):
    """Run inside the mutation's plan lock, after flushing the membership or proof change."""
    if not plan_ids:
        return
    proof = PenaltyApprovalRequest
    member = plan_participants.c
    pending = select(proof).where(proof.plan_id.in_(plan_ids), proof.status == "pending")
    if authors is not None:
        pending = pending.where(proof.penalty_user_id.in_(authors))
    reviewable = (select(proof.id)
                  .join(plan_participants, eligible_reviewer(proof.plan_id, proof.penalty_user_id))
                  .where(proof.plan_id.in_(plan_ids), proof.status == "pending"))
    timestamp = datetime.now(timezone.utc)
    for request in await db.scalars(pending.where(proof.id.not_in(reviewable)).order_by(proof.id)):
        changed = await db.execute(update(plan_participants).where(
            member.plan_id == request.plan_id,
            member.user_id == request.penalty_user_id,
            member.penalty_status == "pendingApproval",
        ).values(penalty_status="completed", penalty_completed_at=timestamp))
        if changed.rowcount == 1:
            # Preserve the existing solo response convention. Manual decisions
            # always require a different, currently eligible participant.
            proof_photos.approve(request, timestamp)
            request.status = "approved"
            request.approver_user_id = request.penalty_user_id
            request.approved_at = request.updated_at = timestamp
