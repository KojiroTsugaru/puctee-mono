import os

from pydantic_settings import BaseSettings

from app.core.staging import check_staging


class Settings(BaseSettings):
    # Database (Neon/Supabase PostgreSQL)
    DATABASE_URL: str
    
    # Security
    SECRET_KEY: str
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 30
    ALGORITHM: str = "HS256"

    # One pair of approved clients per deployment. Unset providers fail closed.
    APPLE_CLIENT_ID: str = ""
    APPLE_TEAM_ID: str = ""
    APPLE_KEY_ID: str = ""
    APPLE_PRIVATE_KEY: str = ""
    APPLE_TOKEN_KEY: str = ""
    GOOGLE_IOS_CLIENT_ID: str = ""
    GOOGLE_SERVER_CLIENT_ID: str = ""

    # Redis (use Upstash Redis or Railway Redis)
    # Optional if using Supabase Realtime
    REDIS_URL: str = ""

    # Supabase (Realtime and Storage)
    SUPABASE_URL: str = ""
    SUPABASE_ANON_KEY: str = ""
    SUPABASE_PUBLISHABLE_KEY: str = ""
    SUPABASE_SECRET_KEY: str = ""
    # Keep this server-only. Never expose the service-role key to the iOS app.
    SUPABASE_SERVICE_ROLE_KEY: str = ""
    SUPABASE_JWKS_URL: str = ""
    # Proofs require a separate private bucket. Only avatars use public URLs.
    SUPABASE_PROOF_BUCKET: str = ""
    SUPABASE_STORAGE_BUCKET: str = "images"

    # APNs settings
    # APNS_AUTH_KEY: full contents of the .p8 auth key (PEM). Provided via env var.
    # If the value contains literal "\n" sequences (common when pasting into single-line env editors),
    # they are converted back to real newlines at use time.
    # Keep this optional so missing push-notification configuration does not
    # prevent the rest of the API from starting.
    APNS_AUTH_KEY: str = ""
    APNS_AUTH_KEY_ID: str
    APNS_TEAM_ID: str
    APNS_BUNDLE_ID: str
    APNS_USE_SANDBOX: bool
    PLAN_ACTIVITIES_ENABLED: bool = False

    # Environment
    ENVIRONMENT: str = "development"

    class Config:
        env_file = (".env", ".env.local")
        # Deployment environments can contain platform-provided variables that
        # are unrelated to this service. They should not prevent startup.
        extra = "ignore"
        hide_input_in_errors = True

settings = Settings()

check_staging(settings, os.environ)
