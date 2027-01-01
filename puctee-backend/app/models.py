from datetime import timezone
from sqlalchemy import UniqueConstraint, Boolean, Column, Integer, String, DateTime, ForeignKey, Float, Table, JSON, Text
from sqlalchemy.orm import deferred, relationship
from sqlalchemy.types import TypeDecorator
from sqlalchemy.sql import func
from app.db.base import Base

# Association tables
user_friends = Table(
    'user_friends',
    Base.metadata,
    Column('user_id', Integer, ForeignKey('users.id'), primary_key=True),
    Column('friend_id', Integer, ForeignKey('users.id'), primary_key=True)
)

plan_participants = Table(
    'plan_participants',
    Base.metadata,
    Column('plan_id', Integer, ForeignKey('plans.id'), primary_key=True),
    Column('user_id', Integer, ForeignKey('users.id'), primary_key=True),
    Column('pending_edit', String),
    Column('push_retry_at', DateTime(timezone=True)),
    Column('arrival_sent', Boolean, nullable=False, server_default='false'),
    Column('arrival_status', String, nullable=True),  # on_time, late, not_arrived
    Column('distance', Float),
    Column('prev_trust_level', Float),
    Column('new_trust_level', Float),
    Column('checked_at', DateTime(timezone=True), nullable=True),  # Time when arrival was confirmed
    Column('penalty_status', String, default='none'),  # none, required, pendingApproval, completed, exempted
    Column('penalty_completed_at', DateTime(timezone=True), nullable=True)  # When penalty was completed
)

class ProfileImageURL(TypeDecorator):
    """Keep missing legacy image references in storage, but serve the default avatar."""

    impl = String
    cache_ok = True

    def process_result_value(self, value, dialect):
        if value and value.startswith("https://puctee-images.s3.ap-northeast-1.amazonaws.com/"):
            return None
        return value


class User(Base):
    __tablename__ = "users"

    id = Column(Integer, primary_key=True, index=True)
    email = Column(String, unique=True, index=True)
    display_name = Column(String, index=True)
    username = Column(String, unique=True, index=True)
    hashed_password = Column(String)
    is_active = Column(Boolean, default=True)
    push_token = Column(String, nullable=True)
    reminder_device = deferred(Column(JSON(none_as_null=True)))
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), onupdate=func.now())
    profile_image_url = Column(ProfileImageURL, nullable=True)

    # Relationships
    friends = relationship(
        "User",
        secondary=user_friends,
        primaryjoin=id == user_friends.c.user_id,
        secondaryjoin=id == user_friends.c.friend_id,
        backref="friend_of"
    )
    sent_invites = relationship("FriendInvite", back_populates="sender", foreign_keys="FriendInvite.sender_id", cascade="all, delete-orphan")
    received_invites = relationship("FriendInvite", back_populates="receiver", foreign_keys="FriendInvite.receiver_id", cascade="all, delete-orphan")
    plans = relationship("Plan", secondary=plan_participants, back_populates="participants")
    notifications = relationship("Notification", back_populates="user", cascade="all, delete-orphan")
    locations = relationship("Location", back_populates="user", cascade="all, delete-orphan")
    penalties = relationship("Penalty", back_populates="user", cascade="all, delete-orphan")
    plan_invites = relationship("PlanInvite", back_populates="user", cascade="all, delete-orphan")
    trust_stats = relationship("UserTrustStats", back_populates="user", cascade="all, delete-orphan")

class ProviderIdentity(Base):
    __tablename__ = "provider_identities"

    provider = Column(String, primary_key=True)
    subject = Column(String, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), unique=True, nullable=False)
    encrypted_refresh = Column(String)  # Only Apple, for account deletion.


class ProviderAttempt(Base):
    """Short-lived, single-use challenge or verified enrollment. Never a session."""
    __tablename__ = "provider_attempts"

    digest = Column(String, primary_key=True)
    provider = Column(String, nullable=False)
    client = Column(String, nullable=False)
    expires_at = Column(DateTime(timezone=True), index=True, nullable=False)
    subject = Column(String)  # Set only on verified enrollment.
    email = Column(String)
    encrypted_refresh = Column(String)


