"""Account messages are independent of pending meetup and friend actions."""
from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy import delete, func, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.auth import private_response
from app.db.db_users import get_current_user
from app.db.session import get_db
from app.models import Notification, User
from app.schemas import NotificationCreate, NotificationResponse

router = APIRouter(dependencies=[Depends(private_response)])


@router.get("/notifications", response_model=list[NotificationResponse])
async def read_notifications(
    skip: int = Query(0, ge=0), limit: int = Query(100, ge=1),
    user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db),
):
    return (await db.scalars(select(Notification)
                             .where(Notification.user_id == user.id)
                             .order_by(Notification.created_at.desc(), Notification.id.desc())
                             .offset(skip).limit(limit))).all()


@router.post("/notifications", response_model=NotificationResponse)
async def create_notification(
    notification: NotificationCreate, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db),
):
    if notification.user_id != user.id:
        raise HTTPException(403, "Cannot create another user’s notification")
    message = Notification(title=notification.title, content=notification.content, user_id=user.id)
    db.add(message)
    await db.commit()
    await db.refresh(message)
    return message


@router.put("/notifications/{notification_id}/read")
async def mark_notification_as_read(
    notification_id: int, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db),
):
    changed = await db.execute(update(Notification).where(
        Notification.id == notification_id, Notification.user_id == user.id).values(is_read=True))
    if not changed.rowcount:
        raise HTTPException(404, "Notification not found")
    await db.commit()
    return {"message": "Notification marked as read"}


def unread(user_id: int):
    return (Notification.user_id == user_id, Notification.is_read.is_(False))


@router.put("/notifications/read-all")
async def mark_all_notifications_as_read(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    await db.execute(update(Notification).where(*unread(user.id)).values(is_read=True))
    await db.commit()
    return {"message": "All notifications marked as read"}


@router.delete("/notifications/{notification_id}")
async def delete_notification(
    notification_id: int, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db),
):
    removed = await db.execute(delete(Notification).where(
        Notification.id == notification_id, Notification.user_id == user.id))
    if not removed.rowcount:
        raise HTTPException(404, "Notification not found")
    await db.commit()
    return {"message": "Notification deleted"}


@router.get("/notifications/unread-count")
async def get_unread_notifications_count(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    count = await db.scalar(select(func.count(Notification.id)).where(*unread(user.id)))
    return {"unread_count": count}
