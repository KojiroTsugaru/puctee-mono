"""Local simulator fixture. Run with python -m scripts.journey_server."""
import faulthandler
import os
import secrets
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from tempfile import TemporaryDirectory

if __name__ == "__main__":
    # Surface blocked imports or fixture creation before CI stops the server.
    print("Loading journey server dependencies")
    faulthandler.dump_traceback_later(60, repeat=True)

import uvicorn
from fastapi import FastAPI, HTTPException, Request, Depends, Response
from sqlalchemy import update
from httpx import ASGITransport, AsyncClient
from sqlalchemy.ext.asyncio import create_async_engine, async_sessionmaker

# Never import app settings with a shared DB, signing key or object store.
os.environ.update(DATABASE_URL="postgresql://localhost/unused", SECRET_KEY=secrets.token_hex(),
                  SUPABASE_URL="", SUPABASE_SECRET_KEY="", SUPABASE_SERVICE_ROLE_KEY="",
                  APPLE_CLIENT_ID="", APPLE_PRIVATE_KEY="", APPLE_TOKEN_KEY="",
                  GOOGLE_IOS_CLIENT_ID="", GOOGLE_SERVER_CLIENT_ID="",
                  APNS_AUTH_KEY="", APNS_TEAM_ID="test", APNS_AUTH_KEY_ID="test",
                  APNS_BUNDLE_ID="test", APNS_USE_SANDBOX="true")

from app.api.routers import auth, users, friends, moderation, notifications
from app.api.routers.plans import router as plans
from app.api.routers.plans.penalty import penalty_requests
from app.db.base import Base
from app.models import PenaltyApprovalRequest, Plan, UserTrustStats
from app.core.auth import get_current_username, oauth2_scheme
from app.core.storage import compress_image
from app.services.arrival.missed_arrival_worker import sweep
from app.db.session import get_db


@asynccontextmanager
async def lifespan(app):
    with TemporaryDirectory() as directory:
        images = {}

        proofs = {}

        async def store_proof(image_data, key):
            proofs[key] = image_data

        async def read_proof(key):
            return proofs[key]

        async def store_portrait(file, user_id):
            key = secrets.token_hex(16)
            images[key] = await compress_image(file)
            return f"http://127.0.0.1:18765/fixture/images/{key}"

        app.state.images = images
        original_portrait = users.store_profile_image
        users.store_profile_image = store_portrait
        original_read = penalty_requests.read_proof_image
        penalty_requests.read_proof_image = read_proof
        original_upload = penalty_requests.upload_proof_image
        penalty_requests.upload_proof_image = store_proof
        db = create_async_engine(f"sqlite+aiosqlite:///{directory}/fixture.db")
        sessions = async_sessionmaker(db, expire_on_commit=False)
        async with db.begin() as conn:
            await conn.run_sync(Base.metadata.create_all)
            await conn.exec_driver_sql("CREATE TABLE revoked_live_sessions (sid TEXT PRIMARY KEY)")
            await conn.exec_driver_sql("CREATE TABLE location_shares (user_id INTEGER NOT NULL)")

        async def session():
            async with sessions() as connection:
                yield connection

        async def counted_user(request: Request, token: str = Depends(oauth2_scheme), db=Depends(get_db)):
            username = await get_current_username(token, db)
            if request.url.path == "/api/plans/create" and username in lost_creates:
                lost_creates.remove(username)
                request.state.drop_ack = True
            counts = profile_reads.get(username)
            if counts is not None and request.url.path in counts:
                counts[request.url.path] += 1
            key = (username, request.url.path)
            scoped = (username, request.method, request.url.path)
            if scoped in fail_once:
                fail_once.remove(scoped)
                raise HTTPException(503, "Fixture unavailable")
            if key in fail_once:
                fail_once.remove(key)
                raise HTTPException(503, "Fixture unavailable")
            if key in lost_responses:
                lost_responses.remove(key)
                request.state.drop_ack = True
            return username

        app.dependency_overrides[get_current_username] = counted_user
        app.dependency_overrides[get_db] = session
        app.state.sessions = sessions
        try:
            # Exercise signup and plan creation before Uvicorn accepts /ready.
            app.state.first_fixture = await create_fixture()
            if __name__ == "__main__":
                faulthandler.cancel_dump_traceback_later()
            yield
        finally:
            users.store_profile_image = original_portrait
            penalty_requests.upload_proof_image = original_upload
            penalty_requests.read_proof_image = original_read
            await db.dispose()


