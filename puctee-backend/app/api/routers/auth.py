from datetime import UTC, datetime, timedelta
from hashlib import sha256
from secrets import token_urlsafe
from typing import Set
from uuid import uuid4

from fastapi import APIRouter, Depends, Form, HTTPException, status
from fastapi.security import OAuth2PasswordRequestForm
from jose import JWTError, jwt
from pydantic import EmailStr, TypeAdapter, ValidationError
from sqlalchemy import delete, func, select, text, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from app.core import providers
from app.core.auth import (
    create_refresh_token, create_access_token, verify_password, get_password_hash, get_current_username,
)
from app.core.config import settings
from app.db.session import get_db
from app.models import ProviderAttempt, ProviderIdentity, User as UserModel, UserTrustStats
from app.schemas import (
    Token, UserCreate, RefreshToken, ProviderChallenge, ProviderEnrollment,
    ProviderExchange, ProviderProfile, ProviderStart,
)

# TODO: Simple in-memory blacklist. Replace with Redis or DB in prod.
BLACKLISTED_REFRESH_TOKENS: Set[str] = set()

router = APIRouter()


def issue_tokens(user, sid=None):
    claims = {"sub": user.username, "uid": user.id, "sid": sid or uuid4().hex}
    return {
        "access_token": create_access_token({**claims, "kind": "access"}),
        "token_type": "bearer",
        "refresh_token": create_refresh_token({**claims, "kind": "refresh", "jti": uuid4().hex}),
    }


async def _serialize_signup(db):
    # Legacy addresses may differ in case. Serialize the short insert transaction
    # without rewriting existing rows or using session locks on pooled connections.
    if db.get_bind().dialect.name == "postgresql":
        await db.execute(text("LOCK TABLE provider_identities IN SHARE ROW EXCLUSIVE MODE"))


async def _email_used(email, db):
    return await db.scalar(select(UserModel.id).where(
        func.lower(UserModel.email) == email.lower()).limit(1)) is not None


async def _insert_user(profile, email, password_hash, db, *, identity=None):
    if await _email_used(email, db):
        if identity:
            raise HTTPException(409, "email_in_use")
        raise HTTPException(400, "Email or username already registered")
    if await db.scalar(select(UserModel.id).where(UserModel.username == profile.username)):
        if identity:
            raise HTTPException(409, "username_in_use")
        raise HTTPException(400, "Email or username already registered")
    user = UserModel(email=email, display_name=profile.display_name, username=profile.username,
                     hashed_password=password_hash, trust_stats=[UserTrustStats()])
    db.add(user)
    try:
        await db.flush()
        if identity:
            db.add(ProviderIdentity(provider=identity.provider, subject=identity.subject,
                                    user_id=user.id, encrypted_refresh=identity.encrypted_refresh))
        await db.commit()
    except IntegrityError:
        await db.rollback()
        if identity:
            raise HTTPException(409, "signup_conflict") from None
        raise HTTPException(400, "Email or username already registered") from None
    await db.refresh(user)
    return user


async def register_email(profile: UserCreate, db: AsyncSession):
    password_hash = get_password_hash(profile.password)
    await _serialize_signup(db)
    return await _insert_user(profile, profile.email, password_hash, db)


@router.post("/signup", response_model=Token)
async def signup(user: UserCreate, db: AsyncSession = Depends(get_db)):
    return issue_tokens(await register_email(user, db))


