from pathlib import Path
from fastapi import APIRouter
from fastapi.responses import FileResponse

router = APIRouter()


@router.get("/invite")
async def invite():
    # The secret stays in the URL fragment, outside HTTP requests and logs.
    return FileResponse(Path(__file__).parents[2] / "templates/invite.html",
                        headers={"Referrer-Policy": "no-referrer", "Cache-Control": "no-store"})
