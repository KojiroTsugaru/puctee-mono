"""Multi-account HTTP journeys using the isolated database in conftest."""
from datetime import datetime, timedelta, timezone

import pytest
import pytest_asyncio

from app.api.routers.plans import arrival

pytestmark = pytest.mark.asyncio
FRIENDS = "/api/friends/friend-invites"
PLANS = "/api/plans"


def bearer(tokens):
    return {"Authorization": "Bearer " + tokens["access_token"]}


async def call(client, actor, method, path, expected=200, **kwargs):
    response = await client.request(method, path, headers=actor, **kwargs)
    assert response.status_code == expected, (method, path, response.text)
    if response.content:
        return response.json()


@pytest_asyncio.fixture
async def pair(client):
    actors = []
    for name in ("alex", "blair"):
        tokens = await call(client, {}, "POST", "/api/auth/signup", json={
            "username": name, "display_name": name.title(),
            "email": f"{name}@example.com", "password": "Testpass1",
        })
        actor = bearer(tokens)
        profile = await call(client, actor, "GET", "/api/users/me")
        assert profile["username"] == name
        actors.append((actor, profile["id"]))
    return actors


async def test_email_session(client, registered):
    tokens = await call(client, {}, "POST", "/api/auth/login/email", data={
        "email": "test@example.com", "password": "Testpass1",
    })
    rotated = await call(client, {}, "POST", "/api/auth/refresh",
                         json={"refresh_token": tokens["refresh_token"]})
    actor = bearer(rotated)
    assert (await call(client, actor, "GET", "/api/users/me"))["username"] == "testuser"
    payload = {"refresh_token": rotated["refresh_token"]}
    await call(client, actor, "POST", "/api/auth/logout", json=payload)
    await call(client, {}, "POST", "/api/auth/refresh", 401, json=payload)
    await call(client, actor, "GET", "/api/users/me", 401)


async def test_friend_lifecycle(client, pair):
    (a, aid), (b, bid) = pair
    for decision in ("decline", "accept"):
        invite = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
        path = f"{FRIENDS}/{invite['id']}/{decision}"
        await call(client, a, "POST", FRIENDS, 400, json={"receiver_id": bid})
        await call(client, a, "POST", path, 404)
        for actor, box in ((a, "sent"), (b, "received")):
            pending = await call(client, actor, "GET", f"{FRIENDS}/{box}")
            assert [item["id"] for item in pending] == [invite["id"]]
        await call(client, b, "POST", path)
        await call(client, b, "POST", path, 404)
        for actor, box, other in ((a, "sent", bid), (b, "received", aid)):
            assert await call(client, actor, "GET", f"{FRIENDS}/{box}") == []
            friends = await call(client, actor, "GET", "/api/friends/list")
            assert [f["id"] for f in friends] == ([other] if decision == "accept" else [])
    await call(client, b, "DELETE", f"/api/friends/{aid}")
    for actor in (a, b):
        assert await call(client, actor, "GET", "/api/friends/list") == []


async def meetup(client, pair, monkeypatch, decision="accepted", solo=False):
    (a, aid), (b, bid) = pair
    start = datetime.now(timezone.utc).replace(microsecond=0) + timedelta(days=1)
    plan = await call(client, a, "POST", PLANS + "/create", json={
        "title": "Lunch", "start_time": start.isoformat(),
        "location": {"name": "Park", "latitude": 0, "longitude": 0},
        "penalty": {"content": "Coffee"},
    })
    path = f"{PLANS}/{plan['id']}"
    assert [p["id"] for p in plan["participants"]] == [aid]
    if not solo:
        invitation = await call(client, a, "PUT", path + "/share", json={"friends_only": False})
        credential = {"code": invitation["code"]}
        await call(client, b, "POST", PLANS + "/preview", json=credential)
        if decision == "accepted":
            await call(client, b, "POST", path + "/join", json=credential)

    class CheckInClock:
        @staticmethod
        def now(tz):
            return start.astimezone(tz)

    monkeypatch.setattr(arrival, "datetime", CheckInClock)
    return path


async def test_rejected_plan(client, pair, monkeypatch):
    path = await meetup(client, pair, monkeypatch, "rejected")
    b, _ = pair[1]
    await call(client, b, "GET", path, 404)
    await call(client, b, "POST", path + "/arrival", 403)
    assert await call(client, b, "GET", PLANS + "/arrival-reminders") == []


async def penalty(client, actor, path):
    return (await call(client, actor, "GET", path + "/me/penalty-status"))["penalty_status"]


@pytest_asyncio.fixture
async def pending(client, pair, monkeypatch):
    path = await meetup(client, pair, monkeypatch)
    (a, aid), (b, bid) = pair
    plan = await call(client, b, "GET", path)
    assert {p["id"] for p in plan["participants"]} == {aid, bid}
    for actor, lat, arrived in ((a, 0, True), (b, 1, False)):
        result = await call(client, actor, "POST", path + "/arrival",
                            json={"latitude": lat, "longitude": 0})
        assert result["is_arrived"] is arrived
        assert await call(client, actor, "POST", path + "/arrival") == result
        stats = await call(client, actor, "GET", "/api/users/me/trust-stats")
        assert (stats["total_plans"], stats["late_plans"]) == (1, int(not arrived))
        assert await penalty(client, actor, path) == ("none" if arrived else "required")
    submit = path + "/penalty-approval-request"
    await call(client, a, "POST", submit, 400, json={})
    request = await call(client, b, "POST", submit, json={"comment": "Coffee delivered"})
    assert request["status"] == "pending"
    assert await penalty(client, b, path) == "pendingApproval"
    await call(client, b, "POST", submit, 400, json={})
    reviews = await call(client, a, "GET", submit + "s")
    assert reviews[0]["penalty_name"] == "Coffee"
    assert [(r["id"], r["comment"]) for r in reviews] == [(request["id"], "Coffee delivered")]
    return path, request["id"]


async def test_decline_and_resubmit(client, pair, pending):
    path, rid = pending
    (a, _), (b, _) = pair
    decline = f"{path}/penalty-decline/{rid}"
    await call(client, a, "POST", decline)
    assert await penalty(client, b, path) == "required"
    await call(client, a, "POST", decline, 400)
    retry = await call(client, b, "POST", path + "/penalty-approval-request", json={})
    assert retry["id"] != rid and retry["status"] == "pending"
    for actor in (a, b):
        items = await client.get(path + "/penalty-approval-requests", headers=actor)
        assert [row["id"] for row in items.json()] == [retry["id"], rid]
        assert items.headers.get("cache-control") == "private, no-store"


async def test_peer_approval(client, pair, pending):
    path, rid = pending
    (a, aid), (b, _) = pair
    approve = f"{path}/penalty-approval/{rid}"
    await call(client, b, "POST", approve, 403)
    await call(client, b, "POST", f"{path}/penalty-decline/{rid}", 403)
    review = await call(client, a, "POST", approve)
    assert review["status"] == "approved" and review["approver_user_id"] == aid
    assert await penalty(client, b, path) == "completed"
    await call(client, a, "POST", approve, 400)