@router.post("/login/username", response_model=Token)
async def login_username(
    form_data: OAuth2PasswordRequestForm = Depends(),
    db: AsyncSession = Depends(get_db)
):
    # Get user
    result = await db.execute(
        select(UserModel).where(UserModel.username == form_data.username)
    )
    user = result.scalar_one_or_none()
    if not user or not verify_password(form_data.password, user.hashed_password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect username or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    return issue_tokens(user)
    
@router.post("/login/email", response_model=Token)
async def login_email(
    email: str = Form(...),
    password: str = Form(...),
    db: AsyncSession = Depends(get_db)
):
    # Get user
    result = await db.execute(
        select(UserModel).where(UserModel.email == email)
    )
    user = result.scalar_one_or_none()
    if not user or not verify_password(password, user.hashed_password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect username or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    return issue_tokens(user)

@router.post("/refresh", response_model=Token)
async def refresh_token(
    token_data: RefreshToken,
    db: AsyncSession = Depends(get_db)
):
    old_rt = token_data.refresh_token

    # 1) Reject if already revoked    
    if old_rt in BLACKLISTED_REFRESH_TOKENS:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Refresh token revoked")

    # 2) Decode and validate
    try:
        payload = jwt.decode(
            old_rt,
            settings.SECRET_KEY,
            algorithms=[settings.ALGORITHM]
        )
        username: str = payload.get("sub")
        if username is None:
            raise JWTError()
    except JWTError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid refresh token"
        )

    # 3) Make sure user still exists
    result = await db.execute(select(UserModel).where(UserModel.username == username))
    user = result.scalar_one_or_none()
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User not found"
        )

    # Older apps have untyped refresh tokens. Upgrade on their first refresh.
    sid = payload.get("sid")
    if (payload.get("kind") not in (None, "refresh")
            or payload.get("uid", user.id) != user.id
            or (sid and await db.scalar(text(
                "SELECT 1 FROM revoked_live_sessions WHERE sid=:sid"), {"sid": sid}))):
        raise HTTPException(status_code=401, detail="Invalid refresh token")
    BLACKLISTED_REFRESH_TOKENS.add(old_rt)
    return issue_tokens(user, sid)


@router.post("/logout")
async def logout(
    token_payload: RefreshToken,
    current_user: str = Depends(get_current_username),
    db: AsyncSession = Depends(get_db)
):
    """
    Blacklist the provided refresh token so it can no longer be used.
    """
    refresh_token = token_payload.refresh_token

    # verify the token is valid before blacklisting
    try:
        payload = jwt.decode(
            refresh_token,
            settings.SECRET_KEY,
            algorithms=[settings.ALGORITHM]
        )
        if payload.get("sub") != current_user:
            raise JWTError()
    except JWTError:
        raise HTTPException(status_code=400, detail="Invalid refresh token")

    if payload.get("kind") == "refresh" and payload.get("sid"):
        await db.execute(text("""
            INSERT INTO revoked_live_sessions (sid) VALUES (:sid) ON CONFLICT DO NOTHING
        """), {"sid": payload["sid"]})
        await db.execute(update(UserModel).where(UserModel.id == payload["uid"]).values(push_token=None, reminder_device=None))
        await db.execute(text("DELETE FROM location_shares WHERE user_id=:uid"),
                         {"uid": payload["uid"]})
        await db.commit()
    BLACKLISTED_REFRESH_TOKENS.add(refresh_token)

    return {"message": "Successfully logged out"}

@router.get("/validate-username/{username:path}")
async def validate_username(
    username: str,
    db: AsyncSession = Depends(get_db)
):
    """
    Validate if username is available
    """
    result = await db.execute(
        select(UserModel).where(UserModel.username == username)
    )
    existing_user = result.scalar_one_or_none()
    
    return {
        "available": existing_user is None,
        "message": "Username is available" if existing_user is None else "Username is already taken"
    }
    
@router.get("/validate-email/{email:path}")
async def validate_email(
    email: str,
    db: AsyncSession = Depends(get_db)
):
    """
    Validate if email address is available
    """
    try:
        email = TypeAdapter(EmailStr).validate_python(email)
    except ValidationError:
        raise HTTPException(status_code=400, detail="Invalid email format") from None

    # Compare literal addresses. A valid local part can contain SQL wildcards.
    available = not await _email_used(email, db)
    return {
        "available": available,
        "message": "Email is available" if available else "Email is already registered"
    }


