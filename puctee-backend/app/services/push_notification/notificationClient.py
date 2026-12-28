import os
import logging
import ssl
import tempfile
from aioapns import APNs, NotificationRequest, PushType
from app.core.config import settings

logger = logging.getLogger(__name__)

class notificationClient:
    def __init__(self):
        self.client = None
        self._key_path = None

    def _materialize_key_file(self) -> str:
        if not settings.APNS_AUTH_KEY.strip():
            raise RuntimeError(
                "APNS_AUTH_KEY is not configured. Set it to the contents of the Apple .p8 key."
            )

        # Restore real newlines if the env var was stored with literal "\n" escapes.
        key_pem = settings.APNS_AUTH_KEY.replace("\\n", "\n")
        with tempfile.NamedTemporaryFile(suffix=".p8", delete=False) as tf:
            tf.write(key_pem.encode())
            return tf.name

    def _initialize_client(self):
        try:
            if not self._key_path or not os.path.exists(self._key_path):
                self._key_path = self._materialize_key_file()
            key_path = self._key_path

            # SSL context configuration
            ssl_context = ssl.create_default_context()
            ssl_context.check_hostname = False
            ssl_context.verify_mode = ssl.CERT_NONE

            # Initialize APNs client
            self.client = APNs(
                key=key_path,
                key_id=settings.APNS_AUTH_KEY_ID,
                team_id=settings.APNS_TEAM_ID,
                topic=settings.APNS_BUNDLE_ID,
                use_sandbox=settings.APNS_USE_SANDBOX,
                ssl_context=ssl_context
            )

            logger.info("Successfully initialized APNs client")
        except Exception:
            logger.error("Failed to initialize APNs client")
            raise

    async def send_notification(
        self,
        device_token: str,
        title: str,
        body: str,
        data: dict = None,
        sound: str = "default",
        badge: int = None,
        category: str = None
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
            if badge is not None:
                aps_payload["badge"] = badge
            if category:
                aps_payload["category"] = category
                alert.update({"title-loc-key": title, "loc-key": body})

            request = NotificationRequest(
                device_token=device_token,
                message={"aps": aps_payload, **(data or {})},
                push_type=PushType.ALERT,
            )
            response = await self.client.send_notification(request)
            if not response.is_successful:
                logger.warning("APNs rejected a notification")
            return response.is_successful
        except Exception:
            logger.error("Could not send push notification")
            return False
