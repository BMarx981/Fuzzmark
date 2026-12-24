"""Page pictures: a small JPEG of each scanned page, kept beside the project file.

A picture is named from its page's normalized URL, so a re-scan replaces it
and the pictures of pages that are gone can be named without listing the
folder. A page behind a login may show account details, so the folder
carries a `.gitignore` that keeps it out of version control. Uses OpenCV,
which the engine already depends on; no browser.
"""

from __future__ import annotations

import hashlib
import os
import threading
from pathlib import Path
from typing import Iterable, Optional

PICTURES_DIR = "thumbnails"
PICTURE_WIDTH = 640
JPEG_QUALITY = 75


def picture_name(url: str) -> str:
    """The file name of the picture of the page at `url`, a normalized URL.

    A hash, since a URL can be longer than a file name may be and can hold
    characters one can't.
    """
    return f"{hashlib.sha256(url.encode('utf-8', 'surrogatepass')).hexdigest()[:32]}.jpg"


def shrink(screenshot: bytes) -> bytes:
    """`screenshot`, an encoded image, as a JPEG at most `PICTURE_WIDTH` wide."""
    import cv2
    import numpy as np

    img = cv2.imdecode(np.frombuffer(screenshot, dtype=np.uint8), cv2.IMREAD_COLOR)
    if img is None:
        raise ValueError("not a readable screenshot")
    height, width = img.shape[:2]
    if width > PICTURE_WIDTH:
        size = (PICTURE_WIDTH, max(1, round(height * PICTURE_WIDTH / width)))
        img = cv2.resize(img, size, interpolation=cv2.INTER_AREA)
    ok, buf = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, JPEG_QUALITY])
    if not ok:
        raise ValueError("could not encode the picture")
    return buf.tobytes()


def save_picture(folder: Path, url: str, screenshot: bytes) -> str:
    """Write the picture of `url` into `folder`, replacing the one there in
    one step, and return its path relative to the folder's parent."""
    data = shrink(screenshot)
    folder.mkdir(parents=True, exist_ok=True)
    ignore = folder / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")
    name = picture_name(url)
    tmp = folder / f".{name}.{threading.get_ident()}.tmp"
    try:
        tmp.write_bytes(data)
        os.replace(tmp, folder / name)
    finally:
        tmp.unlink(missing_ok=True)
    return f"{folder.name}/{name}"


def saved_picture(project_dir: Path, page: dict) -> Optional[dict]:
    """The picture a saved scan's `page` names, as `picture_file` gives it."""
    name = page.get("thumbnail")
    if not isinstance(name, str) or not name:
        return None
    return picture_file(project_dir / PICTURES_DIR / Path(name).name)


def page_picture(project_dir: Path, url: str) -> Optional[dict]:
    """The picture of the page at `url`, a normalized URL, without reading the scan."""
    return picture_file(project_dir / PICTURES_DIR / picture_name(url))


def picture_file(path: Path) -> Optional[dict]:
    """A picture's absolute `path` and when it was written, `at`, which tells
    a re-scan's picture from the one it replaced; None when there is none."""
    try:
        path = path.resolve()
        if not path.is_file():
            return None
        return {"path": str(path), "at": path.stat().st_mtime}
    except (OSError, ValueError):
        return None


def delete_pictures(folder: Path, urls: Iterable[str]) -> None:
    """Delete the pictures of the pages at `urls`, where there are any.

    Only names made from those URLs are touched, so any other file in the
    folder stays. One that can't be deleted is left.
    """
    for url in set(urls):
        try:
            (folder / picture_name(url)).unlink(missing_ok=True)
        except OSError:
            continue
