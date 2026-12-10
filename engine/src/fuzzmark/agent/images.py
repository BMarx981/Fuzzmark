"""Prepare screenshots, baselines, and diffs to be shown to the model.

Full-page screenshots are often far taller than a model can read at once, so
images are scaled so the longest side fits `MAX_SIDE`, and callers can crop a
region (in original pixels) to look closer. Uses OpenCV, which the engine
already depends on; no browser.
"""

from __future__ import annotations

from pathlib import Path
from typing import Optional


MAX_SIDE = 1568
MAX_PNG_BYTES = 3_500_000
JPEG_QUALITY = 85


class ImageError(ValueError):
    """The image can't be read or the crop is out of bounds."""


def prepare_image(path: Path, crop: Optional[dict] = None) -> tuple[bytes, str, dict]:
    """Return (encoded bytes, MIME type, metadata) for `path`, cropped then scaled."""
    import cv2

    img = cv2.imread(str(path), cv2.IMREAD_COLOR)
    if img is None:
        raise ImageError(f"not a readable image: {path}")
    height, width = img.shape[:2]
    meta: dict = {"path": str(path), "width": width, "height": height}

    if crop:
        x, y, w, h = _crop_box(crop, width, height)
        img = img[y : y + h, x : x + w]
        meta["crop"] = {"x": x, "y": y, "width": w, "height": h}

    region_h, region_w = img.shape[:2]
    scale = min(1.0, MAX_SIDE / max(region_h, region_w))
    if scale < 1.0:
        size = (max(1, round(region_w * scale)), max(1, round(region_h * scale)))
        img = cv2.resize(img, size, interpolation=cv2.INTER_AREA)
    meta["scale"] = round(scale, 4)
    if scale < 0.5:
        meta["hint"] = (
            "shown heavily downscaled; pass crop {x, y, width, height} in original "
            "pixels to look closer"
        )

    ok, buf = cv2.imencode(".png", img)
    if not ok:
        raise ImageError(f"could not encode {path}")
    data, mime = buf.tobytes(), "image/png"
    if len(data) > MAX_PNG_BYTES:
        ok, buf = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, JPEG_QUALITY])
        if ok:
            data, mime = buf.tobytes(), "image/jpeg"
    return data, mime, meta


def _crop_box(crop: dict, width: int, height: int) -> tuple[int, int, int, int]:
    try:
        x = max(0, int(crop.get("x", 0)))
        y = max(0, int(crop.get("y", 0)))
        w = int(crop.get("width", width - x))
        h = int(crop.get("height", height - y))
    except (TypeError, ValueError) as exc:
        raise ImageError(f"crop values must be integers: {exc}") from None
    w = min(w, width - x)
    h = min(h, height - y)
    if w <= 0 or h <= 0:
        raise ImageError(f"crop is outside the {width}x{height} image")
    return x, y, w, h
