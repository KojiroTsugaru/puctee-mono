"""Count legacy references by default. Apply only after off-line review."""
import argparse
import asyncio
from collections import Counter
from datetime import timedelta, timezone

from sqlalchemy import func, select

from app.core import storage
from app.db.session import AsyncSessionLocal
from app.models import Plan, PenaltyApprovalRequest as Proof
from app.services import proof_photos as photos
from app.services.penalty_review import retire_meetups


def classify(request):
    if request.proof_key or not photos.legacy_key(request):
        return "manual_review"
    if request.status == "declined":
        return "retire"
    if request.status == "approved" and request.approved_at:
        approved = request.approved_at
        if approved.tzinfo is None:
            approved = approved.replace(tzinfo=timezone.utc)
        return "retire" if approved + timedelta(days=7) <= photos.now() else "copy"
    return "copy" if request.status == "pending" else "manual_review"


async def migrate_one(db, rid):
    # Reserve first because reserve commits. Never release a live request
    # lock between checking the original and recording a verified replacement.
    key = await photos.reserve(db)
    request = await db.scalar(select(Proof).where(Proof.id == rid).with_for_update())
    if not request or not request.legacy_proof_url or classify(request) == "manual_review":
        await db.commit()
        return
    if classify(request) == "copy":
        image = await storage.read_proof_image(photos.legacy_key(request))
        await storage.upload_proof_image(image, key)
        if not image or await storage.read_proof_image(key) != image:
            raise RuntimeError("Copy verification failed")
        request.proof_key = key
        if request.status == "approved":
            photos.approve(request, request.approved_at)
    photos.retire_legacy(db, request)
    await db.commit()


async def repair(db, ids, apply):
    # An absent host is not proof of account deletion. Only operate on a
    # reviewed allowlist, and reject the entire batch if any row changed.
    query = select(Plan).where(Plan.id.in_(ids), Plan.host_id.is_(None),
                               Plan.status == "completed").order_by(Plan.id)
    plans = list(await db.scalars(query.with_for_update() if apply else query))
    if len(plans) != len(set(ids)):
        raise RuntimeError("Some reviewed meetups no longer match. Recheck the entire batch.")
    print({"reviewed_meetups": len(plans)})
    if apply:
        await retire_meetups(db, plans)
        await db.commit()


async def main(apply, reviewed_ids):
    if reviewed_ids:
        async with AsyncSessionLocal() as db:
            await repair(db, reviewed_ids, apply)
        return
    counts = Counter()
    async with AsyncSessionLocal() as db:
        counts["hostless_completed_for_review"] = await db.scalar(select(func.count()).select_from(Plan)
            .where(Plan.host_id.is_(None), Plan.status == "completed"))
        candidates = []
        for request in await db.scalars(select(Proof).where(Proof.legacy_proof_url.is_not(None))):
            action = classify(request)
            counts[action] += 1
            if action != "manual_review":
                candidates.append(request.id)
    print(dict(counts))
    if apply:
        for rid in candidates:
            async with AsyncSessionLocal() as db:
                await migrate_one(db, rid)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="copy photos and queue original removal")
    parser.add_argument("--reviewed-host-deletion", type=int, action="append", metavar="PLAN_ID",
                        help="separate mode for independently verified host deletions only")
    args = parser.parse_args()
    asyncio.run(main(args.apply, args.reviewed_host_deletion))
