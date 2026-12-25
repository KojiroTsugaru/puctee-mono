from app.services.push_notification.notificationClient import notificationClient

# Create singleton instance
push_notification_client = notificationClient()

# Send friend invite notification
async def send_friend_invite_notification(device_token: str, sender_username: str, invite_id: int) -> bool:
    """
    Send friend invite notification
    
    Args:
        device_token (str): Device token
        sender_username (str): Username of the user who sent the invite
        invite_id (int): Invite ID
        
    Returns:
        bool: True on successful send, False on failure
    """
    return await push_notification_client.send_notification(
        device_token=device_token,
        title="New Friend Request",
        body=f"{sender_username} sent you a friend request",
        data={
            "invite_id": invite_id,
            "category": "FRIEND_INVITE"
        }
    )

# Send plan invite notification
async def send_plan_invite_notification(device_token: str, title: str, body: str, plan_id: int = None) -> bool:
    """
    Send plan invite notification
    
    Args:
        device_token (str): Device token
        title (str): Notification title
        body (str): Notification body
        plan_id (int, optional): Plan ID
        
    Returns:
        bool: True on successful send, False on failure
    """
    data = {"category": "PLAN_INVITE"}
    if plan_id:
        data["plan_id"] = plan_id
        
    return await push_notification_client.send_notification(
        device_token=device_token,
        title=title,       
        body=body,
        data=data
    )
    
# Send penalty approval request notification
async def send_penalty_approval_request_notification(device_token: str, requesting_user_name: str, request_id: int, plan_title: str) -> bool:
    """
    Send penalty approval request notification
    
    Args:
        device_token (str): Device token
        requesting_user_name (str): Name of the user requesting approval
        request_id (int): ID of the penalty approval request
        plan_title (str): Title of the plan
        
    Returns:
        bool: True on successful send, False on failure
    """
    return await push_notification_client.send_notification(
        device_token=device_token,
        title="Penalty Approval Request",
        body=f"{requesting_user_name} is asking for penalty approval for {plan_title}!",
        category="PENALTY_APPROVAL_REQUEST",
        data={
            "request_id": request_id
        }
    )
