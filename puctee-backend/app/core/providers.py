"""Identity-provider boundary. Only signed provider claims can name an account."""
from datetime import UTC, datetime, timedelta
from functools import lru_cache
from secrets import compare_digest

import httpx
import jwt
from anyio import to_thread
from cryptography.fernet import Fernet, InvalidToken
from fastapi import HTTPException
from pydantic import EmailStr, TypeAdapter, ValidationError

from app.core.config import settings
from app.schemas import Provider

APPLE = "https://appleid.apple.com"
GOOGLE = "https://accounts.google.com"
KEYS = {"apple": APPLE + "/auth/keys", "google": "https://www.googleapis.com/oauth2/v3/certs"}


def unavailable():
    return HTTPException(503, "provider_unavailable")


def rejected():
    return HTTPException(401, "invalid_provider_credential")


def approved_client(provider: Provider) -> str:
    """Bind the challenge and the enrollment to this deployment's exact clients."""
    if provider == "apple":
        if not all((settings.APPLE_CLIENT_ID, settings.APPLE_TEAM_ID, settings.APPLE_KEY_ID,
                    settings.APPLE_PRIVATE_KEY, settings.APPLE_TOKEN_KEY)):
            raise unavailable()
        return settings.APPLE_CLIENT_ID
    if not settings.GOOGLE_IOS_CLIENT_ID or not settings.GOOGLE_SERVER_CLIENT_ID:
        raise unavailable()
    return settings.GOOGLE_IOS_CLIENT_ID + ":" + settings.GOOGLE_SERVER_CLIENT_ID


@lru_cache(maxsize=2)
def _keys(provider):
    return jwt.PyJWKClient(KEYS[provider], timeout=5)


def _decode(provider: Provider, token: str, nonce: str | None) -> dict:
    approved_client(provider)
    apple = provider == "apple"
    try:
        header = jwt.get_unverified_header(token)
        if header.get("alg") != "RS256" or not isinstance(header.get("kid"), str) or not header["kid"]:
            raise rejected()
        key = _keys(provider).get_signing_key(header["kid"])
        claims = jwt.decode(
            token, key, algorithms=["RS256"],
            issuer=APPLE if apple else (GOOGLE, "accounts.google.com"),
            audience=settings.APPLE_CLIENT_ID if apple else settings.GOOGLE_SERVER_CLIENT_ID,
            options={"require": ["iss", "aud", "exp", "iat", "sub"], "strict_aud": True},
        )
    except jwt.exceptions.PyJWKClientConnectionError:
        raise unavailable() from None
    except (jwt.PyJWTError, ValueError, TypeError, OverflowError):
        raise rejected() from None

    subject = claims["sub"]
    if (not isinstance(subject, str) or not 1 <= len(subject) <= 255
            or not subject.isascii() or not subject.isprintable() or subject != subject.strip()
            or type(claims["exp"]) is not int or type(claims["iat"]) is not int):
        raise rejected()
    if not apple and claims.get("azp") != settings.GOOGLE_IOS_CLIENT_ID:
        raise rejected()
    if nonce is not None:
        actual = claims.get("nonce")
        if not isinstance(actual, str) or not actual.isascii() or not compare_digest(actual, nonce):
            raise rejected()
    return claims


async def verify(provider: Provider, token: str, nonce: str) -> dict:
    # The library caches keys and refreshes them on rotation. Keep I/O off the event loop.
    return await to_thread.run_sync(_decode, provider, token, nonce)


def verified_email(provider: Provider, claims: dict) -> str:
    flag = claims.get("email_verified")
    if flag is True or (provider == "apple" and flag == "true"):
        try:
            return TypeAdapter(EmailStr).validate_python(claims.get("email"))
        except ValidationError:
            pass
    raise HTTPException(422, "verified_email_required")


def _apple_secret() -> str:
    now = datetime.now(UTC)
    try:
        return jwt.encode(
            {"iss": settings.APPLE_TEAM_ID, "sub": settings.APPLE_CLIENT_ID, "aud": APPLE,
             "iat": now, "exp": now + timedelta(minutes=5)},
            settings.APPLE_PRIVATE_KEY.replace("\\n", "\n"), algorithm="ES256",
            headers={"kid": settings.APPLE_KEY_ID},
        )
    except (ValueError, TypeError, jwt.PyJWTError):
        raise unavailable() from None


def _cipher() -> Fernet:
    try:
        return Fernet(settings.APPLE_TOKEN_KEY)
    except ValueError:
        raise unavailable() from None


async def _apple_request(endpoint: str, **data) -> dict:
    data.update(client_id=settings.APPLE_CLIENT_ID, client_secret=_apple_secret())
    try:
        async with httpx.AsyncClient(timeout=6) as client:
            response = await client.post(APPLE + "/auth/" + endpoint, data=data)
        if response.status_code == 400 and response.json().get("error") == "invalid_grant":
            raise rejected()
        response.raise_for_status()
        result = response.json() if response.content else {}
        if not isinstance(result, dict):
            raise unavailable()
        return result
    except (httpx.HTTPError, ValueError, AttributeError):
        raise unavailable() from None


async def apple_refresh(code: str | None, subject: str, nonce: str) -> str:
    if not code:
        raise rejected()
    cipher = _cipher()
    tokens = await _apple_request("token", grant_type="authorization_code", code=code)
    token, refresh = tokens.get("id_token"), tokens.get("refresh_token")
    if not token or not isinstance(refresh, str) or not refresh:
        raise rejected()
    claims = await to_thread.run_sync(_decode, "apple", token, None)
    if claims["sub"] != subject or claims.get("nonce", nonce) != nonce:
        raise rejected()
    return cipher.encrypt(refresh.encode()).decode()


async def revoke_apple(encrypted_refresh: str) -> bool:
    """Deletion must still succeed if the provider is unreachable. Tell the owner."""
    try:
        approved_client("apple")
        token = _cipher().decrypt(encrypted_refresh.encode()).decode()
        await _apple_request("revoke", token=token, token_type_hint="refresh_token")
        return True
    except (InvalidToken, HTTPException, ValueError):
        return False
