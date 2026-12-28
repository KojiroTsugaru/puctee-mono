"""Local identity challenges. No requests to Apple, Google or hosted storage."""
import asyncio
import os
from contextlib import asynccontextmanager
from datetime import UTC, datetime, timedelta
from time import time
from types import SimpleNamespace
from urllib.parse import parse_qs
from uuid import uuid4

import httpx
import jwt
import pytest
from cryptography.fernet import Fernet
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from sqlalchemy import func, select, update, text
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import providers
from app.core.config import settings
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models import ProviderAttempt, ProviderIdentity, User, UserTrustStats

pytestmark = pytest.mark.asyncio
AUTH = "/api/auth/provider"


@pytest.mark.parametrize("provider", ["apple", "google"])
async def test_unconfigured_provider_rejects_sign_in(client, provider, monkeypatch):
    monkeypatch.setattr(settings, "APPLE_CLIENT_ID", "")
    monkeypatch.setattr(settings, "GOOGLE_SERVER_CLIENT_ID", "")
    response = await client.post(AUTH + "/challenge", json={"provider": provider})
    assert response.status_code == 503
    assert response.json() == {"detail": "provider_unavailable"}


def session():
    return asynccontextmanager(app.dependency_overrides[get_db])()


async def counts():
    async with session() as db:
        return [await db.scalar(select(func.count()).select_from(model))
                for model in (User, ProviderIdentity, UserTrustStats)]


@pytest.fixture(scope="module")
def signer():
    return rsa.generate_private_key(public_exponent=65537, key_size=2048)


@pytest.fixture(params=["apple", "google"])
def identity(request, monkeypatch, signer):
    provider = request.param
    apple_key = ec.generate_private_key(ec.SECP256R1())
    config = {
        "APPLE_CLIENT_ID": "app.test", "APPLE_TEAM_ID": "team", "APPLE_KEY_ID": "kid",
        "APPLE_PRIVATE_KEY": apple_key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption()).decode(),
        "APPLE_TOKEN_KEY": Fernet.generate_key().decode(),
        "GOOGLE_IOS_CLIENT_ID": "ios", "GOOGLE_SERVER_CLIENT_ID": "server",
    }
    for key, value in config.items():
        monkeypatch.setattr(settings, key, value)
    key = jwt.algorithms.RSAAlgorithm.to_jwk(signer.public_key(), as_dict=True)
    key.update(kid="server", alg="RS256", use="sig")

    def local_keys(client):
        assert client.uri == providers.KEYS[provider]
        return {"keys": [key]}

    monkeypatch.setattr(jwt.PyJWKClient, "fetch_data", local_keys)
    apple = provider == "apple"
    fixture = SimpleNamespace(
        provider=provider, revoked=0, code_result=None, revoke_failure=False,
        address="alex@privaterelay.appleid.com" if apple else "alex@example.com",
    )

    def endpoint(request):
        assert request.url.host == "appleid.apple.com"
        form = parse_qs(request.content.decode())
        assert form["client_id"] == ["app.test"]
        jwt.decode(form["client_secret"][0], apple_key.public_key(), algorithms=["ES256"],
                   issuer="team", audience=providers.APPLE, subject="app.test")
        if request.url.path == "/auth/token":
            assert form["grant_type"] == ["authorization_code"]
            if form["code"] != ["temporary"]:
                return httpx.Response(400, json={"error": "invalid_grant"})
            return httpx.Response(200, json={"id_token": fixture.code_result,
                                            "refresh_token": "local-only"})
        assert request.url.path == "/auth/revoke" and form["token"] == ["local-only"]
        fixture.revoked += 1
        return httpx.Response(503 if fixture.revoke_failure else 200)

    original_client = httpx.AsyncClient
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: original_client(
        transport=httpx.MockTransport(endpoint), **kw))

    async def request_for(client, **overrides):
        start = await client.post(AUTH + "/challenge", json={"provider": provider})
        assert start.status_code == 200
        challenge = start.json()
        now = int(time())
        claims = dict(iss=providers.APPLE if apple else providers.GOOGLE,
                      aud="app.test" if apple else "server", iat=now, exp=now + 600,
                      sub="subject", nonce=challenge["nonce"], email=fixture.address,
                      email_verified="true" if apple else True)
        if not apple:
            claims.update(azp="ios")
        claims.update(overrides)
        claims = {k: v for k, v in claims.items() if v is not None}
        token = jwt.encode(claims, signer, algorithm="RS256", headers={"kid": "server"})
        fixture.code_result = token
        return dict(provider=provider, challenge=challenge["challenge"],
                    identity_token=token, authorization_code="temporary" if apple else None)
    fixture.request = request_for
    return fixture


