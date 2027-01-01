import pytest

pytestmark = pytest.mark.asyncio


async def test_create_user(registered):
    assert registered["access_token"]
    assert registered["refresh_token"]
    assert registered["token_type"] == "bearer"


async def test_create_user_duplicate_username(client, registered):
    response = await client.post("/api/auth/signup", json={
        "username": "testuser", "display_name": "Another User",
        "email": "other@example.com", "password": "Testpass1",
    })
    assert response.status_code == 400
    assert "already registered" in response.json()["detail"]


async def test_login(client, registered):
    response = await client.post("/api/auth/login/username", data={
        "username": "testuser", "password": "Testpass1",
    })
    assert response.status_code == 200
    assert response.json()["access_token"]
    assert response.json()["token_type"] == "bearer"


async def test_login_wrong_password(client, registered):
    response = await client.post("/api/auth/login/username", data={
        "username": "testuser", "password": "wrongpassword",
    })
    assert response.status_code == 401
    assert "Incorrect username or password" in response.json()["detail"]


async def test_read_users_me(client, registered):
    response = await client.get("/api/users/me")
    assert response.status_code == 200
    assert response.json()["email"] == "test@example.com"
    assert response.json()["username"] == "testuser"
    assert response.json()["id"] > 0


async def test_signup_availability_matches_registration(client, registered):
    for name, expected in [("testuser", False), ("newuser", True)]:
        check = await client.get("/api/auth/validate-username/" + name)
        assert check.status_code == 200
        assert check.json()["available"] is expected

    for email, expected in [("TEST@example.com", False), ("test+plus@example.com", True),
                            ("t_st@example.com", True)]:
        check = await client.get("/api/auth/validate-email/" + email)
        assert check.status_code == 200
        assert check.json()["available"] is expected
    for invalid in ["no-domain", "a@example..com", "abc@@example.com"]:
        check = await client.get("/api/auth/validate-email/" + invalid)
        assert check.status_code == 400


async def test_email_signup_then_retry_profile_image(client, monkeypatch):
    from app.api.routers import users
    from fastapi import HTTPException

    payload = dict(username="firstphoto", display_name="First", email="first+photo@example.com",
                   password="Testpass1")
    registered = await client.post("/api/auth/signup", json=payload)
    assert registered.status_code == 200
    headers = {"Authorization": "Bearer " + registered.json()["access_token"]}
    calls = []

    async def store(file, user_id):
        calls.append(user_id)
        if len(calls) == 1:
            raise HTTPException(503, "Unavailable")
        return "https://example.invalid/profile.jpg"

    monkeypatch.setattr(users, "store_profile_image", store)
    for status, has_photo in [(503, False), (200, True)]:
        response = await client.post("/api/users/profile-image", headers=headers,
                                     files={"file": ("test.jpg", b"image", "image/jpeg")})
        assert response.status_code == status
        profile = (await client.get("/api/users/me", headers=headers)).json()
        assert profile["id"] == calls[0]
        assert bool(profile["profile_image_url"]) is has_photo
    assert calls == [profile["id"], profile["id"]]
    assert (await client.post("/api/auth/login/email", data={"email": payload["email"],
                                                             "password": "wrongpass"})).status_code == 401
    restored = await client.post("/api/auth/login/email", data={"email": payload["email"],
                                                               "password": payload["password"]})
    assert restored.status_code == 200


async def test_plan_activity_requires_current_installation_and_account(client, registered):
    from uuid import uuid4

    account = (await client.get("/api/users/me")).json()["id"]
    install = str(uuid4()).upper()
    path = "/api/users/me/plan-activity"
    device = {"recipient_id": account, "installation": install}
    registration = {**device, "token": "ab" * 32}
    assert (await client.put(path, json=registration)).status_code == 409
    response = await client.put("/api/users/me/push-token", json={"push_token": "test", "installation": install})
    assert response.status_code == 200
    assert (await client.put(path, json=registration)).status_code == 204
    assert (await client.put(path, json={**registration, "recipient_id": account + 1})).status_code == 409
    assert (await client.put(path, json={**registration, "occurrence": str(uuid4())})).status_code == 409
    assert (await client.put(path, json={**registration, "token": "../invalid"})).status_code == 422
    assert (await client.put(path, json=device)).status_code == 204
    assert (await client.put("/api/users/me/reminder-schedule", json={**device, "starts": {}})).status_code == 204
