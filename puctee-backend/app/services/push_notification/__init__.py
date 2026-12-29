from app.services.push_notification.notificationClient import notificationClient

push_notification_client = notificationClient()


async def send_friend_invite_notification(device_token: str, recipient_id: int, invite_id: int) -> bool:
    return await push_notification_client.send_notification(
        device_token=device_token,
        title="Friend request",
        body="Open Puctee to respond.",
        category="FRIEND_INVITE",
        data={"invite_id": invite_id, "recipient_id": recipient_id, "category": "FRIEND_INVITE"},
    )


async def send_penalty_approval_request_notification(device_token: str, recipient_id: int, request_id: int) -> bool:
    return await push_notification_client.send_notification(
        device_token=device_token,
        title="Review proof",
        body="Open Puctee to review a submission.",
        category="PENALTY_APPROVAL_REQUEST",
        data={"request_id": request_id, "recipient_id": recipient_id},
    )