async def exchange(client, identity, **claims):
    return await client.post(AUTH + "/exchange", json=await identity.request(client, **claims))


async def enroll(client, pending, **updates):
    fields = dict(username="owner", display_name="Owner", enrollment=pending.json()["enrollment"])
    fields.update(updates)
    return await client.post(AUTH + "/enroll", json=fields)


async def test_enroll_once_return_without_profile_and_delete(client, identity):
    before = await counts()
    body = await identity.request(client)
    pending = await client.post(AUTH + "/exchange", json=body)
    assert pending.status_code == 200
    assert set(pending.json()) == {"enrollment", "email"}
    assert pending.json()["email"] == identity.address
    assert (await client.post(AUTH + "/exchange", json=body)).status_code == 401
    assert (await enroll(client, pending, email="forged@example.com")).status_code == 422
    assert (await enroll(client, pending, username=" ")).status_code == 422
    assert await counts() == before
    created = await enroll(client, pending)
    assert created.status_code == 200
    assert set(created.json()) == {"access_token", "token_type", "refresh_token"}
    assert (await enroll(client, pending)).status_code == 401
    assert await counts() == [n + 1 for n in before]
    async with session() as db:
        user = await db.scalar(select(User).where(User.username == "owner"))
        assert user.hashed_password is None
        linked = await db.scalar(select(ProviderIdentity).where(ProviderIdentity.user_id == user.id))
        assert linked.provider == identity.provider and linked.subject == "subject"
        if identity.provider == "apple":
            assert linked.encrypted_refresh and linked.encrypted_refresh != "local-only"
    for path in ("auth/login/email", "auth/login/username", "users/token"):
        denied = await client.post("/api/" + path, data={
            "username": "owner", "email": identity.address, "password": "Testpass1"})
        assert denied.status_code == 401

    signed_in = await exchange(client, identity, email=None, email_verified=None, name=None)
    assert signed_in.status_code == 200 and set(signed_in.json()) == set(created.json())
    restored = await client.post("/api/auth/refresh", json={"refresh_token": signed_in.json()["refresh_token"]})
    assert restored.status_code == 200
    headers = {"Authorization": "Bearer " + restored.json()["access_token"]}
    me = await client.get("/api/users/me", headers=headers)
    assert me.json()["email"] == identity.address and me.json()["display_name"] == "Owner"
    assert me.json()["id"] == user.id
    changed = await client.put("/api/users/me", headers=headers, json={"email": "other@example.com"})
    assert changed.status_code == 409
    assert (await client.delete("/api/users/me", headers=headers)).status_code == 200
    assert identity.revoked == (1 if identity.provider == "apple" else 0)
    assert await counts() == before
    assert (await client.get("/api/users/me", headers=headers)).status_code == 401
    assert (await exchange(client, identity, email=None)).status_code == 422


async def test_failed_enrollment_and_collision_do_not_link(client, registered, identity):
    before = await counts()
    for changes in ({"email": None}, {"email": "invalid"}, {"email_verified": False},
                    {"email_verified": None}, {"email_verified": 1}, {"email_verified": "false"}):
        denied = await exchange(client, identity, **changes)
        assert denied.status_code == 422 and denied.json()["detail"] == "verified_email_required"
    collision = await exchange(client, identity, email="TEST@example.com")
    assert collision.status_code == 409 and collision.json()["detail"] == "email_in_use"
    pending = await exchange(client, identity)
    assert pending.status_code == 200
    duplicate = await enroll(client, pending, username="testuser")
    assert duplicate.status_code == 409 and duplicate.json()["detail"] == "username_in_use"
    assert await counts() == before
    assert (await client.get("/api/users/me")).json()["username"] == "testuser"
    assert (await enroll(client, pending, username="available")).status_code == 200
    assert await counts() == [n + 1 for n in before]


