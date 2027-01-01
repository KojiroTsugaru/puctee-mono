from fastapi import APIRouter, Depends, HTTPException, status, UploadFile, File, Query
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import delete, func, select, update, or_, and_
import logging
from datetime import datetime, timezone
from typing import List
from sqlalchemy.orm import selectinload

logger = logging.getLogger(__name__)

from app.core import providers
from .auth import issue_tokens, register_email
from app.core.auth import (
    verify_password,
    get_current_username,
    private_response,
)
from app.db.db_users import get_current_user as current_account
from app.db.session import get_db
from app.services.arrival.arrival_service import WINDOW
from app.services.penalty_review import complete_without_reviewers, lock_member_plans, retire_meetups
from app.models import PlanActivity, User, UserTrustStats, blocked, Plan, ProviderIdentity, ProviderAttempt
from app.schemas import (
    AccountResponse, ProfileImageResponse, PublicUserResponse,
    PlanActivityRegistration, PushTokenUpdate, ReminderSchedule, Token, UserCreate, UserUpdate, UserTrustStatsResponse,
)
from app.core.storage import upload_profile_image as store_profile_image
from app.services.push_notification.notificationClient import notificationClient

router = APIRouter(dependencies=[Depends(private_response)])

@router.post("/token", response_model=Token)
async def login_for_access_token(
    form_data: OAuth2PasswordRequestForm = Depends(),
    db: AsyncSession = Depends(get_db)
):
    # Get user from database
    result = await db.execute(
        select(User).where(User.username == form_data.username)
    )
    user = result.scalar_one_or_none()

    if not user or not verify_password(form_data.password, user.hashed_password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect username or password",
            headers={"WWW-Authenticate": "Bearer"},
        )
    
    return issue_tokens(user)

@router.post("/", response_model=AccountResponse)
async def create_user(
    user: UserCreate,
    db: AsyncSession = Depends(get_db)
):
    return await register_email(user, db)


