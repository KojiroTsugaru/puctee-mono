import io

import pytest
from fastapi import HTTPException, UploadFile
from PIL import Image

from app.core import storage


class _Response:
    def raise_for_status(self) -> None:
        return None


class _Client:
    def __init__(self, calls: list, **kwargs):
        self.calls = calls

    async def __aenter__(self):
        return self

    async def __aexit__(self, *args):
        return None

    async def post(self, url, *, content, headers):
        self.calls.append((url, content, headers))
        return _Response()


@pytest.mark.asyncio
async def test_profile_upload_uses_supabase_and_returns_public_url(monkeypatch):
    calls = []
    monkeypatch.setattr(storage.settings, "SUPABASE_URL", "https://project.supabase.co/")
    monkeypatch.setattr(storage.settings, "SUPABASE_SECRET_KEY", "")
    monkeypatch.setattr(storage.settings, "SUPABASE_SERVICE_ROLE_KEY", "secret")
    monkeypatch.setattr(storage.settings, "SUPABASE_STORAGE_BUCKET", "public images")
    monkeypatch.setattr(
        storage.httpx,
        "AsyncClient",
        lambda **kwargs: _Client(calls, **kwargs),
    )

    image_buffer = io.BytesIO()
    Image.new("RGBA", (10, 10), (255, 0, 0, 128)).save(image_buffer, "PNG")
    upload = UploadFile(filename="avatar.png", file=io.BytesIO(image_buffer.getvalue()))

    url = await storage.upload_profile_image(upload, user_id=42)

    assert url == (
        "https://project.supabase.co/storage/v1/object/public/"
        "public%20images/profile_images/42.jpg"
    )
    request_url, body, headers = calls[0]
    assert request_url.endswith("/storage/v1/object/public%20images/profile_images/42.jpg")
    assert body.startswith(b"\xff\xd8")
    assert headers["Content-Type"] == "image/jpeg"
    assert headers["x-upsert"] == "true"
    assert headers["Authorization"] == "Bearer secret"


@pytest.mark.asyncio
async def test_upload_requires_server_side_storage_credentials(monkeypatch):
    monkeypatch.setattr(storage.settings, "SUPABASE_SECRET_KEY", "")
    monkeypatch.setattr(storage.settings, "SUPABASE_SERVICE_ROLE_KEY", "")

    with pytest.raises(HTTPException) as error:
        await storage.upload_proof_image(b"image", "a" * 32 + ".jpg")

    assert error.value.status_code == 503


def test_retired_profile_links_are_hidden_without_erasing_the_original():
    from sqlalchemy import create_engine, select, text
    from sqlalchemy.orm import Session

    from app.models import User

    legacy = "https://puctee-images.s3.ap-northeast-1.amazonaws.com/profile_images/1_old.jpg"
    current = "https://project.supabase.co/storage/v1/object/public/images/profile_images/1.jpg"
    engine = create_engine("sqlite://")
    User.__table__.create(engine)
    with Session(engine) as db:
        db.add(User(id=1, profile_image_url=legacy))
        db.commit()
        user = db.get(User, 1)
        assert user.profile_image_url is None
        assert db.scalar(text("SELECT profile_image_url FROM users WHERE id = 1")) == legacy

        user.profile_image_url = current
        db.commit()
        assert db.scalar(select(User.profile_image_url)) == current


