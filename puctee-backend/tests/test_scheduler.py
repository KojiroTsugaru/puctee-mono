import json
from datetime import datetime, timedelta, timezone

import pytest

from app.services.scheduler.eventbridge_scheduler import (
    cancel_silent_for_plan, schedule_silent_for_plan,
)

pytestmark = pytest.mark.asyncio
KEY = {"Name": "puctee-plan-silent-42", "GroupName": "default"}


async def test_schedule_replaces_existing_lambda_trigger(scheduler_client):
    when = datetime.now(timezone.utc) + timedelta(hours=1)
    assert await schedule_silent_for_plan(42, when)
    scheduler_client.delete_schedule.assert_called_once_with(**KEY)
    scheduler_client.create_schedule.assert_called_once()
    params = scheduler_client.create_schedule.call_args.kwargs
    assert params["Name"] == KEY["Name"]
    assert params["ScheduleExpression"] == f"at({when:%Y-%m-%dT%H:%M:%S})"
    assert params["ScheduleExpressionTimezone"] == "UTC"
    assert params["Target"]["Arn"].endswith(":function:puctee-scheduler-trigger")
    assert json.loads(params["Target"]["Input"]) == {"plan_id": 42}
    scheduler_client.get_schedule.assert_called_once_with(**KEY)


async def test_cancel_missing_schedule_is_idempotent(scheduler_client):
    scheduler_client.exceptions.ResourceNotFoundException = LookupError
    scheduler_client.delete_schedule.side_effect = LookupError
    assert await cancel_silent_for_plan(42)
    scheduler_client.delete_schedule.assert_called_once_with(**KEY)


async def test_creation_failure_is_reported(scheduler_client):
    scheduler_client.create_schedule.side_effect = RuntimeError("offline")
    assert not await schedule_silent_for_plan(42, datetime.now(timezone.utc))
    scheduler_client.get_schedule.assert_not_called()
