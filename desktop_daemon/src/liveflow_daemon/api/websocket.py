"""Minimal server-side WebSocket (RFC 6455 subset) for /v1/events.

The daemon is stdlib-only, so the event stream implements exactly
the parts of the protocol the daemon needs:

- the opening handshake (Sec-WebSocket-Accept),
- unmasked text frames server -> client,
- masked client frames: ping (-> pong), close, and ignored text
  (the stream is one-way; client messages carry no commands),
- fragmentation is not used by either side and is rejected.

Auth happens BEFORE the upgrade (same Bearer check as every route);
the token never appears in the URL (plan SS5.3).
"""

from __future__ import annotations

import base64
import hashlib
import socket
import struct

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

OP_TEXT = 0x1
OP_CLOSE = 0x8
OP_PING = 0x9
OP_PONG = 0xA


def accept_key(client_key: str) -> str:
    digest = hashlib.sha1((client_key + WS_GUID).encode("ascii")).digest()
    return base64.b64encode(digest).decode("ascii")


def encode_frame(payload: bytes, opcode: int = OP_TEXT) -> bytes:
    header = bytearray([0x80 | opcode])
    length = len(payload)
    if length < 126:
        header.append(length)
    elif length <= 0xFFFF:
        header.append(126)
        header += struct.pack(">H", length)
    else:
        header.append(127)
        header += struct.pack(">Q", length)
    return bytes(header) + payload


class ClientFrame:
    def __init__(self, opcode: int, payload: bytes):
        self.opcode = opcode
        self.payload = payload


def _read_exact(read, count: int) -> bytes | None:
    """Read exactly `count` bytes via a read(n) callable.

    Returns None on EOF; raises socket.timeout when the underlying
    socket times out mid-frame (callers treat that as 'no frame yet'
    only between frames, so this is used with small timeouts and the
    caller retries at frame boundaries).
    """
    chunks = bytearray()
    while len(chunks) < count:
        piece = read(count - len(chunks))
        if not piece:
            return None
        chunks += piece
    return bytes(chunks)


def read_client_frame(read) -> ClientFrame | None:
    """Read one masked client frame; None means the peer went away."""
    header = _read_exact(read, 2)
    if header is None:
        return None
    opcode = header[0] & 0x0F
    masked = header[1] & 0x80
    length = header[1] & 0x7F
    if length == 126:
        ext = _read_exact(read, 2)
        if ext is None:
            return None
        length = struct.unpack(">H", ext)[0]
    elif length == 127:
        ext = _read_exact(read, 8)
        if ext is None:
            return None
        length = struct.unpack(">Q", ext)[0]
    mask = _read_exact(read, 4) if masked else b"\x00\x00\x00\x00"
    if mask is None:
        return None
    payload = _read_exact(read, length) if length else b""
    if payload is None:
        return None
    if masked:
        payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return ClientFrame(opcode=opcode, payload=payload)
