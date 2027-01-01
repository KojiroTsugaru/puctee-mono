from uuid import UUID
from pydantic import BaseModel, EmailStr, Field
from typing import Annotated, Optional, List, Dict, Any, Literal
from datetime import datetime, timezone
from pydantic import AfterValidator, computed_field, field_serializer, field_validator, AwareDatetime
import re
from app.core.content_filter import filter_user_input
# Base schemas
class UserBase(BaseModel):
    email: EmailStr
    display_name: str
    username: str
    profile_image_url: Optional[str] = None

class RegistrationName(BaseModel):
    username: str
    display_name: str

    @field_validator("username", "display_name")
    @classmethod
    def nonempty(cls, value):
        if not value.strip():
            raise ValueError("Name is required")
        return checked_text(value, 100)


class UserCreate(UserBase, RegistrationName):
    password: str = Field(min_length=8)

    @field_validator("password")
    @classmethod
    def password_rules(cls, value):
        if not all(re.search(pattern, value) for pattern in ("[A-Z]", "[a-z]", "[0-9]")):
            raise ValueError("Include uppercase and lowercase letters and a digit")
        return value


Provider = Literal["apple", "google"]


class ProviderStart(BaseModel, extra="forbid"):
    provider: Provider


class ProviderChallenge(BaseModel):
    challenge: str
    nonce: str


class ProviderExchange(ProviderStart):
    challenge: str = Field(min_length=1, max_length=128)
    identity_token: str = Field(min_length=1, max_length=16384)
    authorization_code: str | None = Field(default=None, min_length=1, max_length=4096)


class ProviderEnrollment(BaseModel):
    enrollment: str
    email: EmailStr


class ProviderProfile(RegistrationName, extra="forbid"):
    enrollment: str = Field(min_length=1, max_length=128)


class UserUpdate(BaseModel):
    @field_validator("username", "display_name")
    @classmethod
    def validate_name(cls, value):
        return checked_text(value or "", 100)

    email: Optional[EmailStr] = None
    display_name: Optional[str] = None
    username: Optional[str] = None
    push_token: Optional[str] = None

class ProfileFields(BaseModel):
    id: int
    display_name: str
    username: str
    profile_image_url: Optional[str] = None
    is_active: bool
    created_at: datetime
    updated_at: Optional[datetime] = None

    model_config = {"from_attributes": True}


class AccountResponse(ProfileFields):
    email: EmailStr


class PublicUserResponse(ProfileFields):
    # Older clients require a string. Never copy the address from the ORM
    # object into the public projection, including nested plan participants.
    @computed_field
    @property
    def email(self) -> Literal[""]:
        return ""


# Auth schemas
class Token(BaseModel):
    access_token: str
    token_type: str
    refresh_token: str

class TokenData(BaseModel):
    username: Optional[str] = None

class RefreshToken(BaseModel):
    refresh_token: str

# Friend schemas
class FriendInviteBase(BaseModel):
    receiver_id: int

class FriendInviteCreate(FriendInviteBase):
    pass

class FriendInvite(FriendInviteBase):
    @field_validator("created_at")
    @classmethod
    def utc_timestamp(cls, value):
        return value if value.tzinfo else value.replace(tzinfo=timezone.utc)

    id: int
    sender_id: int
    status: str
    created_at: datetime
    updated_at: Optional[datetime] = None

    class Config:
        from_attributes = True


class ReceivedFriendInvite(FriendInvite):
    sender: PublicUserResponse


# Penalty schemas
class PenaltyBase(BaseModel):
    content: str

class PenaltyCreate(PenaltyBase):
    @field_validator("content")
    @classmethod
    def valid_content(cls, value):
        return checked_text(value, 500)

class Penalty(PenaltyBase):
    id: int
    plan_id: int
    user_id: int
    created_at: datetime
    updated_at: Optional[datetime] = None

    class Config:
        from_attributes = True
        
# Location schemas
class LocationBase(BaseModel):
    name: str
    latitude: float
    longitude: float

class LocationCreate(LocationBase):
    name: str = Field(pattern=r"\S")
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)

class Location(LocationBase):
    id: int
    plan_id: int
    user_id: int

    class Config:
        from_attributes = True
        
class ArrivalReminder(BaseModel):
    plan_id: int
    user_id: int
    title: str
    start_time: datetime


class LocationCheck(BaseModel):
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    
    class Config:
        from_attributes = True
        
class LocationCheckResponse(BaseModel):
    is_arrived: bool
    distance: Optional[float]
    prev_trust_level: float
    new_trust_level: float
    
    class Config:
        from_attributes = True
    
# Plan schemas
class PlanBase(BaseModel):
    title: str
    start_time: datetime

class PlanInput(PlanBase):
    start_time: AwareDatetime

    @field_validator("start_time")
    @classmethod
    def future(cls, value):
        value = value.astimezone(timezone.utc).replace(microsecond=0)
        if value <= datetime.now(timezone.utc):
            raise ValueError("Choose a future start time")
        return value

    @field_validator("title")
    @classmethod
    def valid_title(cls, value):
        return checked_text(value, 200)


def checked_text(value, limit):
    valid, text, error = filter_user_input(value.strip(), max_length=limit)
    if not valid or not text.strip():
        raise ValueError(error or "Text required")
    return text


class PlanCreate(PlanInput):
    friends_only: bool = True
    request_id: UUID | None = None
    penalty: Optional[PenaltyCreate] = None
    location: LocationCreate

class PlanUpdate(PlanInput):
    status: Optional[Literal["upcoming", "cancelled"]] = None
    penalty: Optional[PenaltyCreate] = None
    location: LocationCreate