@router.get("/me", response_model=AccountResponse)
async def get_current_user(
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    """
    Get current user information
    """
    result = await db.execute(
        select(User)
        .where(User.username == current_user)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    return user


async def set_push_token(db: AsyncSession, user: User, token: str | None, installation=None):
    if token is not None:
        if not token.strip() or len(token) > 1024:
            raise HTTPException(422, "Invalid registration")
        # Serialize concurrent claims even if the device has no current owner.
        if db.get_bind().dialect.name == "postgresql":
            await db.execute(select(func.pg_advisory_xact_lock(func.hashtext(token))))
        await db.execute(update(User).where(
            User.push_token == token, User.id != user.id).values(push_token=None, reminder_device=None))
    # Write even if this session loaded the same token before waiting for a lock.
    device = None
    if installation:
        previous = await db.scalar(select(User.reminder_device).where(User.id == user.id).with_for_update())
        device = {"installation": str(installation), "starts": {}}
        if previous and previous["installation"] == str(installation):
            device = previous
    await db.execute(update(User).where(User.id == user.id).values(push_token=token, reminder_device=device))


@router.put("/me", response_model=AccountResponse)
async def update_user_me(
    user_update: UserUpdate,
    current_username: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    result = await db.execute(
        select(User).where(User.username == current_username)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )

    if "email" in user_update.model_fields_set and user_update.email != user.email:
        if await db.scalar(select(ProviderIdentity.user_id).where(ProviderIdentity.user_id == user.id)):
            raise HTTPException(409, "verified_email_read_only")

    changes = user_update.model_dump(exclude_unset=True)
    if "push_token" in changes:
        await set_push_token(db, user, changes.pop("push_token"))
    for field, value in changes.items():
        setattr(user, field, value)

    await db.commit()
    await db.refresh(user)
    return user

@router.get("/filter", response_model=List[PublicUserResponse])
async def search_users(
    query: str = Query(..., description="Search query for display_name or username"),
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    try:
        # Get current user with friends relationship loaded
        result = await db.execute(
            select(User)
            .options(selectinload(User.friends))
            .where(User.username == current_user)
        )
        current_user_obj = result.scalar_one_or_none()
        if not current_user_obj:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Current user not found"
            )

        query = query.strip()
        if not query:
            return []
        # A username can contain an underscore. Treat it and percent signs literally.
        matches = or_(User.display_name.icontains(query, autoescape=True),
                      User.username.icontains(query, autoescape=True))

        # Get friend IDs
        friend_ids = [f.id for f in current_user_obj.friends]

        # First, get friends matching the search query
        friends_result = await db.execute(
            select(User)
            .where(
                and_(
                    matches,
                    User.id != current_user_obj.id,
                    ~blocked(User.id, current_user_obj.id),
                    User.id.in_(friend_ids)
                )
            )
            .order_by(User.username, User.id)
            .limit(10)
        )
        friends = friends_result.scalars().all()

        # Then, get other users matching the search query
        other_users_result = await db.execute(
            select(User)
            .where(
                and_(
                    matches,
                    User.id != current_user_obj.id,
                    ~blocked(User.id, current_user_obj.id),
                    ~User.id.in_(friend_ids)
                )
            )
            .order_by(User.username, User.id)
            .limit(10)
        )
        other_users = other_users_result.scalars().all()

        # Combine results with friends first and ensure it's a list
        return [*friends, *other_users]  # Use list unpacking to ensure it's a list

    except HTTPException:
        raise
    except Exception:
        raise HTTPException(500, "Could not search users") from None

@router.get("/{user_id}", response_model=PublicUserResponse)
async def read_user(
    user_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    result = await db.execute(
        select(User).where(User.id == user_id)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    return user

@router.put("/me/push-token")
async def update_push_token(
    registration: PushTokenUpdate | None = None,
    push_token: str | None = None,  # Compatibility with installed versions.
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db),
):
    if registration is not None:
        if push_token is not None and push_token != registration.push_token:
            raise HTTPException(422, "Conflicting registrations")
        push_token = registration.push_token
    if push_token is None:
        raise HTTPException(422, "Missing registration")
    await set_push_token(db, user, push_token, registration.installation if registration else None)
    await db.commit()
    return {"message": "Push token updated successfully"}


@router.put("/me/plan-activity", status_code=204)
async def register_activity(registration: PlanActivityRegistration, user: User = Depends(current_account),
                            db: AsyncSession = Depends(get_db)):
    installation = str(registration.installation)
    device = await db.scalar(select(User.reminder_device).where(User.id == user.id).with_for_update())
    if registration.recipient_id != user.id or not device or device["installation"] != installation:
        raise HTTPException(409, "Device registration changed")
    if registration.occurrence is None:
        # Same lifetime as the reminder registration, including logout and token transfer.
        await db.execute(update(User).where(User.id == user.id).values(
            reminder_device={**device, "activity_token": registration.token}))
    else:
        activity = await db.scalar(select(PlanActivity).where(
            PlanActivity.occurrence == str(registration.occurrence),
            PlanActivity.owner == user.id, PlanActivity.installation == installation,
        ).with_for_update())
        if not activity:
            raise HTTPException(409, "Unknown plan activity")
        if activity.active_owner is not None or activity.state is not None:
            activity.token = registration.token
            activity.next_check = datetime.now(timezone.utc)
            if registration.token is None:
                activity.active_owner = activity.next_check = activity.state = None
    await db.commit()


@router.put("/me/reminder-schedule", status_code=204)
async def reminder_schedule(schedule: ReminderSchedule, user: User = Depends(current_account),
                            db: AsyncSession = Depends(get_db)):
    # A previous phone must never suppress alerts for the currently registered device.
    device = await db.scalar(select(User.reminder_device).where(User.id == user.id).with_for_update())
    if user.id != schedule.recipient_id or not device or device["installation"] != str(schedule.installation):
        raise HTTPException(409, "Device registration changed")
    # iOS removes a request from its pending list as soon as it fires. Preserve
    # that confirmation through the active window if the worker hasn't run yet.
    now = int(datetime.now(timezone.utc).timestamp())
    starts = {key: value for key, value in device["starts"].items()
              if now - WINDOW.total_seconds() < value <= now}
    starts.update({str(key): value for key, value in schedule.starts.items() if value > now})
    if starts != device["starts"]:
        await db.execute(update(User).where(User.id == user.id).values(
            reminder_device={**device, "starts": starts}))
    await db.commit()


@router.get("/me/trust-stats", response_model=UserTrustStatsResponse)
async def get_my_trust_stats(
    current_username: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    """
    Get current user's trust statistics
    """
    # Get user
    result = await db.execute(
        select(User).where(User.username == current_username)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )

    # Get trust statistics
    result = await db.execute(
        select(UserTrustStats).where(UserTrustStats.user_id == user.id)
    )
    trust_stats = result.scalar_one_or_none()
    if not trust_stats:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Trust stats not found"
        )

    return trust_stats

@router.post("/profile-image", response_model=ProfileImageResponse)
async def upload_profile_image(
    file: UploadFile = File(...),
    current_username: User = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    """
    Upload profile image
    """
    
    if not file.content_type.startswith('image/'):
        raise HTTPException(status_code=400, detail="File must be an image")
    
    result = await db.execute(
        select(User).where(User.username == current_username)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    
    try:
        image_url = await store_profile_image(file, user.id)
        
        # Update user's profile image URL
        user.profile_image_url = image_url
        await db.commit()
        await db.refresh(user)
        
        return ProfileImageResponse(
            message="profile image uploaded successfully",
            url=image_url
        )
    except HTTPException:
        await db.rollback()
        raise
    except Exception as e:
        await db.rollback()
        logger.error("Unexpected error in profile-image endpoint", exc_info=e)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Server error occurred"
        )

@router.post("/me/test-push")
async def test_push_notification(
    title: str = "Test Notification",
    body: str = "This is a test notification",
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    """
    Send test push notification to current user
    """
    # Get current user
    result = await db.execute(
        select(User).where(User.username == current_user)
    )
    current_user_obj = result.scalar_one_or_none()
    if not current_user_obj:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    
    if not current_user_obj.push_token:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="User has no push token"
        )

    # Send test notification
    success = await notificationClient.send_notification(
        device_token=current_user_obj.push_token,
        title=title,
        body=body,
        data={"type": "test_notification"}
    )

    if not success:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to send notification"
        )

    return {"message": "Test notification sent successfully"}

@router.delete("/me")
async def delete_account(
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    """
    Delete current user account and all associated data
    """
    # Get current user
    result = await db.execute(
        select(User).where(User.username == current_user)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    
    try:
        plan_ids = await lock_member_plans(db, user.id)
        # Retire hosted obligations before the final-reviewer rule runs.
        # Trust is already settled separately and must not be recomputed.
        hosted = list(await db.scalars(select(Plan).where(
            Plan.host_id == user.id, Plan.status.in_(("upcoming", "completed"))
        ).order_by(Plan.id).with_for_update()))
        retired = {plan.id for plan in hosted}
        await retire_meetups(db, hosted, departing_user=user.id)
        plan_ids = [pid for pid in plan_ids if pid not in retired]
        identity = await db.scalar(select(ProviderIdentity).where(ProviderIdentity.user_id == user.id))
        if identity:
            await db.execute(delete(ProviderAttempt).where(
                ProviderAttempt.provider == identity.provider, ProviderAttempt.subject == identity.subject))
            await db.delete(identity)
        await db.delete(user)
        await db.flush()
        await complete_without_reviewers(db, plan_ids)
        await db.commit()
    except Exception as e:
        await db.rollback()
        logger.error("Failed to delete account", exc_info=e)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to delete account"
        )

    response = {"message": "Account deleted successfully"}
    if identity and identity.provider == "apple":
        # Revocation is external. Do not hold the transaction or undo local deletion on failure.
        if not identity.encrypted_refresh or not await providers.revoke_apple(identity.encrypted_refresh):
            response["manual_revocation"] = "apple"
    return response
