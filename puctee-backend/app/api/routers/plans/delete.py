from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession
from app.db.session import get_db
from .participation import actor, host_only, locked, require_upcoming

router = APIRouter()


@router.delete("/{plan_id}", status_code=204)
async def delete_plan(plan_id: int, user=Depends(actor), db: AsyncSession = Depends(get_db)):
    plan = await locked(db, plan_id)
    host_only(plan, user)
    if plan.status != "cancelled":
        require_upcoming(plan)
    await db.delete(plan)
    await db.commit()
