import io
import logging
import re
from urllib.parse import quote

import httpx
from anyio import to_thread
from fastapi import HTTPException, UploadFile
from PIL import Image

from app.core.config import settings


logger = logging.getLogger(__name__)


def _storage_config() -> tuple[str, str, str]:
    storage_key = settings.SUPABASE_SECRET_KEY or settings.SUPABASE_SERVICE_ROLE_KEY
    if (
        not settings.SUPABASE_URL
        or not storage_key
        or not settings.SUPABASE_STORAGE_BUCKET
    ):
        raise HTTPException(
            status_code=503,
            detail="Supabase Storage is not configured",
        )
    return (
        settings.SUPABASE_URL.rstrip("/"),
        storage_key,
        settings.SUPABASE_STORAGE_BUCKET,
    )


async def compress_image(file: UploadFile, max_size: tuple[int, int] = (800, 800)) -> bytes:
    raw = await file.read()

    def _sync_compress(data: bytes) -> bytes:
        with Image.open(io.BytesIO(data)) as image:
            image.thumbnail(max_size, Image.Resampling.LANCZOS)
            # JPEG cannot encode alpha channels, so flatten transparent images first.
            if image.mode in ("RGBA", "LA") or "transparency" in image.info:
                rgba_image = image.convert("RGBA")
                background = Image.new("RGB", rgba_image.size, "white")
                background.paste(rgba_image, mask=rgba_image.getchannel("A"))
                image = background
            else:
                image = image.convert("RGB")

            output = io.BytesIO()
            image.save(output, format="JPEG", quality=85, optimize=True)
            return output.getvalue()

    try:
        return await to_thread.run_sync(_sync_compress, raw)
    except (OSError, ValueError) as exc:
        raise HTTPException(status_code=400, detail="Invalid image file") from exc


async def _upload_object(object_path: str, data: bytes, content_type: str) -> str:
    supabase_url, storage_key, bucket = _storage_config()
    encoded_bucket = quote(bucket, safe="")
    encoded_path = quote(object_path, safe="/")
    upload_url = f"{supabase_url}/storage/v1/object/{encoded_bucket}/{encoded_path}"
    headers = {
        "apikey": storage_key,
        "Content-Type": content_type,
        "x-upsert": "true",
    }
    # Legacy service_role keys are JWTs and Storage expects them as a bearer
    # token. Modern sb_secret keys belong only in the apikey header.
    if not storage_key.startswith("sb_secret_"):
        headers["Authorization"] = f"Bearer {storage_key}"

    try:
        async with httpx.AsyncClient(timeout=30.0) as client:
            response = await client.post(upload_url, content=data, headers=headers)
            response.raise_for_status()
    except httpx.HTTPStatusError as exc:
        logger.exception("Supabase Storage rejected an image upload")
        raise HTTPException(status_code=502, detail="Image storage upload failed") from exc
    except httpx.RequestError as exc:
        logger.exception("Supabase Storage request failed")
        raise HTTPException(status_code=502, detail="Image storage is unavailable") from exc

    return f"{supabase_url}/storage/v1/object/public/{encoded_bucket}/{encoded_path}"


async def upload_profile_image(file: UploadFile, user_id: int) -> str:
    compressed_image = await compress_image(file)
    return await _upload_object(
        object_path=f"profile_images/{user_id}.jpg",
        data=compressed_image,
        content_type="image/jpeg",
    )


async def _private_proof(method: str, key: str, data: bytes | None = None) -> bytes:
    url, secret, avatars = _storage_config()
    legacy = re.fullmatch(r"penalty_proof_images/[0-9]+_[0-9]+\.jpg", key)
    if legacy and method in {"DELETE", "GET"}:
        if not url.startswith("https://"):
            raise HTTPException(503, "Legacy storage is unavailable")
        bucket = avatars
    else:
        bucket = settings.SUPABASE_PROOF_BUCKET.strip()
        if (not bucket or bucket == avatars or not url.startswith("https://")
                or not re.fullmatch(r"[0-9a-f]{32}\.jpg", key)):
            raise HTTPException(503, "Private proof storage is unavailable")
    bucket = quote(bucket, safe="")
    headers = {"apikey": secret}
    if not secret.startswith("sb_secret_"):
        headers["Authorization"] = f"Bearer {secret}"
    try:
        async with httpx.AsyncClient(timeout=15.0, headers=headers) as client:
            if method != "DELETE" and not legacy:
                info = await client.get(f"{url}/storage/v1/bucket/{bucket}")
                info.raise_for_status()
                if info.json().get("public") is not False:
                    raise HTTPException(503, "Private proof storage is unavailable")
            if method == "DELETE":
                # Supabase's batch removal is idempotent, including absent keys.
                result = await client.request("DELETE", f"{url}/storage/v1/object/{bucket}",
                                              json={"prefixes": [key]})
            elif method == "POST":
                result = await client.post(f"{url}/storage/v1/object/{bucket}/{key}", content=data,
                                           headers={"Content-Type": "image/jpeg", "x-upsert": "false"})
            else:
                result = await client.get(f"{url}/storage/v1/object/authenticated/{bucket}/{key}")
            result.raise_for_status()
            return result.content
    except (httpx.HTTPError, ValueError):
        raise HTTPException(503, "Private proof storage is unavailable") from None


async def upload_proof_image(image_data: bytes, key: str):
    await _private_proof("POST", key, image_data)


async def read_proof_image(key: str) -> bytes:
    return await _private_proof("GET", key)


async def delete_proof_image(key: str):
    await _private_proof("DELETE", key)
