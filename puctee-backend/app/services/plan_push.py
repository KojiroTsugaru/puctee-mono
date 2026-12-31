"""Deliver committed plan changes and cover missing local arrival reminders."""
import asyncio
import logging
from datetime import datetime, timedelta, timezone

from sqlalchemy import or_, select, update

from app.core.config import settings
from app.db.session import AsyncSessionLocal
from app.models import Plan, User, plan_participants as members
from app.services.arrival.arrival_service import WINDOW, accepted_member, eligible
from app.services.push_notification import push_notification_client

logger = logging.getLogger(__name__)
EDIT_MESSAGES = {
    "time": "The meeting time changed. Open Puctee for the new time.",
    "location": "The meeting point changed. Open Puctee for directions.",
    "details": "Open Puctee to see the updated plan.",
    "cancelled": "The host cancelled a plan.",
}


async def queue_edit(db, plan, host_id, before):
    """Coalesce edits in the host's transaction. Never send plan contents to APNs."""
    start, title, status, locations, penalties = before
    if plan.status != status and plan.status == "cancelled":
        change = "cancelled"
    elif plan.start_time != start:
        change = "time"
    elif locations != [(p.name, p.latitude, p.longitude) for p in plan.locations]:
        change = "location"
    elif title != plan.title or penalties != [p.content for p in plan.penalties]:
        change = "details"
    else:
        return
    await db.execute(update(members).where(
        members.c.plan_id == plan.id, members.c.user_id != host_id, accepted_member(),
        members.c.user_id.in_(select(User.id).where(User.push_token.is_not(None))),
    ).values(pending_edit=change, push_retry_at=None))


def due(now, arrival):
    if arrival:
        query = eligible().where(
            Plan.start_time <= now, Plan.start_time > now - WINDOW,
            members.c.arrival_sent.is_(False), User.reminder_device.is_not(None),
        )
    else:
        query = select(members.c.plan_id, members.c.user_id).join(
            Plan, Plan.id == members.c.plan_id
        ).where(members.c.pending_edit.is_not(None), Plan.start_time > now, accepted_member())
    return (query.join(User, User.id == members.c.user_id)
            .add_columns(Plan.start_time, User.push_token, User.reminder_device, members.c.pending_edit)
            .where(User.push_token.is_not(None),
                   or_(members.c.push_retry_at.is_(None), members.c.push_retry_at <= now))
            .order_by(Plan.start_time, members.c.plan_id, members.c.user_id))


async def deliver_one(db, now, arrival, sender):
    # Lock just this membership, never the plan or user. Concurrent workers skip
    # this row. A failed or interrupted attempt remains eligible for retry.
    row = (await db.execute(due(now, arrival).limit(1).with_for_update(
        of=members, skip_locked=True))).first()
    if row is None:
        return False
    key = update(members).where(members.c.plan_id == row.plan_id, members.c.user_id == row.user_id)
    start = int(row.start_time.timestamp())
    if arrival:
        # Only a confirmed local request for this exact instant suppresses APNs.
        if row.reminder_device["starts"].get(str(row.plan_id)) == start:
            await db.execute(key.values(arrival_sent=True, push_retry_at=None, pending_edit=None))
            return True
        category = "PLAN_ARRIVAL"
        title = "It's time to check in!"
        body = "Open Puctee within one minute of the start to confirm your arrival."
        expiry = row.start_time + WINDOW
    else:
        category = "PLAN_UPDATED"
        title = "Plan updated"
        body = EDIT_MESSAGES[row.pending_edit]
        expiry = row.start_time

    try:
        sent = await asyncio.wait_for(sender.send_notification(
            device_token=row.push_token, title=title, body=body, category=category,
            data={"recipient_id": row.user_id, "plan_id": row.plan_id, "start_epoch": start},
            background_refresh=not arrival,
            collapse_key=f"{category}-{row.user_id}-{row.plan_id}",
            ttl=max(0, int((expiry - now).total_seconds())),
        ), timeout=3)
    except asyncio.TimeoutError:
        sent = False
    if sent:
        await db.execute(key.values(push_retry_at=None, pending_edit=None, arrival_sent=arrival))
    else:
        retry = now + timedelta(seconds=5 if arrival else 30)
        await db.execute(key.values(push_retry_at=retry if arrival else min(retry, row.start_time)))
    return True


async def run():
    if not settings.APNS_AUTH_KEY.strip():
        return
    while True:
        try:
            async with AsyncSessionLocal.begin() as db:
                now = datetime.now(timezone.utc)
                if await deliver_one(db, now, True, push_notification_client):
                    continue
                if await deliver_one(db, now, False, push_notification_client):
                    continue
        except Exception:
            logger.exception("Plan notification worker failed")
        await asyncio.sleep(2)