async def test_provider_claims_and_binding(client, identity, signer):
    before = await counts()
    invalid = [
        {"iss": "invalid"}, {"iss": None}, {"aud": "different"}, {"aud": None},
        {"exp": int(time()) - 1}, {"iat": None}, {"exp": None}, {"sub": 123},
        {"sub": None}, {"sub": " "}, {"nonce": "wrong"}, {"nonce": None},
    ]
    if identity.provider == "google":
        invalid += [{"azp": None}, {"azp": "another-ios-client"}]
    for changes in invalid:
        assert (await exchange(client, identity, **changes)).status_code == 401, list(changes)
    first = await identity.request(client)
    second = await identity.request(client)
    first["identity_token"] = second["identity_token"]
    assert (await client.post(AUTH + "/exchange", json=first)).status_code == 401
    second["identity_token"] = "invalid"
    assert (await client.post(AUTH + "/exchange", json=second)).status_code == 401
    wrong = await identity.request(client)
    wrong["provider"] = "google" if identity.provider == "apple" else "apple"
    assert (await client.post(AUTH + "/exchange", json=wrong)).status_code == 401
    if identity.provider == "apple":
        original = await identity.request(client)
        await identity.request(client, sub="another-person")
        assert (await client.post(AUTH + "/exchange", json=original)).status_code == 401
        original = await identity.request(client)
        original["authorization_code"] = "invalid"
        assert (await client.post(AUTH + "/exchange", json=original)).status_code == 401
    wrong_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    fresh = await identity.request(client)
    claims = jwt.decode(fresh["identity_token"], options={"verify_signature": False})
    fresh["identity_token"] = jwt.encode(claims, signer, algorithm="RS256", headers={"kid": "unknown"})
    assert (await client.post(AUTH + "/exchange", json=fresh)).status_code == 401
    fresh["identity_token"] = jwt.encode(claims, wrong_key, algorithm="RS256", headers={"kid": "server"})
    assert (await client.post(AUTH + "/exchange", json=fresh)).status_code == 401
    assert await counts() == before


async def test_cancel_expiry_and_interrupted_signup(client, identity):
    before = await counts()
    cancelled = await identity.request(client)
    pending = await exchange(client, identity)
    async with session() as db:
        await db.execute(update(ProviderAttempt).values(expires_at=datetime.now(UTC) - timedelta(seconds=1)))
        await db.commit()
    assert (await client.post(AUTH + "/exchange", json=cancelled)).status_code == 401
    assert (await enroll(client, pending)).status_code == 401
    assert await counts() == before
    pending = await exchange(client, identity)
    competing = await client.post("/api/auth/signup", json=dict(
        email=identity.address, username="existing", display_name="Existing", password="Testpass1"))
    assert competing.status_code == 200
    assert (await enroll(client, pending)).status_code == 409
    assert await counts() == [before[0] + 1, before[1], before[2] + 1]


async def test_disabled_during_enrollment(client, identity, monkeypatch):
    before = await counts()
    pending = await exchange(client, identity)
    if identity.provider == "apple":
        monkeypatch.setattr(settings, "APPLE_CLIENT_ID", "other")
    else:
        monkeypatch.setattr(settings, "GOOGLE_IOS_CLIENT_ID", "other")
    assert (await enroll(client, pending)).status_code == 401
    assert await counts() == before


@pytest.mark.parametrize("identity", ["apple"], indirect=True)
async def test_revocation_outage_does_not_prevent_deletion(client, identity):
    before = await counts()
    created = await enroll(client, await exchange(client, identity))
    identity.revoke_failure = True
    headers = {"Authorization": "Bearer " + created.json()["access_token"]}
    deleted = await client.delete("/api/users/me", headers=headers)
    assert deleted.status_code == 200 and deleted.json()["manual_revocation"] == "apple"
    assert identity.revoked == 1
    assert await counts() == before


async def test_simultaneous_callbacks_and_enrollments(client, identity, tmp_path, monkeypatch):
    # Independent HTTP transactions, isolated from the shared savepoint fixture.
    url = os.getenv("MIGRATED_TEST_DB") or f"sqlite+aiosqlite:///{tmp_path}/race.sqlite"
    schema = "signup_" + uuid4().hex if url.startswith("postgresql") else None
    engine = create_async_engine(url).execution_options(schema_translate_map={None: schema})
    factory = async_sessionmaker(engine, expire_on_commit=False)

    async def independent():
        async with factory() as db:
            yield db

    monkeypatch.setitem(app.dependency_overrides, get_db, independent)
    try:
        async with engine.begin() as db:
            if schema:
                await db.execute(text(f"CREATE SCHEMA {schema}"))
            await db.run_sync(Base.metadata.create_all)
        payload = await identity.request(client)
        callbacks = await asyncio.gather(*(client.post(AUTH + "/exchange", json=payload)
                                           for _ in range(2)))
        assert sorted(r.status_code for r in callbacks) == [200, 401]
        first = next(r for r in callbacks if r.status_code == 200)
        second = await exchange(client, identity)
        results = await asyncio.gather(enroll(client, first), enroll(client, second, username="second"))
        assert sorted(r.status_code for r in results) == [200, 401]
        assert await counts() == [1, 1, 1]
    finally:
        if schema:
            async with engine.begin() as db:
                await db.execute(text(f"DROP SCHEMA {schema} CASCADE"))
        await engine.dispose()
