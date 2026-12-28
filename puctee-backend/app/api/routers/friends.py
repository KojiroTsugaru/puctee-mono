import logging

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import joinedload, selectinload

from app.core.auth import get_current_username, private_response
from app.db.db_users import get_current_user
from app.db.session import get_db
from app.models import User, FriendInvite as FriendInviteModel, blocked, user_friends
from app.schemas import FriendInvite, FriendInviteCreate, PublicUserResponse, ReceivedFriendInvite
from app.services.push_notification import send_friend_invite_notification

logger = logging.getLogger(__name__)
router = APIRouter(dependencies=[Depends(private_response)])

@router.get("/list", response_model=list[PublicUserResponse])
async def read_friends(
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    # Get current user with friends relationship loaded
    result = await db.execute(
        select(User)
        .options(selectinload(User.friends))
        .where(User.username == current_user)
    )
    user = result.scalar_one_or_none()
    
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )
    
    return user.friends

@router.post("/friend-invites", response_model=FriendInvite)
async def create_friend_invite(
    invite: FriendInviteCreate,
    sender: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    # Get receiver
    result = await db.execute(
        select(User).where(User.id == invite.receiver_id)
    )
    receiver = result.scalar_one_or_none()
    if not receiver:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Receiver not found"
        )

    if sender.id == receiver.id:
        raise HTTPException(400, "Cannot invite yourself")
    await db.execute(select(User.id).where(User.id.in_([sender.id, receiver.id])).order_by(User.id).with_for_update())
    if await db.scalar(select(blocked(sender.id, receiver.id))):
        raise HTTPException(403, "Request unavailable")
    if await db.scalar(select(user_friends.c.user_id).where(
            user_friends.c.user_id == sender.id, user_friends.c.friend_id == receiver.id)):
        raise HTTPException(400, "Already friends")

    # Check if invite already exists
    pending_invite_exists = await db.execute(
        select(FriendInviteModel).where(
            FriendInviteModel.status == "pending",
            FriendInviteModel.sender_id.in_([sender.id, receiver.id]),
            FriendInviteModel.receiver_id.in_([sender.id, receiver.id]),
            FriendInviteModel.sender_id != FriendInviteModel.receiver_id
        )
    )
    if pending_invite_exists.scalar_one_or_none():
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Friend invite already exists"
        )

    # Create invite
    db_invite = FriendInviteModel(
        sender_id=sender.id,
        receiver_id=receiver.id
    )
    db.add(db_invite)
    await db.commit()
    await db.refresh(db_invite)

    # Recheck the current token, block status and outstanding request after commit.
    pending = pending_requests(receiver.id, incoming=True).where(FriendInviteModel.id == db_invite.id)
    token = await db.scalar(select(User.push_token).where(User.id == receiver.id, pending.exists()))
    if token:
        try:
            await send_friend_invite_notification(
                device_token=token, recipient_id=receiver.id, invite_id=db_invite.id)
        except Exception:
            logger.warning("Could not deliver a friend request notification")

    return db_invite

def pending_requests(user_id: int, *, incoming: bool):
    invite = FriendInviteModel
    owner, peer = ((invite.receiver_id, invite.sender_id) if incoming
                   else (invite.sender_id, invite.receiver_id))
    return (select(invite)
            .where(owner == user_id, invite.status == "pending", ~blocked(user_id, peer))
            .order_by(invite.created_at.desc(), invite.id.desc()))


@router.get("/friend-invites/received", response_model=list[ReceivedFriendInvite])
async def read_received_invites(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    # Render the inbox without one profile read per invitation. Use exactly
    # the public profile projection used by search and the roster.
    query = pending_requests(user.id, incoming=True).options(joinedload(FriendInviteModel.sender))
    return (await db.scalars(query)).all()


@router.get("/friend-invites/sent", response_model=list[FriendInvite])
async def read_sent_invites(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    return (await db.scalars(pending_requests(user.id, incoming=False))).all()


@router.post("/friend-invites/{invite_id}/accept")
async def accept_friend_invite(
    invite_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    # Get current user with friends relationship loaded
    result = await db.execute(
        select(User)
        .options(selectinload(User.friends))
        .where(User.username == current_user)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )

    # Get the invite
    invite_result = await db.execute(
        select(FriendInviteModel).with_for_update().where(
            FriendInviteModel.id == invite_id,
            FriendInviteModel.receiver_id == user.id,
            ~blocked(user.id, FriendInviteModel.sender_id),
            FriendInviteModel.status == "pending"
        )
    )
    invite = invite_result.scalar_one_or_none()
    if not invite:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Friend invite not found"
        )

    # Get sender with friends relationship loaded
    sender_result = await db.execute(
        select(User)
        .options(selectinload(User.friends))
        .where(User.id == invite.sender_id)
    )
    sender = sender_result.scalar_one_or_none()
    if not sender:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Sender not found"
        )

    # Update invite status
    invite.status = "accepted"
    
    # Add friendship (bidirectional)
    if sender not in user.friends:
        user.friends.append(sender)
    if user not in sender.friends:
        sender.friends.append(user)

    await db.commit()
    
    return {"message": "Friend invite accepted successfully"}

@router.post("/friend-invites/{invite_id}/decline")
async def decline_friend_invite(
    invite_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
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

    # Get the invite
    invite_result = await db.execute(
        select(FriendInviteModel).with_for_update().where(
            FriendInviteModel.id == invite_id,
            FriendInviteModel.receiver_id == user.id,
            ~blocked(user.id, FriendInviteModel.sender_id),
            FriendInviteModel.status == "pending"
        )
    )
    invite = invite_result.scalar_one_or_none()
    if not invite:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Friend invite not found"
        )

    # Update invite status
    invite.status = "declined"
    await db.commit()

    return {"message": "Friend invite declined successfully"}

@router.delete("/{friend_id}")
async def remove_friend(
    friend_id: int,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    # Get current user with friends relationship loaded
    result = await db.execute(
        select(User)
        .options(selectinload(User.friends))
        .where(User.username == current_user)
    )
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="User not found"
        )

    # Get friend user with friends relationship loaded
    friend_result = await db.execute(
        select(User)
        .options(selectinload(User.friends))
        .where(User.id == friend_id)
    )
    friend = friend_result.scalar_one_or_none()
    if not friend:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Friend user not found"
        )

    # Check if they are actually friends
    if friend not in user.friends:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Users are not friends"
        )

    # Remove friendship (bidirectional)
    if friend in user.friends:
        user.friends.remove(friend)
    if user in friend.friends:
        friend.friends.remove(user)

    await db.commit()
    
    return {"message": f"Successfully removed friend (ID: {friend_id}) from friends"}