async def test_solo_completion(client, pair, monkeypatch):
    path = await meetup(client, pair, monkeypatch, solo=True)
    a, _ = pair[0]
    await call(client, a, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    assert await penalty(client, a, path) == "required"
    review = await call(client, a, "POST", path + "/penalty-approval-request-solo", json={})
    assert review["status"] == "approved"
    assert await penalty(client, a, path) == "completed"


async def test_report_and_block(client, pair):
    (a, aid), (b, bid) = pair
    base = "/api/moderation"
    report = {"reported_user_id": bid, "content_type": "user_profile",
              "content_id": bid, "reason": "spam"}
    created = await call(client, a, "POST", base + "/reports", 201, json=report)
    assert created["status"] == "pending"
    await call(client, a, "POST", base + "/reports", 400, json=report)
    history = base + "/reports/my-reports"
    assert [r["id"] for r in await call(client, a, "GET", history)] == [created["id"]]
    assert await call(client, b, "GET", history) == []
    block = base + "/block"
    await call(client, a, "POST", block, 400, json={"blocked_user_id": aid})
    await call(client, a, "POST", block, 201, json={"blocked_user_id": bid})
    await call(client, a, "POST", block, 400, json={"blocked_user_id": bid})
    users = await call(client, a, "GET", base + "/blocked-users")
    assert [user["id"] for user in users] == [bid]
    await call(client, a, "DELETE", f"{block}/{bid}", 204)
    assert await call(client, a, "GET", base + "/blocked-users") == []


async def share(client, pair):
    a, _ = pair[0]
    plan = await call(client, a, "POST", PLANS + "/create", json={
        "title": "Lunch", "start_time": (datetime.now(timezone.utc)+timedelta(days=1)).isoformat(),
        "location": {"name": "Park", "latitude": 0, "longitude": 0},
    })
    path = f"{PLANS}/{plan['id']}"
    return path, await call(client, a, "GET", path + "/share")


async def absent(client, actor, path):
    await call(client, actor, "GET", path, 404)
    await call(client, actor, "POST", path + "/arrival", 403)
    assert await call(client, actor, "GET", PLANS + "/arrival-reminders") == []


@pytest.mark.parametrize("key", ["token", "code"])
async def test_J01_J02_J04_friendship(client, pair, key):
    (a, aid), (b, bid) = pair
    path, invite = await share(client, pair)
    assert invite["friends_only"]
    data = {key: invite[key]}
    preview = PLANS + "/preview"
    await call(client, {}, "POST", preview, 401, json=data)
    for decision in ["decline", "accept"]:
        await call(client, b, "POST", path + "/join", 403, json=data)
        request = await call(client, b, "POST", FRIENDS, json={"receiver_id": aid})
        await call(client, b, "POST", path + "/join", 403, json=data)
        await call(client, a, "POST", f"{FRIENDS}/{request['id']}/{decision}")
    assert (await call(client, b, "POST", preview, json=data))["title"] == "Lunch"
    await absent(client, b, path)
    await call(client, a, "DELETE", f"/api/friends/{bid}")
    await call(client, b, "POST", path + "/join", 403, json=data)
    await absent(client, b, path)
    request = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
    await call(client, b, "POST", f"{FRIENDS}/{request['id']}/accept")
    await call(client, b, "POST", path + "/join", json=data)
    await call(client, a, "DELETE", f"/api/friends/{bid}")
    await call(client, b, "GET", path)


@pytest.mark.parametrize("key", ["token", "code"])
async def test_J03_J05_J07_J08_management(client, pair, key):
    (a, aid), (b, bid) = pair
    path, invite = await share(client, pair)
    settings = path + "/share"
    data = {key: invite[key]}
    await call(client, a, "PUT", settings, json={"friends_only": False})
    await call(client, b, "POST", PLANS + "/preview", json=data)
    await call(client, a, "PUT", settings, json={"friends_only": True})
    await call(client, b, "POST", path + "/join", 403, json=data)
    await absent(client, b, path)
    await call(client, a, "PUT", settings, json={"friends_only": False})
    for _ in range(2):
        await call(client, b, "POST", path + "/join", json=data)
    for actor in (a, b):
        assert sorted(p["id"] for p in (await call(client, actor, "GET", path))["participants"]) == sorted([aid, bid])
        assert len(await call(client, actor, "GET", PLANS + "/arrival-reminders")) == 1
    for edit in ({"friends_only": True}, {"action": "regenerate"}, {"action": "revoke"}):
        await call(client, b, "PUT", settings, 403, json=edit)
    await call(client, b, "DELETE", path, 403)
    await call(client, b, "DELETE", path + "/leave", 204)
    await absent(client, b, path)
    await call(client, b, "POST", path + "/join", json=data)
    await call(client, a, "DELETE", f"{path}/members/{bid}", 204)
    await call(client, b, "POST", path + "/join", 403, json=data)
    await absent(client, b, path)
    new = await call(client, a, "PUT", settings, json={"action": "regenerate"})
    await call(client, b, "POST", path + "/join", 404, json=data)
    data = {key: new[key]}
    await call(client, b, "POST", path + "/join", json=data)
    await call(client, a, "PUT", settings, json={"action": "revoke"})
    await call(client, b, "POST", path + "/join", 404, json=data)
    await call(client, b, "GET", path)


@pytest.mark.parametrize("key", ["token", "code"])
async def test_J06_expiry(client, pair, key, monkeypatch):
    (a, _), (b, _) = pair
    path, invite = await share(client, pair)
    other, _ = await share(client, pair)
    data = {key: invite[key]}
    await call(client, b, "POST", other + "/join", 404, json=data)
    await call(client, b, "POST", path + "/join", 422, json={})
    await call(client, b, "POST", path + "/join", 422, json={key: "!"})
    await call(client, a, "PUT", path + "/share", json={"friends_only": False})
    start = datetime.fromisoformat((await call(client, a, "GET", path))["start_time"])
    monkeypatch.setattr("app.api.routers.plans.participation.now", lambda: start)
    await call(client, b, "POST", path + "/join", 410, json=data)
    await absent(client, b, path)
    monkeypatch.setattr("app.api.routers.plans.participation.now", lambda: start - timedelta(seconds=1))
    await call(client, b, "POST", path + "/join", json=data)
    await call(client, a, "DELETE", path, 204)
    await call(client, b, "POST", path + "/join", 404, json=data)


@pytest.mark.parametrize("key", ["token", "code"])
@pytest.mark.parametrize("reverse", [True, False])
async def test_J04_M02_block(client, pair, key, reverse):
    (a, aid), (b, bid) = pair
    path, invite = await share(client, pair)
    req = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
    await call(client, b, "POST", f"{FRIENDS}/{req['id']}/accept")
    await call(client, b if reverse else a, "POST", "/api/moderation/block", 201,
               json={"blocked_user_id": aid if reverse else bid})
    for restricted in (True, False):
        await call(client, a, "PUT", path + "/share", json={"friends_only": restricted})
        await call(client, b, "POST", path + "/join", 403, json={key: invite[key]})
        await absent(client, b, path)


async def test_J09_retired(client, pair):
    (a, _), (_, bid) = pair
    data = {"title": "Lunch", "start_time": (datetime.now(timezone.utc)+timedelta(days=1)).isoformat(),
            "location": {"name": "Park", "latitude": 0, "longitude": 0}, "participants": [bid]}
    plan = await call(client, a, "POST", PLANS + "/create", json=data)
    assert "invites" not in plan
    assert "invites" not in await call(client, a, "PUT", f"{PLANS}/{plan['id']}", json=data)
    await call(client, a, "GET", PLANS + "/invites/list", 404)
    await call(client, a, "PUT", PLANS + "/invites/1?status=accepted", 404)


async def test_F05_landing(client):
    response = await client.get("/invite")
    assert response.status_code == 200
    assert "puctee://invite#" in response.text
    assert "your-app-id" not in response.text


async def test_A04_password(client):
    for password in ("Abcdef1", "ABCDEFG1", "abcdefg1", "Abcdefgh", "Abcdefg1"):
        await call(client, {}, "POST", "/api/auth/signup", 200 if password == "Abcdefg1" else 422,
                   json=dict(username="case", display_name="Case", email="case@example.com", password=password))


async def test_P05_failed_proof(client, pair, monkeypatch):
    from io import BytesIO
    from base64 import b64encode
    from PIL import Image
    from unittest.mock import AsyncMock
    from app.api.routers.plans.penalty import penalty_requests
    path = await meetup(client, pair, monkeypatch)
    (a, _), (b, _) = pair
    await call(client, b, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    submit = path + "/penalty-approval-request"
    image = BytesIO()
    Image.new("RGB", (2, 2)).save(image, "PNG")
    data = {"comment": "Coffee", "proof_image_data": b64encode(image.getvalue()).decode()}
    upload = AsyncMock(side_effect=[TimeoutError(), "https://example.com/proof.jpg"])
    monkeypatch.setattr(penalty_requests, "upload_proof_image", upload)
    await call(client, b, "POST", submit, 400, json={"proof_image_data": "!"})
    await call(client, b, "POST", submit, 503, json=data)
    assert await penalty(client, b, path) == "required"
    assert await call(client, a, "GET", submit + "s") == []
    result = await call(client, b, "POST", submit, json=data)
    assert result["has_proof_image"] and "proof_image_url" not in result
    assert len(await call(client, a, "GET", submit + "s")) == 1


async def test_N03_notifications(client, pair):
    (a, aid), (b, _) = pair
    path = "/api/notifications/notifications"
    ids = [(await call(client, a, "POST", path, json=dict(
        title="Test", content=str(i), user_id=aid)))["id"] for i in range(2)]
    for actor, count in [(b, 0), (a, 2)]:
        assert len(await call(client, actor, "GET", path)) == count
        assert (await call(client, actor, "GET", path + "/unread-count"))["unread_count"] == count
    item = f"{path}/{ids[0]}"
    await call(client, b, "PUT", item + "/read", 404)
    await call(client, a, "PUT", item + "/read")
    assert (await call(client, a, "GET", path + "/unread-count"))["unread_count"] == 1
    await call(client, a, "PUT", path + "/read-all")
    assert all(n["is_read"] for n in await call(client, a, "GET", path))
    await call(client, b, "DELETE", item, 404)
    await call(client, a, "DELETE", item)
    await call(client, a, "DELETE", item, 404)


async def test_G02_G04_G06_G07(client, pair):
    (a, _), (b, _) = pair
    data = dict(title="Lunch", start_time=(datetime.now(timezone.utc)+timedelta(days=2)).isoformat(),
                location=dict(name="Park", latitude=0, longitude=0))
    for edit in (dict(title="  "), dict(location={}), dict(location=dict(data["location"], name=" ")),
                 dict(start_time="2020-01-01T00:00:00Z")):
        await call(client, a, "POST", PLANS + "/create", 422, json=data | edit)
    assert not await call(client, a, "POST", PLANS + "/list", json={})
    path, invite = await share(client, pair)
    for value in ("Coffee", "Tea", None):
        await call(client, a, "PUT", path, json=data | dict(penalty={"content": value} if value else None))
        plan = await call(client, a, "GET", path)
        assert [p["content"] for p in plan["penalties"]] == ([value] if value else [])
    await call(client, a, "PUT", path, json=data | dict(status="cancelled"))
    await call(client, b, "POST", path + "/join", 410, json={"code": invite["code"]})
    assert not await call(client, a, "GET", PLANS + "/arrival-reminders")


async def test_A09_host_deletes_account(client, pair, registered, monkeypatch):
    (a, aid), (b, bid) = pair
    c = bearer(registered)
    invite = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
    await call(client, b, "POST", f"{FRIENDS}/{invite['id']}/accept")
    await call(client, c, "POST", FRIENDS, json={"receiver_id": aid})
    path = await meetup(client, pair, monkeypatch)
    await call(client, a, "DELETE", "/api/users/me")
    await call(client, {}, "POST", "/api/auth/login/email", 401, data={
        "email": "alex@example.com", "password": "Testpass1"})
    await call(client, a, "GET", "/api/users/me", 401)
    for survivor in (b, c):
        await call(client, survivor, "GET", "/api/users/me")
        assert await call(client, survivor, "GET", "/api/friends/list") == []
        assert await call(client, survivor, "GET", FRIENDS + "/sent") == []
        assert await call(client, survivor, "GET", FRIENDS + "/received") == []
    await call(client, b, "GET", path, 404)
    await call(client, b, "POST", path + "/arrival", 404)
    assert await call(client, b, "GET", PLANS + "/arrival-reminders") == []


async def test_X01_create_retry(client, pair):
    from uuid import uuid4
    (a, _), (b, _) = pair
    data = dict(title="Lunch", start_time=(datetime.now(timezone.utc)+timedelta(days=1)).isoformat(),
                location=dict(name="Park", latitude=0, longitude=0), request_id=str(uuid4()))
    plan = await call(client, a, "POST", PLANS + "/create", json=data)
    retry = await call(client, a, "POST", PLANS + "/create", json=data)
    assert retry["id"] == plan["id"]
    assert len(await call(client, a, "GET", PLANS + "/arrival-reminders")) == 1
    other = await call(client, b, "POST", PLANS + "/create", json=data)
    assert other["id"] != retry["id"]


async def test_R06_streak(client, pair, monkeypatch):
    actor = pair[0][0]
    for index, latitude in enumerate((0, 0, 1, 0), start=1):
        path = await meetup(client, pair, monkeypatch, solo=True)
        result = await call(client, actor, "POST", path + "/arrival", json=dict(latitude=latitude, longitude=0))
        stats = await call(client, actor, "GET", "/api/users/me/trust-stats")
        assert stats["trust_level"] == result["new_trust_level"]
        assert stats["total_plans"] == index
    assert (stats["late_plans"], stats["on_time_streak"], stats["best_on_time_streak"]) == (1, 1, 2)


async def test_F01_F04_M02(client, pair):
    (a, aid), (b, bid) = pair
    await call(client, a, "POST", FRIENDS, 400, json={"receiver_id": aid})
    for query in ("blair", "lai"):
        rows = await call(client, a, "GET", "/api/users/filter", params={"query": query})
        assert [row["id"] for row in rows] == [bid]
    req = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
    await call(client, b, "POST", FRIENDS, 400, json={"receiver_id": aid})
    await call(client, b, "POST", "/api/moderation/block", 201, json={"blocked_user_id": aid})
    await call(client, b, "POST", f"{FRIENDS}/{req['id']}/accept", 404)
    for actor, target, query in ((a, bid, "blair"), (b, aid, "alex")):
        await call(client, actor, "POST", FRIENDS, 403, json={"receiver_id": target})
        assert not await call(client, actor, "GET", "/api/users/filter", params={"query": query})


async def test_P06_P07_M01(client, pair, pending):
    (a, aid), (b, bid) = pair
    path, rid = pending
    outsider = bearer(await call(client, {}, "POST", "/api/auth/signup", json=dict(
        username="casey", email="casey@example.com", display_name="Casey", password="Password1")))
    for actor in (a, b):
        request = await call(client, actor, "GET", f"{PLANS}/penalty-approval-requests/{rid}")
        assert request["penalty_name"] == "Coffee" and request["penalty_user_id"] == bid
    other, _ = await share(client, pair)
    await call(client, outsider, "GET", f"{PLANS}/penalty-approval-requests/{rid}", 403)
    await call(client, a, "GET", f"{other}/penalty-approval-requests/{rid}", 404)
    await call(client, a, "GET", f"{PLANS}/penalty-approval-requests/999999999", 404)
    for actor in (a, b):
        detail = await client.get(f"{path}/penalty-approval-requests/{rid}", headers=actor)
        push = await client.get(f"{PLANS}/penalty-approval-requests/{rid}", headers=actor)
        assert detail.status_code == push.status_code == 200 and detail.json() == push.json()
        assert detail.headers.get("cache-control") == push.headers.get("cache-control") == "private, no-store"
    for action in ("approval", "decline"):
        await call(client, outsider, "POST", f"{path}/penalty-{action}/{rid}", 403)
        await call(client, a, "POST", f"{other}/penalty-{action}/{rid}", 404)
    for kind, item, actor, author in (("plan", int(path.split("/")[-1]), b, a), ("penalty_request", rid, a, b)):
        report = dict(content_type=kind, content_id=item, reason="other", description="Fixture")
        await call(client, author, "POST", "/api/moderation/reports", 400, json=report)
        await call(client, actor, "POST", "/api/moderation/reports", 201, json=report)


async def test_A03_M03_invalid_identity(client, pair):
    base = dict(username="casey", email="casey@example.com", display_name="Casey", password="Password1")
    for fields, code in (({"username": ""}, 422), ({"email": "alex@example.com"}, 400),
                         ({"email": "no-at-sign"}, 422), ({"username": "alex"}, 400)):
        await call(client, {}, "POST", "/api/auth/signup", code, json=base | fields)
    actor = pair[0][0]
    await call(client, actor, "PUT", "/api/users/me", 422, json={"display_name": "shit"})
    assert (await call(client, actor, "GET", "/api/users/me"))["display_name"] == "Alex"


@pytest.mark.parametrize("method", ["token", "code"])
async def test_J02_J04_friend_of_guest_and_block_after_join(client, pair, method):
    (host, host_id), (guest, guest_id) = pair
    third = bearer(await call(client, {}, "POST", "/api/auth/signup", json=dict(
        username="casey", email="casey@example.com", display_name="Casey", password="Password1")))
    third_id = (await call(client, third, "GET", "/api/users/me"))["id"]

    async def befriend(sender, receiver, receiver_id):
        request = await call(client, sender, "POST", FRIENDS, json={"receiver_id": receiver_id})
        await call(client, receiver, "POST", f"{FRIENDS}/{request['id']}/accept")

    await befriend(guest, host, host_id)
    await befriend(guest, third, third_id)
    path, settings = await share(client, pair)
    data = {method: settings[method]}
    await call(client, guest, "POST", path + "/join", json=data)
    await call(client, third, "POST", path + "/join", 403, json=data)
    await absent(client, third, path)
    await befriend(third, host, host_id)
    await call(client, third, "POST", path + "/join", json=data)
    await call(client, host, "POST", "/api/moderation/block", 201, json={"blocked_user_id": guest_id})
    for actor in (guest, host, third):
        plan = await call(client, actor, "GET", path)
        assert {p["id"] for p in plan["participants"]} == {host_id, guest_id, third_id}
        assert len(await call(client, actor, "GET", PLANS + "/arrival-reminders")) == 1


async def listed(client, actor, **filters):
    return await call(client, actor, "POST", PLANS + "/list", json=filters)


async def test_viewer_actions_before_and_after_review(client, pair, pending):
    (a, _), (b, _) = pair
    path, rid = pending
    host, = await listed(client, a)
    guest, = await listed(client, b)
    assert host.get("pending_review_ids") == [rid]
    assert guest["pending_review_ids"] == []
    assert host["status"] == guest["status"] == "completed"
    assert host["viewer_penalty_status"] == "none"
    assert guest["viewer_penalty_status"] == "pendingApproval"
    assert host["arrival_enabled"] is True
    for timestamp in ("start_time", "created_at"):
        assert host[timestamp].endswith("Z") and len(host[timestamp]) == 20
    assert "Coffee delivered" not in str(host) and "proof_image_url" not in str(host)
    detail = await call(client, a, "GET", path)
    assert set(host) - set(detail) == {"arrival_enabled", "viewer_penalty_status", "pending_review_ids"}
    assert all(host[field] == value for field, value in detail.items())
    await call(client, a, "POST", f"{path}/penalty-decline/{rid}")
    assert (await listed(client, a))[0]["pending_review_ids"] == []
    assert (await listed(client, b))[0]["viewer_penalty_status"] == "required"
    retry = await call(client, b, "POST", path + "/penalty-approval-request",
                       json={"comment": "Delivered"})
    assert (await listed(client, a))[0]["pending_review_ids"] == [retry["id"]]
    await call(client, a, "POST", f"{path}/penalty-approval/{retry['id']}")
    assert (await listed(client, a))[0]["pending_review_ids"] == []
    assert (await listed(client, b))[0]["viewer_penalty_status"] == "completed"


@pytest.mark.parametrize("reverse", [False, True])
async def test_viewer_actions_eligibility(client, pair, reverse):
    (a, aid), (b, bid) = pair
    c = bearer(await call(client, {}, "POST", "/api/auth/signup", json=dict(
        username="c-owner", email="casey@example.com", display_name="Casey", password="Password1")))
    cid = (await call(client, c, "GET", "/api/users/me"))["id"]
    path, settings = await share(client, pair)
    assert await listed(client, c) == []
    await call(client, c, "GET", path, 404)
    await call(client, a, "PUT", path + "/share", json={"friends_only": False})
    for actor in (b, c):
        await call(client, actor, "POST", path + "/join", json={"code": settings["code"]})
    await set_obligations(int(path.split("/")[-1]), {aid: "exempted", bid: "required", cid: "required"})
    assert (await listed(client, a))[0]["viewer_penalty_status"] == "exempted"
    assert (await listed(client, b))[0]["viewer_penalty_status"] == "required"
    assert (await listed(client, a))[0]["pending_review_ids"] == []
    proof = path + "/penalty-approval-request"
    first = (await call(client, b, "POST", proof, json={"comment": "Done"}))["id"]
    second = (await call(client, c, "POST", proof, json={"comment": "Done too"}))["id"]
    assert (await listed(client, a))[0]["pending_review_ids"] == [first, second]
    assert (await listed(client, b))[0]["pending_review_ids"] == [second]
    assert (await listed(client, c))[0]["pending_review_ids"] == [first]
    blocker, target = (b, aid) if reverse else (a, bid)
    await call(client, blocker, "POST", "/api/moderation/block", 201, json={"blocked_user_id": target})
    assert (await listed(client, a))[0]["pending_review_ids"] == [second]
    assert (await listed(client, c))[0]["pending_review_ids"] == [first]
    await call(client, a, "POST", f"{path}/penalty-approval/{first}", 403)
    await call(client, a, "GET", f"{proof}s/{first}", 403)
    await call(client, a, "GET", f"{PLANS}/penalty-approval-requests/{first}", 403)
    await call(client, b, "POST", "/api/moderation/block", 201, json={"blocked_user_id": cid})
    assert (await listed(client, c))[0]["pending_review_ids"] == []
    assert (await listed(client, b))[0]["pending_review_ids"] == []
    assert (await listed(client, a))[0]["pending_review_ids"] == [second]
    await call(client, a, "POST", f"{path}/penalty-approval/{second}")


def journey_session():
    from contextlib import asynccontextmanager
    from app.main import app
    from app.db.session import get_db

    return asynccontextmanager(app.dependency_overrides[get_db])()


async def set_obligations(plan_id, statuses):
    from sqlalchemy import update
    from app.models import Plan, plan_participants

    async with journey_session() as db:
        await db.execute(update(Plan).where(Plan.id == plan_id).values(status="completed"))
        for uid, status in statuses.items():
            await db.execute(update(plan_participants).where(
                plan_participants.c.plan_id == plan_id, plan_participants.c.user_id == uid
            ).values(penalty_status=status))
        await db.commit()


async def test_viewer_actions_constant_queries_across_pages(client, pair):
    from sqlalchemy import event
    from app.models import User, Plan, Location, PenaltyApprovalRequest

    (a, aid), (b, bid) = pair
    start = datetime.now(timezone.utc).replace(microsecond=0)
    async with journey_session() as db:
        user = await db.get(User, aid)
        other = await db.get(User, bid)
        rows = [Plan(title=f"Meetup {i}", start_time=start - timedelta(minutes=i),
                     status="ongoing" if i < 2 else "completed", host_id=aid, arrival_enabled=i != 1,
                     locations=[Location(user_id=aid, name="Park", latitude=0, longitude=0)],
                     participants=[user] if i < 49 else [user, other]) for i in range(51)]
        db.add_all(rows)
        await db.flush()
        ids = [p.id for p in rows]
        requests = [PenaltyApprovalRequest(plan_id=pid, penalty_user_id=bid, comment="Private")
                    for pid in ids[-2:]]
        db.add_all(requests)
        await db.commit()
        rids = [r.id for r in requests]
        connection = db.bind.sync_connection

    for pid in ids[-2:]:
        await set_obligations(pid, {bid: "pendingApproval"})

    async def count_page(limit, skip=0):
        selects = []

        def count(_connection, _cursor, statement, *_args):
            if statement.lstrip().upper().startswith("SELECT"):
                selects.append(statement)

        event.listen(connection, "before_cursor_execute", count)
        try:
            page = await listed(client, a, limit=limit, skip=skip)
        finally:
            event.remove(connection, "before_cursor_execute", count)
        assert 1 <= len(selects) <= 9
        assert all("penalty_approval_requests.comment" not in query for query in selects)
        return page, len(selects)

    one, cost = await count_page(1)
    assert one[0]["status"] == "ongoing" and one[0]["viewer_penalty_status"] == "none"
    assert one[0]["pending_review_ids"] == [] and one[0]["arrival_enabled"] is True
    page, page_cost = await count_page(50)
    tail, tail_cost = await count_page(50, skip=50)
    assert page_cost == cost == tail_cost
    assert [p["id"] for p in page + tail] == ids
    assert page[1]["arrival_enabled"] is False
    assert all(not p["pending_review_ids"] for p in page[:-1])
    assert page[-1]["pending_review_ids"] == [rids[0]]
    assert tail[0]["pending_review_ids"] == [rids[1]]
    assert await listed(client, a, skip=51) == []
    assert [p["id"] for p in await listed(client, b)] == ids[-2:]

@pytest.mark.parametrize("address", ["alex@example.com", "owner@privaterelay.appleid.com"])
async def test_private_profile_and_compatible_rosters(client, pair, monkeypatch, address):
    (a, aid), (b, bid) = pair
    me = "/api/users/me"
    owner = await call(client, a, "PUT", me, json={"email": address})
    assert owner["email"] == address
    assert (await call(client, a, "GET", me))["email"] == address

    def public(profile):
        assert profile["email"] == ""
        assert isinstance(profile["username"], str) and isinstance(profile["display_name"], str)
        assert not ({"trust_stats", "trust_level", "late_plans", "on_time_streak", "last_arrival_status",
                     "push_token", "hashed_password"} & profile.keys())

    # Public endpoints have the same contract for strangers, friends and the owner.
    for actor in (a, b):
        public(await call(client, actor, "GET", f"/api/users/{aid}"))
    await call(client, b, "GET", f"/api/users/{aid}/trust-stats", 404)
    assert "trust_level" in await call(client, a, "GET", me + "/trust-stats")
    for friends in (False, True):
        if friends:
            sent = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
            await call(client, b, "POST", f"{FRIENDS}/{sent['id']}/accept")
            friend, = await call(client, b, "GET", "/api/friends/list")
            public(friend)
            public(await call(client, b, "GET", f"/api/users/{aid}"))
        match, = await call(client, b, "GET", "/api/users/filter", params={"query": "alex"})
        public(match)
    path = await meetup(client, pair, monkeypatch)
    for actor in (a, b):
        for plan in (await call(client, actor, "GET", path), *(await listed(client, actor))):
            assert {p["id"] for p in plan["participants"]} == {aid, bid}
            for participant in plan["participants"]:
                public(participant)
    await call(client, b, "POST", "/api/moderation/block", 201, json={"blocked_user_id": aid})
    blocked, = await call(client, b, "GET", "/api/moderation/blocked-users")
    public(blocked)
    await call(client, a, "PUT", me, 422, json={"email": ""})
    assert (await call(client, a, "GET", me))["email"] == address


@pytest.mark.parametrize("key", ["code", "token"])
async def test_J01_private_preview_is_read_only_and_join_revalidates(client, pair, key):
    (host, hid), (guest, gid) = pair
    start = datetime.now(timezone.utc).replace(microsecond=0) + timedelta(days=1)
    created = await call(client, host, "POST", PLANS + "/create", json={
        "title": "Walk", "start_time": start.isoformat(),
        "location": {"name": "West gate", "latitude": 0, "longitude": 0},
        "penalty": {"content": "Coffee"},
    })
    path = f"{PLANS}/{created['id']}"
    settings = path + "/share"
    share_response = await client.get(settings, headers=host)
    assert share_response.headers["cache-control"] == "private, no-store"
    access = share_response.json()
    assert access["friends_only"]
    assert len(access["code"]) == 16 and len(access["token"]) == 32
    credential = {key: access[key]}
    preview = PLANS + "/preview"
    await call(client, {}, "POST", preview, 401, json=credential)
    await call(client, guest, "POST", preview, 403, json=credential)
    await call(client, host, "PUT", settings, json={"friends_only": False})
    for _ in range(2):
        response = await client.post(preview, headers=guest, json=credential)
        assert response.status_code == 200 and response.headers["cache-control"] == "private, no-store"
        details = response.json()
        assert set(details) == {"id", "title", "place", "host", "start_time", "penalty"}
        assert details["id"] == created["id"] and details["host"] == "Alex"
        assert details["title"] == "Walk" and details["place"] == "West gate"
        assert details["penalty"] == "Coffee" and datetime.fromisoformat(details["start_time"]) == start
        assert await listed(client, guest) == []
        assert await call(client, guest, "GET", PLANS + "/arrival-reminders") == []
        await call(client, guest, "GET", path, 404)
        assert [user["id"] for user in (await call(client, host, "GET", path))["participants"]] == [hid]
    await call(client, host, "PUT", settings, json={"action": "revoke"})
    await call(client, guest, "POST", preview, 404, json=credential)
    await call(client, guest, "POST", path + "/join", 404, json=credential)
    fresh = await call(client, host, "PUT", settings, json={"action": "regenerate"})
    await call(client, guest, "POST", preview, 404, json=credential)
    updated = {key: fresh[key]}
    await call(client, guest, "POST", preview, json=updated)
    await call(client, guest, "POST", path + "/join", json=updated)
    member = await call(client, guest, "GET", path)
    assert member["locations"] and {user["id"] for user in member["participants"]} == {hid, gid}
    await call(client, host, "DELETE", f"{path}/members/{gid}", 204)
    await call(client, guest, "POST", preview, 403, json=updated)
    await call(client, guest, "POST", path + "/join", 403, json=updated)
    assert await listed(client, guest) == []


async def test_R05_R10_stored_result_is_read_only_and_owner_only(client, pair, monkeypatch):
    from sqlalchemy import update, delete
    from app.models import Plan, plan_participants
    from app.services.arrival.arrival_service import finalize, WINDOW

    (host, hid), (guest, gid) = pair
    path = await meetup(client, pair, monkeypatch)
    plan_id = int(path.split("/")[-1])
    result = path + "/me/arrival-result"
    stats = "/api/users/me/trust-stats"
    before = await call(client, guest, "GET", stats)
    assert await call(client, guest, "GET", result, 202) is None
    await call(client, {}, "GET", result, 401)
    await call(client, guest, "GET", f"{PLANS}/999999/me/arrival-result", 404)
    on_time = await call(client, host, "POST", path + "/arrival", json={"latitude": 0, "longitude": 0})
    assert await call(client, host, "GET", result) == on_time
    assert on_time["is_arrived"] and on_time["distance"] == 0
    deadline = arrival.datetime.now(timezone.utc) + WINDOW

    class AfterDeadline:
        @staticmethod
        def now(tz):
            return (deadline + timedelta(minutes=1)).astimezone(tz)

    monkeypatch.setattr(arrival, "datetime", AfterDeadline)
    monkeypatch.setattr(arrival, "finalize", lambda *_: pytest.fail("A read cannot settle an arrival"))
    for _ in range(2):
        response = await client.get(result, headers=guest, params={"user_id": hid})
        assert response.status_code == 202 and not response.content
        assert response.headers["cache-control"] == "private, no-store"
        assert await call(client, guest, "GET", stats) == before
        assert await penalty(client, guest, path) == "none"
    async with journey_session() as db:
        missed = await finalize(db, plan_id, gid, deadline)
        await db.commit()
    after = await call(client, guest, "GET", stats)
    assert after["total_plans"] == before["total_plans"] + 1
    assert after["late_plans"] == before["late_plans"] + 1
    for _ in range(2):
        response = await client.get(result, headers=guest, params={"user_id": hid})
        assert response.status_code == 200 and response.headers["cache-control"] == "private, no-store"
        assert response.json() == missed.model_dump()
        assert not response.json()["is_arrived"] and response.json()["distance"] is None
        assert response.json()["prev_trust_level"] == before["trust_level"]
        assert response.json()["new_trust_level"] == after["trust_level"]
        assert await call(client, host, "GET", result, params={"user_id": gid}) == on_time
        assert await call(client, guest, "GET", stats) == after
        assert await penalty(client, guest, path) == "required"
    async with journey_session() as db:
        await db.execute(delete(plan_participants).where(plan_participants.c.plan_id == plan_id,
                                                         plan_participants.c.user_id == gid))
        await db.commit()
    await call(client, guest, "GET", result, 404)
    async with journey_session() as db:
        await db.execute(update(Plan).where(Plan.id == plan_id).values(status="cancelled"))
        await db.commit()
    await call(client, host, "GET", result, 404)


@pytest.mark.parametrize("block_before", [True, False])
async def test_P04_P06_last_block_completes_submitted_proof_only(client, pair, monkeypatch, block_before):
    from unittest.mock import AsyncMock
    from app.api.routers.plans.penalty import penalty_requests
    from app.models import User

    (host, hid), (guest, gid) = pair
    path = await meetup(client, pair, monkeypatch)
    for actor in [host, guest]:
        await call(client, actor, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    stats = "/api/users/me/trust-stats"
    settled = await call(client, guest, "GET", stats)
    async with journey_session() as db:
        (await db.get(User, hid)).push_token = "test"
        await db.commit()
    notify = AsyncMock()
    monkeypatch.setattr(penalty_requests, "send_penalty_approval_request_notification", notify)
    block = "/api/moderation/block"
    submit = path + "/penalty-approval-request"
    status = path + "/me/penalty-status"
    if block_before:
        await call(client, guest, "POST", block, 201, json={"blocked_user_id": hid})
        await call(client, guest, "POST", submit, 400, json={"proof_image_data": "!"})
        assert await penalty(client, guest, path) == "required"
        assert await call(client, guest, "GET", submit + "s") == []
    request = await call(client, guest, "POST", submit, json={"comment": "Done"})
    rid = request["id"]
    if block_before:
        assert request["status"] == "approved"
        notify.assert_not_awaited()
    else:
        assert request["status"] == "pending"
        assert [x.kwargs["recipient_id"] for x in notify.await_args_list] == [hid]
        assert (await listed(client, host))[0]["pending_review_ids"] == [rid]
        await call(client, host, "POST", block, 201, json={"blocked_user_id": gid})
    current = await call(client, guest, "GET", status)
    assert current["penalty_status"] == "completed" and current["penalty_completed_at"]
    assert await penalty(client, host, path) == "required"
    assert (await listed(client, host))[0]["pending_review_ids"] == []
    assert (await listed(client, guest))[0]["viewer_penalty_status"] == "completed"
    only, = await call(client, guest, "GET", submit + "s")
    assert only["status"] == "approved" and only["id"] == rid and only["approved_at"]
    assert only["approver_user_id"] == gid
    for timestamp in [current["penalty_completed_at"], only["approved_at"], only["created_at"], only["updated_at"]]:
        assert datetime.fromisoformat(timestamp).tzinfo is not None
    await call(client, guest, "POST", f"{path}/penalty-approval/{rid}", 403)
    await call(client, guest, "POST", submit, 400, json={})
    await call(client, host, "GET", f"{PLANS}/penalty-approval-requests/{rid}", 403)
    await call(client, host, "POST", f"{path}/penalty-decline/{rid}", 403)
    actor, target = (guest, hid) if block_before else (host, gid)
    await call(client, actor, "DELETE", f"{block}/{target}", 204)
    assert await call(client, guest, "GET", status) == current
    await call(client, host, "POST", f"{path}/penalty-decline/{rid}", 400)
    assert await call(client, host, "GET", f"{submit}s/{rid}") == only
    assert await call(client, guest, "GET", stats) == settled
    assert (await listed(client, host))[0]["pending_review_ids"] == []


@pytest.mark.parametrize("remove", ["block", "delete", "approve"])
async def test_P04_P06_only_eligible_peer_and_removal(client, pair, monkeypatch, remove):
    from unittest.mock import AsyncMock
    from app.api.routers.plans.penalty import penalty_requests
    from app.models import User

    (host, hid), (author, aid) = pair
    peer = bearer(await call(client, {}, "POST", "/api/auth/signup", json=dict(
        username="casey", email="casey@example.com", display_name="Casey", password="Password1")))
    pid = (await call(client, peer, "GET", "/api/users/me"))["id"]
    path = await meetup(client, pair, monkeypatch)
    invite = await call(client, host, "GET", path + "/share")
    await call(client, peer, "POST", path + "/join", json={"code": invite["code"]})
    for actor in [host, author, peer]:
        await call(client, actor, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    await call(client, author, "POST", "/api/moderation/block", 201, json={"blocked_user_id": hid})
    async with journey_session() as db:
        for user_id in [hid, aid, pid]:
            (await db.get(User, user_id)).push_token = "test"
        await db.commit()
    notify = AsyncMock()
    monkeypatch.setattr(penalty_requests, "send_penalty_approval_request_notification", notify)
    proof = path + "/penalty-approval-request"
    request = await call(client, author, "POST", proof, json={"comment": "Delivered"})
    rid = request["id"]
    assert request["status"] == "pending"
    assert [x.kwargs["recipient_id"] for x in notify.await_args_list] == [pid]
    assert (await listed(client, host))[0]["pending_review_ids"] == []
    assert (await listed(client, peer))[0]["pending_review_ids"] == [rid]
    await call(client, host, "POST", f"{path}/penalty-approval/{rid}", 403)
    assert await call(client, host, "GET", proof + "s") == []
    assert (await call(client, peer, "GET", f"{PLANS}/penalty-approval-requests/{rid}")) == request
    if remove == "block":
        await call(client, peer, "POST", "/api/moderation/block", 201, json={"blocked_user_id": aid})
    elif remove == "delete":
        await call(client, peer, "DELETE", "/api/users/me")
    else:
        await call(client, peer, "POST", f"{path}/penalty-approval/{rid}")
        await call(client, peer, "POST", "/api/moderation/block", 201, json={"blocked_user_id": aid})
    assert await penalty(client, author, path) == "completed"
    assert await penalty(client, host, path) == "required"
    final, = await call(client, author, "GET", proof + "s")
    assert final["status"] == "approved" and final["id"] == rid
    assert final["approver_user_id"] == (pid if remove == "approve" else aid)
    assert (await call(client, author, "GET", "/api/users/me/trust-stats"))["total_plans"] == 1


async def test_P05_only_image_rejected_text_and_delivery_failure(client, pair, monkeypatch):
    from base64 import b64encode
    from io import BytesIO
    from unittest.mock import AsyncMock
    from PIL import Image
    from app.api.routers.plans.penalty import penalty_requests
    from app.models import User

    (host, hid), (author, _) = pair
    path = await meetup(client, pair, monkeypatch)
    await call(client, author, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    submit = path + "/penalty-approval-request"
    async with journey_session() as db:
        (await db.get(User, hid)).push_token = "test"
        await db.commit()
    image = BytesIO()
    Image.new("RGB", (16, 16)).save(image, "PNG")
    payload = {"proof_image_data": b64encode(image.getvalue()).decode()}
    upload = AsyncMock(return_value="https://example.com/test.jpg")
    notify = AsyncMock(side_effect=TimeoutError())
    monkeypatch.setattr(penalty_requests, "upload_proof_image", upload)
    monkeypatch.setattr(penalty_requests, "send_penalty_approval_request_notification", notify)
    for fields in [{"comment": "x"*501}, {"comment": "shit"}, {"proof_image_data": "AAA="}]:
        await call(client, author, "POST", submit, 400, json=payload | fields)
    await call(client, author, "POST", submit, 422, json={"proof_image_data": "a"*14_000_001})
    assert await penalty(client, author, path) == "required"
    assert not await call(client, author, "GET", submit + "s")
    upload.assert_not_awaited()
    notify.assert_not_awaited()
    request = await call(client, author, "POST", submit, json=payload)
    assert request["comment"] is None and request["has_proof_image"] and "proof_image_url" not in request
    assert request["status"] == "pending" and await penalty(client, author, path) == "pendingApproval"
    assert upload.await_count == notify.await_count == 1
    await call(client, author, "POST", submit, 400, json=payload)
    assert upload.await_count == notify.await_count == 1
    assert await call(client, host, "GET", submit + "s") == [request]


@pytest.mark.parametrize("query", ["", "   ", "_", "%", "missing"])
async def test_F01_empty_unknown_and_literal_search(client, pair, query):
    (a, _), _ = pair
    assert await call(client, a, "GET", "/api/users/filter", params={"query": query}) == []


async def test_F01_F02_N01_friends_inbox_uses_one_public_profile(client, pair):
    (a, aid), (b, bid) = pair
    first = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
    received = await client.get(FRIENDS + "/received", headers=b)
    item, = received.json()
    assert item["id"] == first["id"] and item["receiver_id"] == bid
    profile = item.get("sender")
    assert profile and profile["id"] == aid and profile["username"] == "alex"
    assert profile["email"] == "" and not (profile.keys() & {"push_token", "trust_stats", "hashed_password"})
    assert "no-store" in received.headers["cache-control"]
    assert await call(client, a, "GET", FRIENDS + "/received") == []
    await call(client, b, "POST", f"{FRIENDS}/{item['id']}/decline")
    second = await call(client, b, "POST", FRIENDS, json={"receiver_id": aid})
    assert second["id"] != first["id"]
    await call(client, a, "POST", f"{FRIENDS}/{second['id']}/accept")
    await call(client, b, "POST", FRIENDS, 400, json={"receiver_id": aid})
    assert not await call(client, b, "GET", FRIENDS + "/sent")
    await call(client, b, "POST", "/api/moderation/block", 201, json={"blocked_user_id": aid})
    for actor in (a, b):
        for route in (FRIENDS + "/sent", FRIENDS + "/received", "/api/friends/list"):
            assert await call(client, actor, "GET", route) == []


async def test_N03_messages_have_stable_paging_and_independent_read_counts(client, pair):
    (a, aid), (b, bid) = pair
    path = "/api/notifications/notifications"
    await call(client, b, "POST", path, 403, json=dict(title="Title", content="Body", user_id=aid))
    ids = [(await call(client, a, "POST", path, json=dict(
        title="Title", content=str(i), user_id=aid)))["id"] for i in range(3)]
    await call(client, b, "POST", path, json=dict(title="Elsewhere", content="Body", user_id=bid))
    messages = []
    for skip in range(3):
        one, = await call(client, a, "GET", path, params=dict(skip=skip, limit=1))
        assert one["user_id"] == aid and not one["is_read"]
        messages.append(one["id"])
    assert messages == ids[::-1]
    counts = path + "/unread-count"
    response = await client.get(counts, headers=a)
    assert "no-store" in response.headers["cache-control"]
    assert response.json() == {"unread_count": 3}
    await call(client, a, "PUT", f"{path}/{ids[1]}/read")
    await call(client, a, "PUT", f"{path}/{ids[1]}/read")
    assert (await call(client, a, "GET", counts))["unread_count"] == 2
    await call(client, a, "DELETE", f"{path}/{ids[0]}")
    await call(client, a, "PUT", f"{path}/{ids[0]}/read", 404)
    assert (await call(client, a, "GET", counts))["unread_count"] == 1
    await call(client, a, "PUT", path + "/read-all")
    for actor, unread in ((a, 0), (b, 1)):
        assert await call(client, actor, "GET", counts) == {"unread_count": unread}
    assert not await call(client, b, "GET", FRIENDS + "/received")


async def test_N02_one_device_registration_follows_the_current_account(client, pair):
    from app.models import User

    (a, aid), (b, bid) = pair
    path = "/api/users/me/push-token"
    token = "fixture-device"
    await call(client, a, "PUT", path, 422, params={"push_token": token}, json={"push_token": "other"})
    await call(client, b, "PUT", path, 422, json={"push_token": ""})
    # Installed clients pass a query item. New clients register in the body.
    await call(client, a, "PUT", path, params={"push_token": token})
    await call(client, b, "PUT", path, json={"push_token": token})
    async with journey_session() as db:
        assert (await db.get(User, bid)).push_token == token
        assert (await db.get(User, aid)).push_token is None
    await call(client, a, "PUT", "/api/users/me", json={"push_token": token})
    async with journey_session() as db:
        assert (await db.get(User, aid)).push_token == token
        assert (await db.get(User, bid)).push_token is None


async def test_N01_N02_push_payloads_are_scoped_and_private(client, pair, monkeypatch, caplog):
    from types import SimpleNamespace
    from unittest.mock import AsyncMock
    from app.models import User
    from app.services.push_notification import push_notification_client

    (a, aid), (b, bid) = pair
    transport = AsyncMock()
    transport.send_notification.return_value = SimpleNamespace(is_successful=True)
    monkeypatch.setattr(push_notification_client, "client", transport)
    async with journey_session() as db:
        (await db.get(User, bid)).push_token = "fixture-device"
        await db.commit()
    caplog.set_level("INFO", logger="app.services.push_notification.notificationClient")
    invite = await call(client, a, "POST", FRIENDS, json={"receiver_id": bid})
    plan = await meetup(client, pair, monkeypatch)
    await call(client, a, "POST", plan + "/arrival", json={"latitude": 1, "longitude": 0})
    proof = await call(client, a, "POST", plan + "/penalty-approval-request", json={"comment": "Done"})
    first, second = [c.args[0].message for c in transport.send_notification.await_args_list]
    assert first["aps"].get("category") == "FRIEND_INVITE" and first["invite_id"] == invite["id"]
    assert second["aps"]["category"] == "PENALTY_APPROVAL_REQUEST" and second["request_id"] == proof["id"]
    for payload in (first, second):
        assert payload["recipient_id"] == bid
        assert not any(value in str(payload).lower() for value in ["alex", "blair", "lunch", "fixture-device"])
        alert = payload["aps"]["alert"]
        assert alert["loc-key"] == alert["body"] and alert["title-loc-key"] == alert["title"]
    assert "fixture-device" not in caplog.text
    await call(client, b, "POST", "/api/moderation/block", 201, json={"blocked_user_id": aid})
    await call(client, a, "POST", FRIENDS, 403, json={"receiver_id": bid})
    assert transport.send_notification.await_count == 2


@pytest.mark.parametrize("reason", ["spam", "harassment", "inappropriate", "hate_speech", "violence", "other"])
async def test_M01_profile_target_identity_and_private_history(client, pair, registered, reason):
    (a, aid), (b, bid) = pair
    c = bearer(registered)
    cid = (await call(client, c, "GET", "/api/users/me"))["id"]
    path = "/api/moderation/reports"
    payload = dict(content_type="user_profile", reason=reason)
    await call(client, a, "POST", path, 400, json=payload | dict(reported_user_id=aid))
    await call(client, a, "POST", path, 404, json=payload | dict(content_id=999999))
    first = await call(client, a, "POST", path, 201, json=payload | dict(reported_user_id=bid))
    second = await call(client, a, "POST", path, 201, json=payload | dict(reported_user_id=cid,
                                                                        description="Details"))
    assert first["reported_user_id"] == first["content_id"] == bid and first["description"] is None
    assert second["content_id"] == cid and second["description"] == "Details"
    await call(client, a, "POST", path, 400, json=payload | dict(content_id=bid))
    for actor, expected in ((a, [bid, cid]), (b, []), (c, [])):
        history = await client.get(path + "/my-reports", headers=actor)
        assert history.status_code == 200 and history.headers.get("cache-control") == "private, no-store"
        assert sorted(row["reported_user_id"] for row in history.json()) == sorted(expected)
        assert all(row["reason"] == reason and datetime.fromisoformat(row["created_at"]).tzinfo
                   for row in history.json())


async def test_M02_actions_when_profile_unavailable(client, pair):
    (a, aid), (b, bid) = pair
    base = "/api/moderation"
    for actor, identity in ((a, 999999), (b, 999999)):
        await call(client, actor, "GET", f"{base}/is-blocked/{identity}", 404)
        await call(client, actor, "POST", f"{base}/block", 404, json={"blocked_user_id": identity})
    await call(client, a, "POST", f"{base}/block", 201, json={"blocked_user_id": bid})
    for actor, peer, mine in ((a, bid, True), (b, aid, False)):
        response = await client.get(f"{base}/is-blocked/{peer}", headers=actor)
        assert response.headers.get("cache-control") == "private, no-store"
        assert response.json() == dict(user_id=peer, is_blocked=mine, interaction_allowed=False)
    await call(client, a, "DELETE", f"{base}/block/{bid}", 204)
    assert (await call(client, b, "GET", f"{base}/is-blocked/{aid}"))["interaction_allowed"]
    assert await call(client, b, "GET", "/api/friends/list") == []


async def test_M01_unavailable_and_forged_content_owners(client, pair, pending, registered):
    (a, aid), (b, bid) = pair
    path, rid = pending
    route = "/api/moderation/reports"
    for kind, content_id in (("plan", int(path.split("/")[-1])), ("penalty_request", rid)):
        report = dict(content_type=kind, content_id=content_id, reported_user_id=aid, reason="violence")
        await call(client, bearer(registered), "POST", route, 404, json=report)
        await call(client, a, "POST", route, 404, json=report | {"content_id": 999999})
    reported = await call(client, a, "POST", route, 201, json=report)
    assert reported["reported_user_id"] == bid
    await call(client, b, "POST", "/api/moderation/block", 201, json={"blocked_user_id": aid})
    await call(client, a, "POST", route, 404, json=report)


async def test_A10_profile_upload_is_owned_and_retriable(client, pair, monkeypatch):
    from io import BytesIO
    from fastapi import HTTPException
    from PIL import Image
    from app.api.routers import users
    from app.core.storage import compress_image

    (a, aid), (b, bid) = pair
    url = "https://example.org/photos/updated.jpg"
    calls = []

    async def upload(file, user_id):
        assert (await compress_image(file)).startswith(b"\xff\xd8")
        calls.append(user_id)
        if len(calls) == 1:
            raise HTTPException(503, "Storage unavailable")
        return url

    monkeypatch.setattr(users, "store_profile_image", upload)
    image = BytesIO()
    Image.new("RGB", (40, 30), "orange").save(image, "PNG")
    path = "/api/users/profile-image"
    for expected in (503, 200):
        result = await call(client, a, "POST", path, expected,
                            data={"user_id": str(bid)}, files={"file": ("sample.png", image.getvalue(), "image/png")})
        current = await call(client, a, "GET", "/api/users/me")
        other = await call(client, b, "GET", "/api/users/me")
        assert other["profile_image_url"] is None
        if expected == 503:
            assert current["profile_image_url"] is None
        else:
            assert current["profile_image_url"] == result["url"] == url
    assert calls == [aid, aid]


async def test_M03_filtered_text_then_edit_shared_meetup(client, pair):
    (a, _), (b, _) = pair
    path, _ = await share(client, pair)
    invite = await call(client, a, "PUT", path + "/share", json={"friends_only": False})
    await call(client, b, "POST", path + "/join", json={"code": invite["code"]})
    data = dict(title="  Lunch break  ", start_time=(datetime.now(timezone.utc)+timedelta(days=1)).isoformat(),
                location=dict(name="West doors", latitude=0, longitude=0), penalty=dict(content=" Coffee  "))
    for fields in (dict(title="shit"), dict(penalty={"content": "shit"})):
        await call(client, a, "PUT", path, 422, json=data | fields)
    assert (await call(client, b, "GET", path))["title"] == "Lunch"
    await call(client, a, "PUT", "/api/users/me", json={"display_name": " Alex A "})
    await call(client, a, "PUT", path, json=data)
    for actor in (a, b):
        saved = await call(client, actor, "GET", path)
        assert saved["title"] == "Lunch break" and saved["penalties"][0]["content"] == "Coffee"
        assert any(peer["display_name"] == "Alex A" for peer in saved["participants"])


@pytest.mark.parametrize("state", ["required", "pending", "approved", "declined"])
@pytest.mark.parametrize("group", [True, False])
async def test_completed_host_deletion(client, pair, registered, monkeypatch, state, group):
    (host, _), (guest, _) = pair
    survivors = [guest]
    path = await meetup(client, pair, monkeypatch)
    if group:
        peer = bearer(registered)
        invite = await call(client, host, "GET", path + "/share")
        await call(client, peer, "POST", path + "/join", json={"code": invite["code"]})
        survivors.append(peer)
    for actor in [host, *survivors]:
        await call(client, actor, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    if state != "required":
        proof = await call(client, guest, "POST", path + "/penalty-approval-request", json={"comment": "done"})
        rid = proof["id"]
        if state in ("approved", "declined"):
            route = "approval" if state == "approved" else "decline"
            await call(client, host, "POST", f"{path}/penalty-{route}/{rid}")
    stats = "/api/users/me/trust-stats"
    before = [await call(client, actor, "GET", stats) for actor in survivors]
    await call(client, host, "DELETE", "/api/users/me")
    for actor, expected in zip(survivors, before):
        assert await call(client, actor, "GET", stats) == expected
        assert await listed(client, actor) == []
        await call(client, actor, "GET", path, 404)
        await call(client, actor, "GET", path + "/me/penalty-status", 404)
        if state != "required":
            await call(client, actor, "GET", f"{PLANS}/penalty-approval-requests/{rid}", 404)
            await call(client, actor, "POST", f"{path}/penalty-approval/{rid}", 404)


@pytest.mark.parametrize("mode", ["manual", "solo", "delete", "decline", "block"])
async def test_private_proof_lifecycle(client, pair, registered, monkeypatch, mode):
    from io import BytesIO
    from base64 import b64encode
    from PIL import Image
    from sqlalchemy import select
    from app.api.routers.plans.penalty import penalty_requests
    from app.services import proof_photos
    from app.models import ProofDeletion

    (host, hid), (guest, _) = pair
    solo = mode == "solo"
    author = host if solo else guest
    path = await meetup(client, pair, monkeypatch, solo=solo)
    for actor in ([host] if solo else [host, guest]):
        await call(client, actor, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    objects = {}

    async def upload(image_data, key):
        objects[key] = image_data

    async def read(key):
        return objects[key]

    async def remove(key):
        objects.pop(key, None)

    async def outage(key):
        raise TimeoutError

    monkeypatch.setattr(penalty_requests, "upload_proof_image", upload)
    monkeypatch.setattr(penalty_requests, "read_proof_image", read)
    image = BytesIO()
    Image.new("RGB", (2, 2)).save(image, "PNG")
    result = await call(client, author, "POST", path + "/penalty-approval-request",
                        json={"proof_image_data": b64encode(image.getvalue()).decode()})
    rid = result["id"]
    route = f"{PLANS}/penalty-approval-requests/{rid}"
    photo = route + "/image"
    assert result["has_proof_image"] and next(iter(objects)) not in str(result)
    response = await client.get(photo, headers=host)
    assert response.content.startswith(b"\xff\xd8") and response.headers["cache-control"] == "private, no-store"
    await call(client, bearer(registered), "GET", photo, 404)
    if mode == "block":
        await call(client, guest, "POST", "/api/moderation/block", 201, json={"blocked_user_id": hid})
        await call(client, host, "GET", photo, 404)
        assert (await client.get(photo, headers=guest)).status_code == 200
        return
    if not solo:
        action = "decline" if mode == "decline" else "approval"
        await call(client, host, "POST", f"{path}/penalty-{action}/{rid}", 409)
        result = await call(client, host | {"X-Proof-Version": "1"}, "POST", f"{path}/penalty-{action}/{rid}")
    if mode == "delete":
        await call(client, host, "DELETE", "/api/users/me")
    elif mode != "decline":
        end = datetime.fromisoformat(result["proof_expires_at"])
        assert end == datetime.fromisoformat(result["approved_at"]) + timedelta(hours=168)
        monkeypatch.setattr(proof_photos, "now", lambda: end - timedelta(seconds=1))
        assert (await client.get(photo, headers=author)).status_code == 200
        monkeypatch.setattr(proof_photos, "now", lambda: end)
        expired = await call(client, author, "GET", route)
        assert not expired["has_proof_image"] and expired["status"] == "approved"
    await call(client, author, "GET", photo, 404)
    monkeypatch.setattr(proof_photos.storage, "delete_proof_image", outage)
    async with journey_session() as db:
        await proof_photos.sweep(db)
        job = await db.scalar(select(ProofDeletion))
        assert job.attempts == 1 and job.key in objects
        retry = job.due_at
    monkeypatch.setattr(proof_photos, "now", lambda: retry)
    monkeypatch.setattr(proof_photos.storage, "delete_proof_image", remove)
    async with journey_session() as db:
        await proof_photos.sweep(db)
        await proof_photos.sweep(db)
        assert not objects and not await db.scalar(select(ProofDeletion))


@pytest.mark.parametrize("case", ["pending", "expired", "approved", "unknown", "mismatch"])
async def test_migrate_proof(client, pair, monkeypatch, case):
    from sqlalchemy import select
    from app.core import storage
    from app.models import PenaltyApprovalRequest as Request, ProofDeletion
    from scripts.migrate_proofs import migrate_one, classify

    (host, _), (guest, uid) = pair
    path = await meetup(client, pair, monkeypatch)
    await call(client, guest, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    request = await call(client, guest, "POST", path + "/penalty-approval-request", json={"comment": "ok"})
    rid = request["id"]
    monkeypatch.setattr(storage.settings, "SUPABASE_URL", "https://fixture.invalid")
    monkeypatch.setattr(storage.settings, "SUPABASE_STORAGE_BUCKET", "avatars")
    key = f"penalty_proof_images/{uid}_{rid}.jpg"
    original = "https://fixture.invalid/storage/v1/object/public/avatars/" + key
    approved = datetime.now(timezone.utc) - timedelta(days=8 if case == "expired" else 2)
    async with journey_session() as db:
        row = await db.get(Request, rid)
        row.legacy_proof_url = original if case != "unknown" else "https://other.invalid/avatar.jpg"
        if case in ("expired", "approved"):
            row.status, row.approved_at = "approved", approved
        await db.commit()
    objects = {key: b"original"}

    async def read(name):
        return objects[name]

    async def upload(data, name):
        objects[name] = b"bad" if case == "mismatch" else data

    monkeypatch.setattr(storage, "read_proof_image", read)
    monkeypatch.setattr(storage, "upload_proof_image", upload)
    async with journey_session() as db:
        if case == "mismatch":
            with pytest.raises(RuntimeError):
                await migrate_one(db, rid)
            await db.rollback()
        else:
            await migrate_one(db, rid)
    async with journey_session() as db:
        row = await db.get(Request, rid)
        jobs = list(await db.scalars(select(ProofDeletion.key)))
        if case == "unknown":
            assert classify(row) == "manual_review" and not jobs
        elif case == "mismatch":
            assert row.legacy_proof_url == original and not row.proof_key
            assert key not in jobs and len(jobs) == 1
        else:
            assert jobs == [key] and not row.legacy_proof_url
            if case == "expired":
                assert not row.proof_key and len(objects) == 1
            else:
                assert objects[row.proof_key] == b"original"
                if case == "approved":
                    assert row.proof_expires_at == approved + timedelta(days=7)
    assert "https://" not in str(await call(client, host, "GET", path + "/penalty-approval-requests"))


async def test_repair_only_reviewed_hostless_completed_plans(client, pair, monkeypatch):
    from app.models import Plan
    from scripts.migrate_proofs import repair

    path = await meetup(client, pair, monkeypatch)
    pid = int(path.split("/")[-1])
    for actor, _ in pair:
        await call(client, actor, "POST", path + "/arrival", json={"latitude": 1, "longitude": 0})
    async with journey_session() as db:
        with pytest.raises(RuntimeError):
            await repair(db, [pid], True)
        (await db.get(Plan, pid)).host_id = None
        await db.commit()
        await repair(db, [pid], False)
        assert await db.get(Plan, pid)
        with pytest.raises(RuntimeError):
            await repair(db, [pid, pid + 1], True)
        await repair(db, [pid], True)
        assert not await db.get(Plan, pid)


@pytest.mark.parametrize("confirmed", [True, False])
async def test_plan_push_rechecks_device_schedule_after_host_edit(client, pair, monkeypatch, confirmed):
    from types import SimpleNamespace
    from unittest.mock import AsyncMock
    from uuid import uuid4
    from app.services.plan_push import deliver_one
    from app.services.push_notification import push_notification_client

    transport = AsyncMock()
    transport.send_notification.return_value = SimpleNamespace(is_successful=True)
    monkeypatch.setattr(push_notification_client, "client", transport)
    (host, _), (guest, uid) = pair
    path, _ = await share(client, pair)
    pid = int(path.split("/")[-1])
    invite = await call(client, host, "PUT", path + "/share", json={"friends_only": False})
    await call(client, guest, "POST", path + "/join", json={"code": invite["code"]})
    install = str(uuid4())
    await call(client, guest, "PUT", "/api/users/me/push-token",
               json={"push_token": "guest-device", "installation": install})
    await call(client, host, "PUT", "/api/users/me/push-token", json={"push_token": "host-device"})
    now = datetime.now(timezone.utc).replace(microsecond=0)
    start = now + timedelta(hours=1)
    schedule = "/api/users/me/reminder-schedule"
    async def report(time):
        await call(client, guest, "PUT", schedule, 204,
                   json={"recipient_id": uid, "installation": install, "starts": {str(pid): int(time.timestamp())}})
    await call(client, guest, "PUT", schedule, 409, json={"recipient_id": uid, "installation": str(uuid4()), "starts": {}})
    await call(client, guest, "PUT", schedule, 409,
               json={"recipient_id": uid + 1, "installation": install, "starts": {}})
    await report(start + timedelta(hours=1))
    edit = dict(title="Private lunch", start_time=start.isoformat(),
                location=dict(name="Secret doors", latitude=0, longitude=0))
    await call(client, guest, "PUT", path, 403, json=edit)
    await call(client, host, "PUT", path, json=edit)

    async def tick(at, arrival):
        async with journey_session() as db:
            result = await deliver_one(db, at, arrival, push_notification_client)
            await db.commit()
            return result

    assert await tick(now, False)
    request = transport.send_notification.await_args.args[0]
    assert request.device_token == "guest-device"
    assert request.message["recipient_id"] == uid and request.message["plan_id"] == pid
    assert request.message["aps"]["category"] == "PLAN_UPDATED"
    assert request.message["aps"]["content-available"] == 1
    assert "Secret doors" not in str(request.message) and "Private lunch" not in str(request.message)
    await call(client, host, "PUT", path, json=edit)
    assert not await tick(now, False)
    assert not await tick(now, True)
    if confirmed:
        await report(start)
    else:
        transport.send_notification.return_value = SimpleNamespace(is_successful=False)
        assert await tick(start, True)
        assert not await tick(start, True)
        transport.send_notification.return_value = SimpleNamespace(is_successful=True)
    assert await tick(start + timedelta(seconds=5), True)
    assert not await tick(start + timedelta(seconds=6), True)
    assert transport.send_notification.await_count == (1 if confirmed else 3)
    if not confirmed:
        arrival = transport.send_notification.await_args.args[0]
        assert arrival.time_to_live == 55
        assert arrival.message["aps"]["category"] == "PLAN_ARRIVAL"
        assert arrival.collapse_key != request.collapse_key


@pytest.mark.parametrize("action", ["cancel", "leave", "reschedule", "expire"])
async def test_server_arrival_revalidates_at_delivery(client, pair, action):
    from unittest.mock import AsyncMock
    from uuid import uuid4
    from app.services.plan_push import deliver_one

    (host, _), (guest, _) = pair
    path, _ = await share(client, pair)
    invite = await call(client, host, "PUT", path + "/share", json={"friends_only": False})
    await call(client, guest, "POST", path + "/join", json={"code": invite["code"]})
    await call(client, guest, "PUT", "/api/users/me/push-token",
               json={"push_token": "guest-device", "installation": str(uuid4())})
    prior = datetime.now(timezone.utc).replace(microsecond=0) + timedelta(hours=1)
    edit = dict(title="Lunch", start_time=prior.isoformat(), location=dict(name="Park", latitude=0, longitude=0))
    await call(client, host, "PUT", path, json=edit)
    if action == "leave":
        await call(client, guest, "DELETE", path + "/leave", 204)
    elif action == "cancel":
        await call(client, host, "PUT", path, json=edit | {"status": "cancelled"})
    elif action == "reschedule":
        edit["start_time"] = (prior + timedelta(hours=1)).isoformat()
        await call(client, host, "PUT", path, json=edit)
    else:
        prior += timedelta(seconds=60)
    sender = AsyncMock()
    async with journey_session() as db:
        assert not await deliver_one(db, prior, True, sender)
    sender.send_notification.assert_not_awaited()
