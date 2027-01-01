"""Schedule ActivityKit pushes independently of check-in alerts and settlement."""
import asyncio
import logging
from datetime import datetime, timedelta, timezone
from enum import Enum
from uuid import uuid4

from aioapns import NotificationRequest
from sqlalchemy import and_, delete, exists, or_, select, update

from app.core.config import settings
from app.db.session import AsyncSessionLocal
from app.models import Location, Plan, PlanActivity, User, plan_participants as members
from app.services.arrival.arrival_service import accepted_member
from app.services.push_notification.notificationClient import notificationClient

logger = logging.getLogger(__name__)
WINDOW = timedelta(minutes=15)
MESSAGES = {900: "Starts in 15 minutes", 300: "Starts in 5 minutes", 60: "Starts in 1 minute"}


class ActivityPush(Enum):
    # aioapns 2.1 reads push_type.value but lacks this enum case.
    LIVE = "liveactivity"


class ActivitySender(notificationClient):
    async def send(self, token, aps, ttl):
        if not self.client:
            self._initialize_client(settings.APNS_BUNDLE_ID + ".push-type.liveactivity")
        request = NotificationRequest(device_token=token, message={"aps": aps},
                                      push_type=ActivityPush.LIVE, time_to_live=ttl, priority=10)
        return await self.client.send_notification(request)


async def reserve(db, now):
    """Lock one account only until its slot is reserved, before any APNs I/O."""
    installation = User.reminder_device["installation"].as_string()
    seen = exists().where(PlanActivity.owner == User.id, PlanActivity.installation == installation,
                          PlanActivity.plan_id == Plan.id, PlanActivity.start_time == Plan.start_time)
    candidate = (select(User.id, installation.label("installation"), Plan.id.label("plan_id"), Plan.start_time)
                 .select_from(members).join(User, User.id == members.c.user_id)
                 .join(Plan, Plan.id == members.c.plan_id)
                 .where(User.reminder_device["activity_token"].as_string().is_not(None),
                        Plan.start_time > now, Plan.start_time <= now + WINDOW, Plan.status == "upcoming",
                        accepted_member(), ~seen, ~exists().where(PlanActivity.active_owner == User.id))
                 .order_by(Plan.start_time, Plan.id, User.id).limit(1)
                 .with_for_update(of=User, skip_locked=True))
    row = (await db.execute(candidate)).first()
    if not row:
        return False
    db.add(PlanActivity(occurrence=str(uuid4()), owner=row.id, active_owner=row.id,
                        installation=row.installation, plan_id=row.plan_id,
                        start_time=row.start_time, next_check=now))
    return True


def payload(activity, row, now):
    """Return the next APNs event and TTL, or None when the display is current."""
    previous = activity.state
    start = int(activity.start_time.timestamp())
    timestamp = int(now.timestamp())
    left = start - timestamp
    valid = (activity.active_owner is not None and row and row.device and row.device.get("activity_token")
             and row.device["installation"] == activity.installation
             and row.start_time == activity.start_time and
             (row.status in ("upcoming", "ongoing") or (row.status == "completed" and row.arrival_status)))
    if not valid or left <= -60 or row.arrival_status or (left <= -5 and not row.arrival_enabled):
        if not previous:
            return None
        confirmed = bool(valid and row.arrival_status == "on_time")
        return ({"timestamp": timestamp, "event": "end",
                 "content-state": {**previous, "phase": "confirmed" if confirmed else "ended"},
                 "dismissal-date": timestamp + 5 if confirmed else timestamp - 1}, 300)

    if not previous and (left <= 0 or row.status != "upcoming"):
        return None
    milestone = next((m for m in (0, 60, 300, 900) if left <= m), 900)
    phase = "upcoming" if left > 0 else ("checkIn" if row.arrival_enabled else "starting")
    state = dict(start=start, title=(row.title or "")[:160], location=(row.location or "")[:160],
                 phase=phase, milestone=milestone, arrivalEnabled=row.arrival_enabled)
    if previous == state:
        return None
    deadline = start if left > 0 else start + (60 if row.arrival_enabled else 5)
    aps = {"timestamp": timestamp, "event": "update" if previous else "start",
           "content-state": state, "stale-date": deadline}
    if not previous:
        aps.update({"attributes-type": "UpcomingPlanAttributes", "input-push-token": 1,
                    "attributes": {"occurrence": activity.occurrence, "planID": activity.plan_id,
                                   "recipient": activity.owner}})
    age = milestone - left
    if not previous or (previous["milestone"] != milestone and age < 30):
        message = MESSAGES.get(milestone, "Tap to check in" if row.arrival_enabled else "Starting now")
        if age >= 30:
            message = "Open plan"
        aps["alert"] = {"title": state["title"], "body": message, "loc-key": message}
    next_boundary = {900: 300, 300: 60, 60: 0, 0: -60}[milestone]
    return aps, max(0, min(30, deadline - timestamp, left - next_boundary))


