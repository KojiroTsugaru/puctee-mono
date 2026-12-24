from datetime import datetime, timedelta, timezone

import pytest

pytestmark = pytest.mark.asyncio


async def create_plan(client, title):
    response = await client.post("/api/plans/create", json={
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