app = FastAPI(lifespan=lifespan)
for path, router in [("auth", auth.router), ("users", users.router), ("friends", friends.router),
                     ("notifications", notifications.router), ("moderation", moderation.router), ("plans", plans)]:
    app.include_router(router, prefix=f"/api/{path}")


@app.get("/ready")
async def ready():
    return {"ready": True}


fail_once = set()
missing_once = set()
lost_creates = set()
lost_responses = set()
arrivals = {}
result_reads = {}
profile_reads = {}


@app.middleware("http")
async def count_submissions(request: Request, call_next):
    key = (request.method, request.url.path)
    if request.method == "GET" and request.url.path in missing_once:
        missing_once.remove(request.url.path)
        return Response(status_code=404)
    if key in fail_once:
        fail_once.remove(key)
        return Response(status_code=503)
    if request.method == "POST" and request.url.path.endswith("/arrival"):
        path = request.url.path.removesuffix("/arrival")
        arrivals[path] = arrivals.get(path, 0) + 1
    if request.method == "GET" and request.url.path.endswith("/me/arrival-result"):
        plan = request.url.path.removesuffix("/me/arrival-result")
        result_reads[plan] = result_reads.get(plan, 0) + 1
    response = await call_next(request)
    if getattr(request.state, "drop_ack", False) and response.status_code == 200:
        # The mutation committed, but the client never received its result.
        return Response(status_code=503, headers={"Connection": "close"})
    # UI interactions can finish just as Uvicorn expires an idle connection.
    # Tell URLSession to reconnect instead of racing that close on the next POST.
    response.headers["Connection"] = "close"
    return response


@app.post("/fixture/{plan_id}/fail/{action}")
async def fail_plan_action(plan_id: int, action: str):
    path = f"/api/plans/{plan_id}"
    fail_once.add({"delete": ("DELETE", path), "leave": ("DELETE", path + "/leave"),
                   "read": ("GET", path), "result": ("GET", path + "/me/arrival-result"),
                   "proof": ("POST", path + "/penalty-approval-request"),
                   "status": ("GET", path + "/me/penalty-status"),
                   "requests": ("GET", path + "/penalty-approval-requests")}[action])
    return {"scheduled": True}


@app.post("/fixture/request/{request_id}/fail/{action}")
async def fail_request_action(request_id: int, action: str):
    path = f"/api/plans/penalty-approval-requests/{request_id}"
    if action == "missing":
        missing_once.add(path)
    else:
        fail_once.add(("GET", path))
    return {"scheduled": True}


@app.post("/fixture/request/{request_id}/expire-photo")
async def expire_photo(request_id: int):
    # Compress the seven-day wait in the synthetic, loopback-only database.
    async with app.state.sessions.begin() as db:
        request = await db.get(PenaltyApprovalRequest, request_id)
        if not request or request.status != "approved" or not request.proof_key:
            raise HTTPException(404)
        request.proof_expires_at = datetime.now(timezone.utc) - timedelta(seconds=1)
        request.approved_at = request.proof_expires_at - timedelta(days=7)
    return {"expired": True}


@app.get("/fixture/images/{key}")
async def fixture_image(key: str):
    if key not in app.state.images:
        raise HTTPException(404)
    return Response(app.state.images[key], media_type="image/jpeg",
                    headers={"Cache-Control": "private, no-store"})


@app.post("/fixture/fail-account/{action}")
@app.post("/fixture/fail-account/{action}/{peer_id}")
async def fail_account_action(action: str, peer_id: int = 0, username=Depends(get_current_username)):
    paths = {"delete": ("DELETE", "/api/users/me"), "logout": ("POST", "/api/auth/logout"),
             "report": ("POST", "/api/moderation/reports"), "block": ("POST", "/api/moderation/block"),
             "unblock": ("DELETE", f"/api/moderation/block/{peer_id}"),
             "photo": ("POST", "/api/users/profile-image")}
    fail_once.add((username, *paths[action]))
    return {"scheduled": True}


