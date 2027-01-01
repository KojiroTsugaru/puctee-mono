import logging
import ssl
import tempfile
from aioapns import APNs, NotificationRequest, PushType
from app.core.config import settings

logger = logging.getLogger(__name__)

class notificationClient:
    def __init__(self):
        self.client = None

    def _initialize_client(self, topic=None):
        if not settings.APNS_AUTH_KEY.strip():
            raise RuntimeError("APNS_AUTH_KEY is not configured")
        # aioapns reads the PEM synchronously during construction. Remove the
        # owner-only file on both success and failure, before any network I/O.
        with tempfile.NamedTemporaryFile(suffix=".p8") as key:
            key.write(settings.APNS_AUTH_KEY.replace("\\n", "\n").encode())
            key.flush()
            self.client = APNs(
                key=key.name,
                key_id=settings.APNS_AUTH_KEY_ID,
                team_id=settings.APNS_TEAM_ID,
                topic=topic or settings.APNS_BUNDLE_ID,
                use_sandbox=settings.APNS_USE_SANDBOX,
                ssl_context=ssl.create_default_context(),
            )

    async def send_notification(
        self,
        device_token: str,
        title: str,
        body: str,
        data: dict = None,
        sound: str = "default",
        badge: int = None,
        category: str = None,
        *,
        background_refresh: bool = False,
        collapse_key: str | None = None,
        ttl: int | None = None,
    ) -> bool:
        """
        Send push notification
        
        Args:
            device_token (str): Device token
            title (str): Notification title
            body (str): Notification body
            data (dict, optional): Additional data
            sound (str, optional): Notification sound
            badge (int, optional): Badge count
            category (str, optional): Notification category identifier
            
        Returns:
            bool: True on successful send, False on failure
        """
        try:
            if not self.client:
                self._initialize_client()

            # Keep the English fallback for older clients. The current app
            # translates these keys locally, including on the lock screen.
            alert = {"title": title, "body": body}
            aps_payload = {"alert": alert, "sound": sound}
            if background_refresh:
                aps_payload["content-available"] = 1
            if badge is not None:
                aps_payload["badge"] = badge
            if category:
                aps_payload["category"] = category
                alert.update({"title-loc-key": title, "loc-key": body})

            request = NotificationRequest(
                device_token=device_token,
                message={"aps": aps_payload, **(data or {})},
                push_type=PushType.ALERT,
                collapse_key=collapse_key,
                time_to_live=ttl,
            )
            response = await self.client.send_notification(request)
            if not response.is_successful:
                logger.warning("APNs rejected a notification")
            return response.is_successful
        except Exception:
            logger.error("Could not send push notification")
            return False
