"""Access deadlines are enforced independently of physical removal."""
import asyncio
import logging
from datetime import datetime, timedelta, timezone
from uuid import uuid4
from urllib.parse import quote

from fastapi import HTTPException
from sqlalchemy import select

from app.core import storage
from app.core.config import settings
from app.models import PenaltyApprovalRequest, ProofDeletion

logger = logging.getLogger(__name__)


def now():
    return datetime.now(timezone.utc)


def accessible(request):
    if not request.proof_key:
        return False
    if request.status == "pending":
        return True
    return (request.status == "approved" and request.proof_expires_at is not None
            and now() < request.proof_expires_at)


def approve(request, timestamp):
    if request.proof_key and request.proof_expires_at is None:
        request.proof_expires_at = timestamp + timedelta(days=7)


def legacy_key(request):
    # Never fetch or delete an arbitrary stored URL. Require an exact match
    # with the original server-generated path and the configured project.
    key = f"penalty_proof_images/{request.penalty_user_id}_{request.id}.jpg"
    origin = settings.SUPABASE_URL.rstrip("/")
    bucket = quote(settings.SUPABASE_STORAGE_BUCKET, safe="")
    expected = f"{origin}/storage/v1/object/public/{bucket}/{key}"
    if origin.startswith("https://") and request.legacy_proof_url == expected:
        return key
    return None


def retire_legacy(db, request):
    if request.legacy_proof_url:
        key = legacy_key(request)
        if key:
            db.add(ProofDeletion(key=key, due_at=now()))
            request.legacy_proof_url = None
        else:
            logger.warning("Unrecognized legacy proof reference requires storage review")


def retire(db, request):
    retire_legacy(db, request)
    if request.proof_key:
        db.add(ProofDeletion(key=request.proof_key, due_at=now()))
        request.proof_key = None


async def reserve(db):
    # Commit an orphan cleanup job *before* external I/O. Re-lock it in
    # the submission transaction. A rollback/crash leaves the job intact.
    key = uuid4().hex + ".jpg"
    db.add(ProofDeletion(key=key, due_at=now() + timedelta(hours=1)))
    await db.commit()
    job = await db.scalar(select(ProofDeletion).where(ProofDeletion.key == key).with_for_update())
    if not job:
        raise HTTPException(503, "Retry photo submission")
    await db.delete(job)
    return key


async def sweep(db):
    proof = PenaltyApprovalRequest
    expired = select(proof).where(
        proof.proof_key.is_not(None), proof.proof_expires_at <= now()
    ).order_by(proof.proof_expires_at).limit(100).with_for_update(skip_locked=True)
    for request in await db.scalars(expired):
        retire(db, request)
    await db.commit()

    for _ in range(100):
        job = await db.scalar(select(ProofDeletion).where(ProofDeletion.due_at <= now())
                              .order_by(ProofDeletion.due_at).limit(1).with_for_update(skip_locked=True))
        if not job:
            await db.rollback()
            break
        try:
            await storage.delete_proof_image(job.key)
        except Exception:
            job.attempts += 1
            job.due_at = now() + timedelta(seconds=min(3600, 30 * 2 ** min(job.attempts, 7)))
            logger.warning("Private photo removal delayed, attempt %d", job.attempts)
        else:
            await db.delete(job)
        await db.commit()


async def run():
    from app.db.session import AsyncSessionLocal

    while True:
        try:
            async with AsyncSessionLocal() as db:
                await sweep(db)
        except Exception:
            logger.error("Private photo cleanup failed")
        await asyncio.sleep(60)