class UserTrustStats(Base):
    __tablename__ = "user_trust_stats"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"))
    total_plans = Column(Integer, default=0)  # Total number of plans participated in
    late_plans = Column(Integer, default=0)   # Number of plans where user was late
    on_time_streak = Column(Integer, default=0)  # Current consecutive on-time arrivals
    best_on_time_streak = Column(Integer, default=0)  # Best consecutive on-time arrivals record
    last_arrival_status = Column(String, nullable=True)  # Last arrival status
    trust_level = Column(Float, default=60.0)  # Trust level (0-100%)

    # Fix relationship definition
    user = relationship("User", back_populates="trust_stats", uselist=False)

class FriendInvite(Base):
    __tablename__ = "friend_invites"

    id = Column(Integer, primary_key=True, index=True)
    sender_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"))
    receiver_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"))
    status = Column(String, default="pending")  # pending, accepted, declined
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), onupdate=func.now())

    sender = relationship("User", back_populates="sent_invites", foreign_keys=[sender_id])
    receiver = relationship("User", back_populates="received_invites", foreign_keys=[receiver_id])

class PlanTime(TypeDecorator):
    """Normalize offset-less UTC timestamps returned by SQLite."""
    impl = DateTime(timezone=True)
    cache_ok = True

    def process_result_value(self, value, dialect):
        if value is not None and value.tzinfo is None:
            return value.replace(tzinfo=timezone.utc)
        return value


class Plan(Base):
    __tablename__ = "plans"

    id = Column(Integer, primary_key=True, index=True)
    title = Column(String, index=True)
    start_time = Column(PlanTime)
    __table_args__ = (UniqueConstraint("host_id", "request_id", name="uq_host_request"),)
    request_id = Column(String)
    host_id = Column(Integer, ForeignKey("users.id", ondelete="SET NULL"))
    friends_only = Column(Boolean, nullable=False, default=True, server_default="true")
    share_code = Column(String, unique=True)
    share_token = Column(String, unique=True)
    arrival_enabled = Column(Boolean, nullable=False, default=True, server_default="true")
    status = Column(String, default="upcoming")  # upcoming, ongoing, completed, cancelled
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), onupdate=func.now())

    participants = relationship("User", secondary=plan_participants, back_populates="plans")
    invites = relationship("PlanInvite", back_populates="plan", cascade="all, delete-orphan")
    locations = relationship("Location", back_populates="plan")
    penalties = relationship("Penalty", back_populates="plan")

class PlanInvite(Base):
    __tablename__ = "plan_invites"

    id = Column(Integer, primary_key=True, index=True)
    plan_id = Column(Integer, ForeignKey("plans.id", ondelete="CASCADE"), nullable=False)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    status = Column(String, default="pending")  # pending, accepted, rejected

    plan = relationship("Plan", back_populates="invites")
    user = relationship("User", back_populates="plan_invites")
    
class Penalty(Base):
    __tablename__ = "penalties"

    id = Column(Integer, primary_key=True, index=True)
    plan_id = Column(Integer, ForeignKey("plans.id", ondelete="CASCADE"))
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"))   
    content=Column(String, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), onupdate=func.now())

    plan = relationship("Plan", back_populates="penalties")
    user = relationship("User", back_populates="penalties")
    approval_requests = relationship("PenaltyApprovalRequest", back_populates="penalty")

class ProofDeletion(Base):
    __tablename__ = "proof_deletions"

    key = Column(String, primary_key=True)
    due_at = Column(PlanTime, nullable=False, index=True)
    attempts = Column(Integer, nullable=False, default=0)


class PenaltyApprovalRequest(Base):
    __tablename__ = "penalty_approval_requests"

    id = Column(Integer, primary_key=True, index=True)
    plan_id = Column(Integer, ForeignKey('plans.id'), nullable=False)
    penalty_id = Column(Integer, ForeignKey('penalties.id'), nullable=True)  # Optional link to specific penalty
    penalty_user_id = Column(Integer, ForeignKey('users.id', ondelete='CASCADE'), nullable=False)  # User requesting approval
    comment = Column(Text, nullable=True)  # Optional comment from user
    # Only for controlled migration. Never serialize a legacy public URL.
    legacy_proof_url = Column("proof_image_url", String)
    proof_key = Column(String, unique=True)
    proof_expires_at = Column(PlanTime, index=True)

    @property
    def has_proof_image(self):
        from app.services.proof_photos import accessible
        return accessible(self)

    status = Column(String, default='pending')  # pending, approved, declined
    approver_user_id = Column(Integer, ForeignKey('users.id', ondelete='SET NULL'), nullable=True)  # User who approved/declined
    approved_at = Column(DateTime(timezone=True), nullable=True)  # When approved/declined
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), onupdate=func.now())

    # Relationships
    plan = relationship("Plan")
    penalty = relationship("Penalty", back_populates="approval_requests", lazy="selectin")

    @property
    def penalty_name(self):
        return self.penalty.content if self.penalty else None

    penalty_user = relationship("User", foreign_keys=[penalty_user_id])
    approver_user = relationship("User", foreign_keys=[approver_user_id])