def release(activity):
    activity.active_owner = activity.token = activity.state = activity.next_check = None


async def deliver_one(db, now, sender):
    activity = await db.scalar(select(PlanActivity).where(PlanActivity.next_check <= now)
                               .order_by(PlanActivity.next_check).limit(1)
                               .with_for_update(skip_locked=True))
    if not activity:
        return False
    place = (select(Location.name).where(Location.plan_id == Plan.id)
             .order_by(Location.id).limit(1).scalar_subquery())
    row = (await db.execute(select(Plan.title, Plan.start_time, Plan.status, Plan.arrival_enabled,
                                    place.label("location"), members.c.arrival_status,
                                    User.reminder_device.label("device"))
                            .select_from(members).join(User, User.id == members.c.user_id)
                            .join(Plan, Plan.id == members.c.plan_id)
                            .where(User.id == activity.owner, Plan.id == activity.plan_id,
                                   accepted_member()))).first()
    activity.next_check = now + timedelta(seconds=2)
    # A newly accepted, nearer plan takes priority until check-in begins.
    preempt = False
    if row and activity.start_time > now and activity.active_owner and activity.token:
        nearer = select(Plan.id).select_from(members).join(Plan, Plan.id == members.c.plan_id).where(
            members.c.user_id == activity.owner, accepted_member(), Plan.status == "upcoming",
            Plan.start_time > now,
            or_(Plan.start_time < activity.start_time,
                and_(Plan.start_time == activity.start_time, Plan.id < activity.plan_id)),
            ~exists().where(PlanActivity.owner == activity.owner,
                            PlanActivity.installation == activity.installation,
                            PlanActivity.plan_id == Plan.id, PlanActivity.start_time == Plan.start_time))
        preempt = await db.scalar(nearer.limit(1)) is not None
    event = payload(activity, None if preempt else row, now)
    if not event:
        if not activity.state:
            release(activity)
        return True
    aps, ttl = event
    starting = aps["event"] == "start"
    ending = aps["event"] == "end"
    token = row.device["activity_token"] if starting else activity.token
    if not token:
        # Release the slot on cancellation even if iOS has not supplied
        # a token. A delayed callback can still supply the end token.
        if ending:
            activity.active_owner = activity.next_check = None
        return True
    try:
        result = await asyncio.wait_for(sender.send(token, aps, ttl), timeout=3)
    except Exception:
        # An ambiguous start may already have reached the device. Wait for
        # its token rather than risking a second visible countdown.
        if starting:
            activity.state = aps["content-state"]
        logger.warning("Live Activity delivery unconfirmed")
        activity.next_check = now + timedelta(seconds=5)
        return True
    if result.is_successful:
        if preempt:
            # This is a handoff, not a manual dismissal. Permit the later
            # plan to resume once the earlier plan has finished.
            await db.delete(activity)
        elif ending:
            release(activity)
        else:
            activity.state = aps["content-state"]
    elif result.description in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
        if starting:
            # Never overwrite a concurrently confirmed local reminder schedule.
            device = await db.scalar(select(User.reminder_device).where(
                User.id == activity.owner).with_for_update(skip_locked=True))
            if device and device.get("activity_token") == token:
                await db.execute(update(User).where(User.id == activity.owner).values(
                    reminder_device={**device, "activity_token": None}))
        release(activity)
    else:
        logger.warning("Live Activity push rejected (HTTP %s)", result.status)
        activity.next_check = now + timedelta(seconds=5)
        if ending and now >= activity.start_time + timedelta(minutes=5):
            release(activity)
    return True


async def run():
    if not settings.APNS_AUTH_KEY.strip():
        return
    sender = ActivitySender()
    last_cleanup = None
    while True:
        try:
            now = datetime.now(timezone.utc)
            if not last_cleanup or now - last_cleanup >= timedelta(hours=1):
                async with AsyncSessionLocal.begin() as db:
                    await db.execute(delete(PlanActivity).where(
                        PlanActivity.start_time < now - timedelta(days=1)))
                last_cleanup = now
            async with AsyncSessionLocal.begin() as db:
                worked = await deliver_one(db, now, sender)
            if settings.PLAN_ACTIVITIES_ENABLED:
                async with AsyncSessionLocal.begin() as db:
                    worked = await reserve(db, datetime.now(timezone.utc)) or worked
            if worked:
                continue
        except Exception as exc:
            logger.error("Plan activity worker failed (%s)", type(exc).__name__)
        await asyncio.sleep(1)