@pytest.mark.asyncio
@pytest.mark.parametrize("public", [False, True])
async def test_penalty_proof_requires_private_bucket(monkeypatch, public):
    import httpx
    calls = []
    monkeypatch.setattr(storage.settings, "SUPABASE_URL", "https://project.supabase.co")
    monkeypatch.setattr(storage.settings, "SUPABASE_SECRET_KEY", "sb_secret_test")
    monkeypatch.setattr(storage.settings, "SUPABASE_STORAGE_BUCKET", "images")
    monkeypatch.setattr(storage.settings, "SUPABASE_PROOF_BUCKET", "proofs")
    def respond(request):
        calls.append(request)
        assert request.headers["apikey"] == "sb_secret_test"
        assert "Authorization" not in request.headers
        return httpx.Response(200, json={"public": public})
    client = httpx.AsyncClient
    monkeypatch.setattr(storage.httpx, "AsyncClient",
                        lambda **kw: client(transport=httpx.MockTransport(respond), **kw))
    key = "1" * 32 + ".jpg"
    if public:
        with pytest.raises(HTTPException):
            await storage.upload_proof_image(b"proof", key)
        assert len(calls) == 1
        return
    await storage.upload_proof_image(b"proof", key)
    assert calls[-1].url.path == "/storage/v1/object/proofs/" + key
    assert calls[-1].content == b"proof"
    await storage.read_proof_image(key)
    assert calls[-1].url.path == "/storage/v1/object/authenticated/proofs/" + key
    await storage.delete_proof_image(key)
    assert calls[-1].method == "DELETE" and calls[-1].url.path == "/storage/v1/object/proofs"


@pytest.mark.asyncio
@pytest.mark.parametrize("fail", [True, False])
async def test_apns_verified_pool_and_ephemeral_key(monkeypatch, fail):
    import importlib
    from pathlib import Path
    import ssl
    module = importlib.import_module("app.services.push_notification.notificationClient")
    for field in ("APNS_AUTH_KEY", "APNS_AUTH_KEY_ID", "APNS_TEAM_ID", "APNS_BUNDLE_ID"):
        monkeypatch.setattr(module.settings, field, "fixture")
    constructor = module.APNs
    paths = []

    def inspect(**kwargs):
        path = Path(kwargs["key"])
        paths.append(path)
        assert path.stat().st_mode & 0o077 == 0
        if fail:
            raise ValueError("bad key")
        return constructor(**kwargs)

    monkeypatch.setattr(module, "APNs", inspect)
    sender = module.notificationClient()
    if fail:
        with pytest.raises(ValueError):
            sender._initialize_client()
    else:
        sender._initialize_client()
        pool = sender.client.pool
        assert pool.key == "fixture"
        assert pool.ssl_context.check_hostname and pool.ssl_context.verify_mode == ssl.CERT_REQUIRED
    assert len(paths) == 1 and not paths[0].exists()


@pytest.mark.asyncio
async def test_apns_rejects_untrusted_and_wrong_hostname(tmp_path, monkeypatch):
    """Drive TLS in memory. No APNs endpoint or real key is involved."""
    import ssl
    from datetime import datetime, timedelta
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from app.services.push_notification.notificationClient import notificationClient

    for field in ("APNS_AUTH_KEY", "APNS_AUTH_KEY_ID", "APNS_TEAM_ID", "APNS_BUNDLE_ID"):
        monkeypatch.setattr(storage.settings, field, "fixture")
    sender = notificationClient()
    sender._initialize_client()
    context = sender.client.pool.ssl_context
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "fixture.invalid")])
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(1).not_valid_before(datetime.utcnow() - timedelta(days=1))
            .not_valid_after(datetime.utcnow() + timedelta(days=1))
            .add_extension(x509.SubjectAlternativeName([x509.DNSName("fixture.invalid")]), critical=False)
            .sign(key, hashes.SHA256()))
    pem = cert.public_bytes(serialization.Encoding.PEM)
    path = tmp_path / "local-test.pem"
    path.write_bytes(pem + key.private_bytes(serialization.Encoding.PEM,
                                            serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.load_cert_chain(path)

    def handshake(host):
        inbound, outbound = ssl.MemoryBIO(), ssl.MemoryBIO()
        client = context.wrap_bio(inbound, outbound, server_hostname=host)
        peer = server.wrap_bio(outbound, inbound, server_side=True)
        for _ in range(10):
            try:
                client.do_handshake()
                return
            except ssl.SSLWantReadError:
                try:
                    peer.do_handshake()
                except ssl.SSLWantReadError:
                    pass
        pytest.fail("TLS handshake stalled")

    with pytest.raises(ssl.SSLCertVerificationError):
        handshake("fixture.invalid")
    context.load_verify_locations(cadata=pem.decode())
    with pytest.raises(ssl.SSLCertVerificationError):
        handshake("mismatch.invalid")
    handshake("fixture.invalid")
