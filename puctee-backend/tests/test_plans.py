from datetime import datetime, timedelta, timezone

import pytest

pytestmark = pytest.mark.asyncio


async def create_plan(client, title, **options):
    response = await client.post("/api/plans/create", json={
        **options,
        "title": title,
        "start_time": (datetime.now(timezone.utc) + timedelta(days=1)).isoformat(),
        "location": {"name": "Park", "latitude": 0, "longitude": 0},
        "penalty": {"content": "Coffee"},
    })
    assert response.status_code == 200, response.text
    return response.json()


async def test_create_plan(client, registered):
    plan = await create_plan(client, "Lunch")
    assert plan["id"] > 0
    assert plan["title"] == "Lunch"
    assert plan["participants"][0]["username"] == "testuser"


async def test_create_link_access(client, registered):
    plan = await create_plan(client, "Lunch", friends_only=False)
    share = (await client.get(f"/api/plans/{plan['id']}/share")).json()
    assert share["friends_only"] is False
    assert share["token"]


async def test_list_plans(client, registered):
    await create_plan(client, "Lunch")
    await create_plan(client, "Dinner")
    response = await client.post("/api/plans/list", json={})
    assert response.status_code == 200
    assert [plan["title"] for plan in response.json()] == ["Dinner", "Lunch"]


async def test_read_plan(client, registered):
    plan = await create_plan(client, "Lunch")
    response = await client.get(f"/api/plans/{plan['id']}")
    assert response.status_code == 200
    assert response.json()["title"] == "Lunch"


async def test_update_plan(client, registered):
    plan = await create_plan(client, "Lunch")
    path = f"/api/plans/{plan['id']}"
    response = await client.put(path, json={
        "title": "Dinner",
        "start_time": (datetime.now(timezone.utc) + timedelta(days=2)).isoformat(),
        "location": {"name": "Cafe", "latitude": 1, "longitude": 1},
        "penalty": {"content": "Coffee"},
    })
    assert response.status_code == 200, response.text
    assert (await client.get(path)).json()["title"] == "Dinner"


async def test_delete_plan(client, registered):
    plan = await create_plan(client, "Lunch")
    path = f"/api/plans/{plan['id']}"
    assert (await client.delete(path)).status_code == 204
    assert (await client.get(path)).status_code == 404


async def test_membership_requires_invitation_and_cannot_be_replayed(client, registered):
    plan = await create_plan(client, "Lunch")
    owner = plan["participants"][0]["id"]
    path = f"/api/plans/{plan['id']}"
    signup = await client.post("/api/auth/signup", json={
        "username": "guest", "display_name": "Guest",
        "email": "guest@example.com", "password": "Testpass1",
    })
    guest = {"Authorization": "Bearer " + signup.json()["access_token"]}
    guest_id = (await client.get("/api/users/me", headers=guest)).json()["id"]
    edit = {
        "title": "Lunch", "start_time": plan["start_time"],
        "location": {"name": "Park", "latitude": 0, "longitude": 0},
        "participants": [owner, guest_id],
    }
    assert (await client.put(path, headers=guest, json=edit)).status_code == 404
    invited = (await client.put(path, json=edit)).json()
    assert [p["id"] for p in invited["participants"]] == [owner]
    assert "invites" not in invited
    await client.put(path + "/share", json={"friends_only": False})
    data = {"token": (await client.get(path + "/share")).json()["token"]}
    assert (await client.post(path + "/join", headers=guest, json=data)).status_code == 200
    assert (await client.put(path, headers=guest, json=edit)).status_code == 403
    assert (await client.delete(f"{path}/members/{guest_id}")).status_code == 204
    assert (await client.post(path + "/join", headers=guest, json=data)).status_code == 403
    assert (await client.get(path, headers=guest)).status_code == 404