@app.get("/fixture/member")
async def member_fixture():
    data = await fixture()
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
        host, guest = ({"Authorization": data[key]} for key in ("host", "guest"))
        data["hostId"] = str((await http.get("/api/users/me", headers=host)).raise_for_status().json()["id"])
        (await http.put(data["path"] + "/share", headers=host, json={"friends_only": False})).raise_for_status()
        (await http.post(data["path"] + "/join", headers=guest, json={"code": data["code"]})).raise_for_status()
    return data


@app.get("/fixture/arrival")
async def arrival_fixture():
    data = await member_fixture()
    profile_reads[data["email"].split("@")[0]] = {"/api/users/me/trust-stats": 0, "/api/friends/list": 0}
    return data


@app.post("/fixture/fail-inbox/{action}/{invite_id}")
@app.post("/fixture/fail-inbox/{action}")
async def fail_inbox_action(action: str, invite_id: int = 0, username=Depends(get_current_username)):
    paths = {"messages": "/api/notifications/notifications", "requests": "/api/friends/friend-invites/received",
             "search": "/api/users/filter", "preview": "/api/plans/preview",
             "accept": f"/api/friends/friend-invites/{invite_id}/accept",
             "decline": f"/api/friends/friend-invites/{invite_id}/decline"}
    (lost_responses if action == "accept" else fail_once).add((username, paths[action]))
    return {"scheduled": True}


@app.post("/fixture/fail-trust")
async def fail_trust(username: str = Depends(get_current_username)):
    fail_once.add((username, "/api/users/me/trust-stats"))
    return {"scheduled": True}


@app.post("/fixture/{plan_id}/pending")
async def pending_result(plan_id: int, db=Depends(get_db)):
    # The window is over. Keep the participant rows untouched until a real sweep.
    start = datetime.now(timezone.utc).replace(microsecond=0) - timedelta(seconds=61)
    await db.execute(update(Plan).where(Plan.id == plan_id).values(start_time=start))
    await db.commit()
    return {"pending": True}


@app.post("/fixture/{plan_id}/schedule")
async def schedule(plan_id: int, db=Depends(get_db)):
    # Simulate a short foreground wait without requiring location permission.
    start = datetime.now(timezone.utc).replace(microsecond=0) + timedelta(seconds=12)
    await db.execute(update(Plan).where(Plan.id == plan_id).values(start_time=start))
    await db.commit()
    return {"scheduled": True}


@app.post("/fixture/{plan_id}/expire")
async def expire(plan_id: int, db=Depends(get_db)):
    now = datetime.now(timezone.utc)
    # Respect a pending fixture's existing start time during delayed settlement.
    cutoff = now - timedelta(seconds=61)
    await db.execute(update(Plan).where(Plan.id == plan_id, Plan.start_time > cutoff)
                     .values(start_time=cutoff.replace(microsecond=0)))
    await db.commit()
    await sweep(now, app.state.sessions)
    return {"settled": True}


@app.get("/fixture/{plan_id}/submissions")
async def submissions(plan_id: int):
    path = f"/api/plans/{plan_id}"
    return {"count": arrivals.get(path, 0), "reads": result_reads.get(path, 0)}


@app.get("/fixture/profile")
async def profile_fixture(db=Depends(get_db)):
    data = await fixture()
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
        host, guest = ({"Authorization": data[key]} for key in ("host", "guest"))
        data["hostId"] = str((await http.get("/api/users/me", headers=host)).raise_for_status().json()["id"])
        endpoint = "/api/friends/friend-invites"
        sent = (await http.post(endpoint, json={"receiver_id": int(data["guestId"])},
                                headers=host)).raise_for_status().json()
        (await http.post(f"{endpoint}/{sent['id']}/accept", headers=guest)).raise_for_status()
    await db.execute(update(UserTrustStats).where(UserTrustStats.user_id == int(data["guestId"]))
                     .values(trust_level=82, total_plans=8, late_plans=2, on_time_streak=3))
    await db.commit()
    profile_reads[data["email"].split("@")[0]] = {"/api/users/me/trust-stats": 0, "/api/friends/list": 0}
    return data


