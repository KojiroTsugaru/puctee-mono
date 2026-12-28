"""Eligibility shared by list actions, review decisions and notifications."""
from sqlalchemy import and_, select

from app.models import blocked, plan_participants


def eligible_reviewer(plan_id, author_id):
    """Predicate on a membership row. Accepts values or request columns for batch queries."""
    member = plan_participants.c
    return and_(member.plan_id == plan_id, member.user_id != author_id,
                ~blocked(member.user_id, author_id))


def reviewer_ids(plan_id, author_id):
    return select(plan_participants.c.user_id).where(eligible_reviewer(plan_id, author_id))