class Location(Base):
    __tablename__ = "locations"

    id = Column(Integer, primary_key=True, index=True)
    plan_id = Column(Integer, ForeignKey("plans.id", ondelete="CASCADE"))
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"))
    name = Column(String, nullable=True)
    latitude = Column(Float)
    longitude = Column(Float)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), onupdate=func.now())

    plan = relationship("Plan", back_populates="locations")
    user = relationship("User", back_populates="locations")

class Notification(Base):
    __tablename__ = "notifications"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"))
    title = Column(String)
    content = Column(String)
    type = Column(String)  # friend_invite, plan_invite, penalty, etc.
    is_read = Column(Boolean, default=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    user = relationship("User", back_populates="notifications")

class ContentReport(Base):
    __tablename__ = "content_reports"

    id = Column(Integer, primary_key=True, index=True)
    reporter_user_id = Column(Integer, ForeignKey('users.id', ondelete='CASCADE'), nullable=False)
    reported_user_id = Column(Integer, ForeignKey('users.id', ondelete='CASCADE'), nullable=True)
    content_type = Column(String, nullable=False)  # 'penalty_request', 'plan', 'user_profile'
    content_id = Column(Integer, nullable=True)  # ID of the reported content
    reason = Column(String, nullable=False)  # 'spam', 'harassment', 'inappropriate', 'other'
    description = Column(Text, nullable=True)  # Additional details from reporter
    status = Column(String, default='pending')  # 'pending', 'reviewed', 'actioned', 'dismissed'
    admin_notes = Column(Text, nullable=True)  # Internal notes from moderators
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    reviewed_at = Column(DateTime(timezone=True), nullable=True)
    updated_at = Column(DateTime(timezone=True), onupdate=func.now())

    # Relationships
    reporter = relationship("User", foreign_keys=[reporter_user_id])
    reported_user = relationship("User", foreign_keys=[reported_user_id])

class BlockedUser(Base):
    __tablename__ = "blocked_users"

    id = Column(Integer, primary_key=True, index=True)
    blocker_user_id = Column(Integer, ForeignKey('users.id', ondelete='CASCADE'), nullable=False)
    blocked_user_id = Column(Integer, ForeignKey('users.id', ondelete='CASCADE'), nullable=False)
    reason = Column(String, nullable=True)  # Optional reason for blocking
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    # Relationships
    blocker = relationship("User", foreign_keys=[blocker_user_id])
    blocked = relationship("User", foreign_keys=[blocked_user_id])


plan_removals = Table(
    "plan_removals", Base.metadata,
    Column("plan_id", Integer, ForeignKey("plans.id", ondelete="CASCADE"), primary_key=True),
    Column("user_id", Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
)


def blocked(a, b):
    from sqlalchemy import exists
    return exists().where(
        ((BlockedUser.blocker_user_id == a) & (BlockedUser.blocked_user_id == b)) |
        ((BlockedUser.blocker_user_id == b) & (BlockedUser.blocked_user_id == a))
    )


class PlanActivity(Base):
    """Retain routing IDs for dismissal even after membership or plan deletion."""
    __tablename__ = "plan_activities"
    __table_args__ = (UniqueConstraint("owner", "installation", "plan_id", "start_time",
                                       name="uq_activity_occurrence"),)
    occurrence = Column(String, primary_key=True)
    owner = Column(Integer, nullable=False)
    installation = Column(String, nullable=False)
    plan_id = Column(Integer, nullable=False)
    start_time = Column(PlanTime, nullable=False)
    # One live slot per account. NULL releases it but preserves dismissal history.
    active_owner = Column(Integer, unique=True)
    token = Column(String)
    state = Column(JSON(none_as_null=True))
    next_check = Column(PlanTime, index=True)