def _digest(value: str) -> str:
    return sha256(value.encode()).hexdigest()


def _attempt(db, provider, *, subject=None, email=None, encrypted_refresh=None):
    secret = token_urlsafe(32)
    db.add(ProviderAttempt(
        digest=_digest(secret), provider=provider, client=providers.approved_client(provider),
        expires_at=datetime.now(UTC) + timedelta(minutes=5), subject=subject,
        email=email, encrypted_refresh=encrypted_refresh,
    ))
    return secret


@router.post("/provider/challenge", response_model=ProviderChallenge)
async def start_provider(body: ProviderStart, db: AsyncSession = Depends(get_db)):
    secret = _attempt(db, body.provider)
    await db.execute(delete(ProviderAttempt).where(ProviderAttempt.expires_at <= datetime.now(UTC)))
    await db.commit()
    # Only the nonce goes to the native provider. The caller retains the preimage.
    return {"challenge": secret, "nonce": _digest(secret)}


def _active(digest: str):
    return (ProviderAttempt.digest == digest, ProviderAttempt.expires_at > datetime.now(UTC))


async def _linked(db, provider, subject):
    return await db.scalar(select(UserModel).join(ProviderIdentity).where(
        ProviderIdentity.provider == provider, ProviderIdentity.subject == subject))


@router.post("/provider/exchange", response_model=Token | ProviderEnrollment)
async def exchange_provider(body: ProviderExchange, db: AsyncSession = Depends(get_db)):
    client = providers.approved_client(body.provider)
    nonce = _digest(body.challenge)
    where = (ProviderAttempt.subject.is_(None), ProviderAttempt.provider == body.provider,
             ProviderAttempt.client == client)
    if not await db.scalar(select(ProviderAttempt.digest).where(*_active(nonce), *where)):
        raise providers.rejected()
    await db.rollback()
    claims = await providers.verify(body.provider, body.identity_token, nonce)
    # Competing callbacks may both verify. Exactly one may consume the challenge.
    consumed = await db.scalar(delete(ProviderAttempt).where(
        *_active(nonce), *where).returning(ProviderAttempt.digest))
    if not consumed:
        raise providers.rejected()
    await db.commit()
    subject = claims["sub"]
    linked = await _linked(db, body.provider, subject)
    if linked:
        if not linked.is_active:
            raise providers.rejected()
        return issue_tokens(linked)

    email = providers.verified_email(body.provider, claims)
    if await _email_used(email, db):
        raise HTTPException(409, "email_in_use")
    await db.rollback()
    encrypted = None
    if body.provider == "apple":
        encrypted = await providers.apple_refresh(body.authorization_code, subject, nonce)
    enrollment = _attempt(db, body.provider, subject=subject, email=email, encrypted_refresh=encrypted)
    await db.commit()
    return {"enrollment": enrollment, "email": email}


@router.post("/provider/enroll", response_model=Token)
async def enroll_provider(profile: ProviderProfile, db: AsyncSession = Depends(get_db)):
    digest = _digest(profile.enrollment)
    enrolled = ProviderAttempt.subject.is_not(None)
    if not await db.scalar(select(ProviderAttempt.digest).where(*_active(digest), enrolled)):
        raise providers.rejected()
    await _serialize_signup(db)
    verified = await db.scalar(delete(ProviderAttempt).where(
        *_active(digest), enrolled).returning(ProviderAttempt))
    if not verified or providers.approved_client(verified.provider) != verified.client:
        raise providers.rejected()
    if await _linked(db, verified.provider, verified.subject):
        raise HTTPException(409, "signup_conflict")
    # Retire other in-flight enrollments too. A name collision rolls back the
    # consumption so the user can choose another handle within the same window.
    await db.execute(delete(ProviderAttempt).where(
        ProviderAttempt.provider == verified.provider, ProviderAttempt.subject == verified.subject))
    user = await _insert_user(profile, verified.email, None, db, identity=verified)
    return issue_tokens(user)