@app.get("/fixture/profile/reads")
async def count_profile_reads(username: str = Depends(get_current_username)):
    return profile_reads[username]


@app.get("/fixture/schedule")
async def schedule_fixture():
    data = await fixture()
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
        for index, (days, title, place) in enumerate([
            (4, "Dinner after work", "Station"),
            (1, "Coffee after the walk", "Park West Gate"),
            (2, "Picnic in the park", "Garden"),
            (6, "Saturday ceramics", "Studio"),
        ]):
            plan = (await http.post("/api/plans/create", headers={"Authorization": data["guest"]}, json=dict(
                title=title, start_time=(datetime.now(timezone.utc) + timedelta(days=days)).isoformat(),
                location=dict(name=place, latitude=35.66, longitude=139.70 + 0.01 * index),
            ))).raise_for_status().json()
            data[f"day{days}"] = str(plan["id"])
    return data


@app.get("/fixture/history")
async def history_fixture(db=Depends(get_db)):
    data = await fixture()
    now = datetime.now(timezone.utc)
    visits = [
        ("older", "Morning walk", "下北沢駅", 8, 1.12345641, -1.23456781),
        ("park", "Art club", "上野公園", 4, 2.44444443, -1.76543212),
        ("newer", "Sunday lunch", "下北沢駅", 2, 1.12345643, -1.23456782),
    ]
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
        for key, title, name, _, latitude, longitude in visits:
            plan = (await http.post("/api/plans/create", headers={"Authorization": data["guest"]}, json=dict(
                title=title, start_time=(now + timedelta(days=1)).isoformat(),
                location=dict(name=name, latitude=latitude, longitude=longitude),
            ))).raise_for_status().json()
            data[key] = str(plan["id"])
    for key, _, _, days, *_ in visits:
        await db.execute(update(Plan).where(Plan.id == int(data[key])).values(
            status="completed", start_time=now - timedelta(days=days)))
    await db.commit()
    return data


@app.get("/fixture/editor")
async def editor_fixture(db=Depends(get_db)):
    data = await schedule_fixture()
    start = datetime.now(timezone.utc) + timedelta(minutes=25)
    await db.execute(update(Plan).where(Plan.id == int(data["day1"])).values(start_time=start))
    await db.commit()
    lost_creates.add(data["email"].split("@")[0])
    return data


@app.get("/fixture")
async def fixture():
    prepared, app.state.first_fixture = app.state.first_fixture, None
    return prepared if prepared is not None else await create_fixture()


async def create_fixture():
    suffix = secrets.token_hex(4)
    password = "Fixture1" + suffix
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
        async def register(name):
            username = name + suffix
            result = await http.post("/api/auth/signup", json=dict(
                username=username, display_name=name, email=username+"@example.com", password=password))
            return {"Authorization": "Bearer " + result.raise_for_status().json()["access_token"]}

        host = await register("alex")
        guest = await register("blair")
        guest_id = (await http.get("/api/users/me", headers=guest)).raise_for_status().json()["id"]
        title = "Lunch " + suffix
        plan = (await http.post("/api/plans/create", headers=host, json=dict(
            title=title, start_time=(datetime.now(timezone.utc)+timedelta(days=1)).isoformat(),
            location=dict(name="Park", latitude=0, longitude=0),
            penalty=dict(content="Coffee")))).raise_for_status().json()
        path = f"/api/plans/{plan['id']}"
        invite = (await http.get(path+"/share", headers=host)).raise_for_status().json()
        return dict(guestId=str(guest_id), title=title, email="blair"+suffix+"@example.com", password=password,
                    id=str(plan["id"]), code=invite["code"], path=path, host=host["Authorization"], guest=guest["Authorization"])


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=18765, access_log=False)
