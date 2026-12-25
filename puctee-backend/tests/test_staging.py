from types import SimpleNamespace

import pytest

from app.core.staging import check_staging, LEGACY_LOCATION_REF, PRODUCTION_REF, STAGING_ID

REF = "abcdefghijklmnopqrst"
API = f"https://{REF}.supabase.co"
ENV = dict(RAILWAY_ENVIRONMENT_NAME="staging-1", RAILWAY_ENVIRONMENT_ID=STAGING_ID,
           STAGING_SUPABASE_PROJECT_REF=REF)
DIRECT = f"postgresql://postgres:private@db.{REF}.supabase.co:5432/postgres"
POOL = f"postgresql+asyncpg://postgres.{REF}:private@aws-0-us-west-1.pooler.supabase.com:5432/postgres"


def config(**changes):
    values = dict(ENVIRONMENT="staging", DATABASE_URL=DIRECT, SUPABASE_URL=API,
                  SUPABASE_JWKS_URL=API + "/auth/v1/.well-known/jwks.json",
                  SUPABASE_STORAGE_BUCKET="images", SUPABASE_SECRET_KEY="test",
                  SUPABASE_SERVICE_ROLE_KEY="", APNS_USE_SANDBOX=True,
                  APNS_BUNDLE_ID="com.ktsugaru.puctee")
    return SimpleNamespace(**(values | changes))


def test_allowed():
    check_staging(config(), ENV)
    check_staging(config(DATABASE_URL=POOL), ENV)
    check_staging(config(ENVIRONMENT="development"), {})
    check_staging(config(ENVIRONMENT="production"), {"RAILWAY_ENVIRONMENT_NAME": "production"})


@pytest.mark.parametrize("changes", [
    dict(DATABASE_URL=url) for url in (
        "", "private", DIRECT.replace(REF, PRODUCTION_REF), POOL.replace(REF, PRODUCTION_REF),
        POOL.replace(".com", ".com.example"), DIRECT + "?host=other", POOL.replace("5432", "6543"),
    )
] + [dict(ENVIRONMENT="production"), dict(SUPABASE_URL=API.replace(REF, PRODUCTION_REF)),
     dict(SUPABASE_JWKS_URL=""), dict(APNS_USE_SANDBOX=False), dict(SUPABASE_SERVICE_ROLE_KEY="private")])
def test_rejects_mixed_settings(changes):
    with pytest.raises(RuntimeError, match="Staging preflight") as exc:
        check_staging(config(**changes), ENV)
    assert "private" not in str(exc.value)


@pytest.mark.parametrize("env", [{}, ENV | {"RAILWAY_ENVIRONMENT_NAME": "production"},
                                 ENV | {"STAGING_SUPABASE_PROJECT_REF": ""},
                                 ENV | {"STAGING_SUPABASE_PROJECT_REF": PRODUCTION_REF}])
def test_requires_independent_identity(env):
    with pytest.raises(RuntimeError):
        check_staging(config(), env)


def test_legacy_project_cannot_be_used_as_staging():
    legacy = API.replace(REF, LEGACY_LOCATION_REF)
    with pytest.raises(RuntimeError, match="expected project"):
        check_staging(config(DATABASE_URL=DIRECT.replace(REF, LEGACY_LOCATION_REF),
                             SUPABASE_URL=legacy,
                             SUPABASE_JWKS_URL=legacy + "/auth/v1/.well-known/jwks.json"),
                      ENV | {"STAGING_SUPABASE_PROJECT_REF": LEGACY_LOCATION_REF})
