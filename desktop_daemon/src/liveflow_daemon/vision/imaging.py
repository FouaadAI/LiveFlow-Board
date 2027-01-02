"""Pure-stdlib image helpers for Lane C (plan SS6.3).

Lane C needs three cheap image operations on every poll tick, with no
vision dependency installed: a grayscale thumbnail, a 64-bit dHash of
it, and a per-tile grid over the full frame. Everything here is pure
functions over `Frame` pixel bytes (vision/frames.py) - sampling, not
resampling, because the diff gate only needs a stable fingerprint of
the screen, not a pretty picture.

Privacy: like every other vision module, nothing here writes to disk.
Frames and thumbnails live in RAM only (plan SS5.5 construction rule,
applied to Lane C as well).
"""

from __future__ import annotations

from dataclasses import dataclass

from .frames import Frame

#: Target width of the Lane C diff-gate thumbnail (plan SS6.3).
THUMBNAIL_WIDTH = 320

#: dHash layout: 9 samples wide x 8 high -> 64 horizontal comparisons.
_DHASH_COLS = 9
_DHASH_ROWS = 8

#: Tile grid for full-screen scans (plan SS6.3): 512x512 tiles with a
#: 32 px overlap so UI elements on a seam appear whole in one tile.
TILE_SIZE = 512
TILE_OVERLAP = 32

_BYTES_PER_PIXEL = {"rgb24": 3, "bgr24": 3, "bgra32": 4, "gray8": 1}


@dataclass(frozen=True)
class GrayImage:
    """A grayscale raster (one byte per pixel, row-major)."""

    width: int
    height: int
    pixels: bytes

    def __post_init__(self) -> None:
        if len(self.pixels) != self.width * self.height:
            raise ValueError(
                f"gray payload is {len(self.pixels)} bytes, expected "
                f"{self.width * self.height} for {self.width}x{self.height}"
            )


def _gray_at(frame: Frame, x: int, y: int) -> int:
    """Luminance of one source pixel (integer approximation)."""
    bpp = _BYTES_PER_PIXEL[frame.pixel_format]
    offset = (y * frame.width + x) * bpp
    pixels = frame.pixels
    if frame.pixel_format == "gray8":
        return pixels[offset]
    if frame.pixel_format == "rgb24":
        r, g, b = pixels[offset], pixels[offset + 1], pixels[offset + 2]
    else:  # bgr24 / bgra32 store blue first
        b, g, r = pixels[offset], pixels[offset + 1], pixels[offset + 2]
    return (r * 299 + g * 587 + b * 114) // 1000