class Plan(PlanBase):
    id: int
    status: str
    created_at: datetime
    updated_at: Optional[datetime] = None
    participants: List[PublicUserResponse] = []
    locations: List[Location] = []
    host_id: Optional[int] = None
    penalties: List[Penalty] = []

    model_config = {"from_attributes": True}

    @field_serializer("created_at", "updated_at", "start_time", when_used="json-unless-none")
    def iso_seconds(self, value: datetime) -> str:
        return value.strftime("%Y-%m-%dT%H:%M:%SZ")



class PlanListItem(Plan):
    viewer_penalty_status: str
    pending_review_ids: list[int]
    arrival_enabled: bool


class NotificationBase(BaseModel):
    title: str
    content: str
    data: Optional[Dict[str, Any]] = None

class NotificationCreate(NotificationBase):
    user_id: int

class NotificationResponse(NotificationBase):
    id: int
    user_id: int
    is_read: bool

    class Config:
        from_attributes = True

# SQLite returns offset-less UTC values for the same columns PostgreSQL
# returns with offsets. iOS requires an explicit timezone on proof and moderation dates.
UTCDate = Annotated[datetime, AfterValidator(
    lambda value: value if value.tzinfo else value.replace(tzinfo=timezone.utc)
)]


# Penalty Status Schemas
class PenaltyStatusUpdate(BaseModel):
    plan_id: int
    user_id: int
    penalty_status: Literal['none', 'required', 'pendingApproval', 'completed', 'exempted']

class PenaltyStatusResponse(BaseModel):
    plan_id: int
    user_id: int
    penalty_status: str
    penalty_completed_at: Optional[UTCDate] = None

    class Config:
        from_attributes = True

# Penalty Approval Request Schemas
class PenaltyApprovalRequestCreate(BaseModel):
    comment: Optional[str] = None
    proof_image_data: Optional[str] = Field(default=None, max_length=14_000_000)

class PenaltyApprovalRequestResponse(BaseModel):
    id: int
    plan_id: int
    penalty_user_id: int
    penalty_name: Optional[str] = None
    comment: Optional[str] = None
    has_proof_image: bool = False
    proof_expires_at: Optional[UTCDate] = None
    status: str
    approver_user_id: Optional[int] = None
    approved_at: Optional[UTCDate] = None
    created_at: UTCDate
    updated_at: Optional[UTCDate] = None

    class Config:
        from_attributes = True

class PenaltyApprovalStatus(BaseModel):
    plan_id: int
    penalty_user_id: int
    has_approval: bool
    approver_user_id: Optional[int] = None
    approved_at: Optional[UTCDate] = None

class PushTokenUpdate(BaseModel):
    push_token: str
    installation: UUID | None = None
    
    class Config:
        from_attributes = True

class ReminderSchedule(BaseModel):
    recipient_id: int
    installation: UUID
    starts: dict[int, int] = Field(max_length=128)


class UserTrustStatsResponse(BaseModel):
    id: Optional[int] = None
    userId: Optional[int] = None
    total_plans: int
    late_plans: int
    on_time_streak: int
    best_on_time_streak: int
    last_arrival_status: Optional[str]
    trust_level: float

    class Config:
        from_attributes = True
        
class ProfileImageResponse(BaseModel):
    message: str
    url: str
    
    class Config:
        from_attributes = True
        
class PlanListRequest(BaseModel):
    skip: int = 0
    limit: int = 20
    plan_status: List[str] = ["upcoming", "ongoing", "completed", "cancelled"]

# WebSocket Schemas
class LocationShareMessage(BaseModel):
    user_id: int
    display_name: str
    profile_image_url: Optional[str] = None
    latitude: float
    longitude: float

class WebSocketErrorResponse(BaseModel):
    error: str
    code: Optional[str] = None

class LocationUpdateRequest(BaseModel):
    latitude: float
    longitude: float
    name: Optional[str] = None

# Location Validation Schemas
class LocationShareValidationRequest(BaseModel):
    plan_id: int
    user_id: int

class UserInfo(BaseModel):
    user_id: int
    display_name: str
    profile_image_url: Optional[str] = None

class LocationShareValidationResponse(BaseModel):
    valid: bool
    user_info: Optional[UserInfo] = None
    error: Optional[str] = None

# Content Moderation Schemas
class ContentReportCreate(BaseModel):
    reported_user_id: Optional[int] = None
    content_type: Literal['penalty_request', 'plan', 'user_profile']
    content_id: Optional[int] = None
    reason: Literal['spam', 'harassment', 'inappropriate', 'hate_speech', 'violence', 'other']
    description: Optional[str] = None

class ContentReportResponse(BaseModel):
    id: int
    reporter_user_id: int
    reported_user_id: Optional[int] = None
    content_type: str
    content_id: Optional[int] = None
    reason: str
    description: Optional[str] = None
    status: str
    created_at: UTCDate
    reviewed_at: Optional[UTCDate] = None

    class Config:
        from_attributes = True

class BlockUserCreate(BaseModel):
    blocked_user_id: int
    reason: Optional[str] = None

class BlockedUserResponse(BaseModel):
    id: int
    blocker_user_id: int
    blocked_user_id: int
    reason: Optional[str] = None
    created_at: UTCDate

    class Config:
        from_attributes = True


class PlanActivityRegistration(BaseModel):
    recipient_id: int
    installation: UUID
    occurrence: UUID | None = None
    token: str | None = Field(None, pattern=r"^(?:[0-9a-f]{2}){16,512}$")
