"""Guard both Alembic and the API before either creates a connection."""
import re

from sqlalchemy.engine import make_url
from sqlalchemy.exc import ArgumentError

PRODUCTION_REF = "tfpaghmrfsmdllfajdfu"
LEGACY_LOCATION_REF = "qxgzeceqwpffzzpuygtm"
STAGING_ID = "662b509c-65d5-4512-87ec-89a2d26f232a"


def check_staging(settings, environ):
    name = environ.get("RAILWAY_ENVIRONMENT_NAME") or environ.get("RAILWAY_ENVIRONMENT")
    identity = environ.get("RAILWAY_ENVIRONMENT_ID")
    if name == "production" and identity != STAGING_ID and settings.ENVIRONMENT != "staging":
        return
    if not (name or identity or environ.get("RAILWAY_PROJECT_ID") or settings.ENVIRONMENT == "staging"):
        return

    def require(valid, field):
        if not valid:
            raise RuntimeError(f"Staging preflight failed: {field}")

    require(name == "staging-1" and identity == STAGING_ID and settings.ENVIRONMENT == "staging",
            "Railway environment")
    ref = environ.get("STAGING_SUPABASE_PROJECT_REF", "")
    require(re.fullmatch("[a-z]{20}", ref) and ref not in (PRODUCTION_REF, LEGACY_LOCATION_REF), "expected project")
    api = f"https://{ref}.supabase.co"
    require(settings.SUPABASE_URL.rstrip("/") == api, "Supabase API/storage")
    require(settings.SUPABASE_JWKS_URL == api + "/auth/v1/.well-known/jwks.json", "JWKS")
    require(settings.SUPABASE_STORAGE_BUCKET == "images" and settings.SUPABASE_SECRET_KEY
            and not settings.SUPABASE_SERVICE_ROLE_KEY, "storage credentials")
    require(settings.APNS_USE_SANDBOX and settings.APNS_BUNDLE_ID == "com.ktsugaru.puctee", "APNs")
    try:
        db = make_url(settings.DATABASE_URL)
    except (ValueError, ArgumentError):
        raise RuntimeError("Staging preflight failed: database URL") from None
    # Query parameters can override the authority in both PostgreSQL drivers.
    direct = db.host == f"db.{ref}.supabase.co" and db.username == "postgres"
    pooled = (re.fullmatch(r"[a-z0-9-]+\.pooler\.supabase\.com", db.host or "")
              and db.username == f"postgres.{ref}")
    require(db.drivername in ("postgresql", "postgresql+asyncpg") and db.password
            and db.port in (None, 5432) and db.database == "postgres" and not db.query
            and (direct or pooled), "database")
