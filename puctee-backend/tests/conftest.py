import os

import pytest
import pytest_asyncio
from httpx import ASGITransport, AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession, create_async_engine

# Avoid ambient credentials and instance metadata during scheduler import.
os.environ.update(AWS_ACCESS_KEY_ID="test", AWS_SECRET_ACCESS_KEY="test",
                  AWS_EC2_METADATA_DISABLED="true")

from app.db.base import Base
from app.db.session import get_db
from app.main import app


@pytest_asyncio.fixture
async def client():
    # The migration check provides an upgraded database. Keep standalone tests
    # self-contained when running without PostgreSQL.
    url = os.getenv("MIGRATED_TEST_DB")
    engine = create_async_engine(url or "sqlite+aiosqlite:///:memory:")
    try:
        async with engine.connect() as connection:
            if not url:
                await connection.run_sync(Base.metadata.create_all)
                await connection.commit()
            transaction = await connection.begin()

            async def override_get_db():
                async with AsyncSession(connection, expire_on_commit=False,
                                        join_transaction_mode="create_savepoint") as session:
                    yield session

            app.dependency_overrides[get_db] = override_get_db
            try:
                async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
                    yield http
            finally:
                app.dependency_overrides.pop(get_db, None)
                await transaction.rollback()
    finally:
        await engine.dispose()


@pytest_asyncio.fixture
async def registered(client):
    response = await client.post("/api/auth/signup", json={
        "username": "testuser", "display_name": "Test User",
        "email": "test@example.com", "password": "testpassword",
    })
    assert response.status_code == 200, response.text
    tokens = response.json()
    client.headers["Authorization"] = f"Bearer {tokens['access_token']}"
    return tokens


@pytest.fixture(autouse=True)
def scheduler_client(monkeypatch):
    from unittest.mock import Mock
    from app.services.scheduler.eventbridge_scheduler import eventbridge_scheduler

    client = Mock(spec=["create_schedule", "delete_schedule", "get_schedule", "exceptions"])
    monkeypatch.setattr(eventbridge_scheduler, "scheduler_client", client)
    return client
