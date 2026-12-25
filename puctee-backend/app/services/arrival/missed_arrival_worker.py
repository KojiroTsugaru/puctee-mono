import asyncio
import logging
from datetime import datetime, timezone

from fastapi import HTTPException

from app.db.session import AsyncSessionLocal
from app.models import Plan
from .arrival_service import WINDOW, eligible, finalize

logger = logging.getLogger(__name__)


async def sweep(now, sessions=AsyncSessionLocal):
    async with sessions() as db:
        due = (await db.execute(eligible().where(Plan.start_time <= now - WINDOW)
                                .order_by(Plan.start_time, Plan.id))).all()
    for plan_id, user_id in due:
        try:
            async with sessions.begin() as db:
                await finalize(db, plan_id, user_id, now)
        except HTTPException as exc:
            # Membership, schedule or plan status may have changed since discovery.
            logger.warning("Skipped arrival %s/%s: %s", plan_id, user_id, exc.detail)
        except Exception:
            logger.exception("Failed arrival %s/%s", plan_id, user_id)


async def run():
    while True:
        try:
            await sweep(datetime.now(timezone.utc))
        except Exception:
            logger.exception("Failed to scan missed arrivals")
        await asyncio.sleep(30)
