import pytest

pytestmark = pytest.mark.asyncio


async def test_create_user(registered):
    assert registered["access_token"]
    assert registered["refresh_token"]
    assert registered["token_type"] == "bearer"


async def test_create_user_duplicate_username(client, registered):
    response = await client.post("/api/auth/signup", json={
        "username": "testuser", "display_name": "Another User",
        "email": "other@example.com", "password": "testpassword",
    })
    assert response.status_code == 400
    assert "already registered" in response.json()["detail"]


async def test_login(client, registered):
    response = await client.post("/api/auth/login/username", data={
        "username": "testuser", "password": "testpassword",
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