def grayscale_thumbnail(frame: Frame, target_width: int = THUMBNAIL_WIDTH) -> GrayImage:
    """Downscale `frame` to a grayscale thumbnail by nearest sampling.

    The thumbnail is at most `target_width` pixels wide (never
    upscaled); its height follows the frame's aspect ratio. Sampling
    picks the top-left source pixel of each target cell - crude, but
    deterministic and more than stable enough for hashing/diffing.
    """
    if target_width < 1:
        raise ValueError("target_width must be >= 1")
    width = min(target_width, frame.width)
    height = max(1, round(frame.height * width / frame.width))
    out = bytearray(width * height)
    for ty in range(height):
        sy = min(frame.height - 1, ty * frame.height // height)
        row_base = ty * width
        for tx in range(width):
            sx = min(frame.width - 1, tx * frame.width // width)
            out[row_base + tx] = _gray_at(frame, sx, sy)
    return GrayImage(width=width, height=height, pixels=bytes(out))


def dhash64(image: GrayImage) -> int:
    """64-bit difference hash of a grayscale image.

    The image is sampled onto a 9x8 grid; each of the 64 bits says
    whether a sample is brighter than its right neighbour. Identical
    images hash identically; visually similar images differ in few
    bits, which is what the Lane C diff gate thresholds on.
    """
    samples: list[int] = []
    for row in range(_DHASH_ROWS):
        sy = min(image.height - 1, row * image.height // _DHASH_ROWS)
        for col in range(_DHASH_COLS):
            sx = min(image.width - 1, col * image.width // _DHASH_COLS)
            samples.append(image.pixels[sy * image.width + sx])
    value = 0
    for row in range(_DHASH_ROWS):
        base = row * _DHASH_COLS
        for col in range(_DHASH_COLS - 1):
            value = (value << 1) | (1 if samples[base + col] > samples[base + col + 1] else 0)
    return value


def frame_hash(frame: Frame) -> str:
    """The frame's dHash as 16 lowercase hex chars (contract format)."""
    return f"{dhash64(grayscale_thumbnail(frame)):016x}"


def hamming_distance(a: int, b: int) -> int:
    """Number of differing bits between two dHash values."""
    return (a ^ b).bit_count()


def pixel_diff_ratio(a: GrayImage, b: GrayImage, delta: int = 16) -> float:
    """Fraction of pixels whose luminance differs by more than `delta`.

    Images of different sizes are treated as fully different (1.0) -
    a resolution change is a scene change for the diff gate.
    """
    if a.width != b.width or a.height != b.height:
        return 1.0
    total = a.width * a.height
    if total == 0:
        return 0.0
    changed = sum(
        1 for x, y in zip(a.pixels, b.pixels) if abs(x - y) > delta
    )
    return changed / total


@dataclass(frozen=True)
class Tile:
    """One tile of the full-screen grid (pixel rect + grid position)."""

    col: int
    row: int
    x: int
    y: int
    width: int
    height: int

    @property
    def key(self) -> tuple[int, int]:
        return (self.col, self.row)


def tile_grid(width: int, height: int, tile_size: int = TILE_SIZE,
              overlap: int = TILE_OVERLAP) -> list[Tile]:
    """Row-major tiles covering a `width`x`height` frame.

    Tiles step by `tile_size - overlap`; edge tiles are clipped to the
    frame, so every tile lies fully inside the frame and the union of
    all tiles covers it exactly.
    """
    if width < 1 or height < 1:
        raise ValueError("frame dimensions must be >= 1")
    if tile_size < 1 or overlap < 0 or overlap >= tile_size:
        raise ValueError("need 0 <= overlap < tile_size")
    step = tile_size - overlap

    def _positions(total: int) -> list[int]:
        positions = [0]
        while positions[-1] + tile_size < total:
            positions.append(positions[-1] + step)
        return positions

    tiles: list[Tile] = []
    for row, y in enumerate(_positions(height)):
        for col, x in enumerate(_positions(width)):
            tiles.append(Tile(
                col=col, row=row, x=x, y=y,
                width=min(tile_size, width - x),
                height=min(tile_size, height - y),
            ))
    return tiles


def crop_frame(frame: Frame, x: int, y: int, width: int, height: int) -> Frame:
    """A sub-frame of `frame` in the same pixel format.

    The crop must lie fully inside the frame. The source frame's `tag`
    (adapter-internal scene label, never pixel data) is carried over
    so fake adapters keep describing their scene per tile; real
    adapters leave it None.
    """
    if width < 1 or height < 1:
        raise ValueError("crop dimensions must be >= 1")
    if x < 0 or y < 0 or x + width > frame.width or y + height > frame.height:
        raise ValueError(
            f"crop ({x},{y},{width}x{height}) exceeds frame "
            f"{frame.width}x{frame.height}"
        )
    bpp = _BYTES_PER_PIXEL[frame.pixel_format]
    row_bytes = width * bpp
    out = bytearray(row_bytes * height)
    for row in range(height):
        src = ((y + row) * frame.width + x) * bpp
        out[row * row_bytes:(row + 1) * row_bytes] = frame.pixels[src:src + row_bytes]
    return Frame(
        width=width, height=height, pixels=bytes(out),
        pixel_format=frame.pixel_format, seq=frame.seq, tag=frame.tag,
    )
