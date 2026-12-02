"""Move a verified non-AX auxiliary window through the existing yabai SA.

No payload is installed/loaded and no permissions or SIP settings are changed.
Wire format: koekeishiya/yabai src/{sa.m,osax/common.h}, payload 2.1.29/2.1.30.
https://github.com/koekeishiya/yabai/blob/0b4818bdc4dfa641cad8cedcdfe26af3ddf334ac/src/sa.m
"""
import os
from pathlib import Path
import pwd
import socket
import stat
import struct


def _exchange(path, packet):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(2)
        connection.connect(str(path))
        connection.sendall(packet)
        chunks = []
        while True:
            chunk = connection.recv(128)
            if not chunk:
                return b"".join(chunks)
            chunks.append(chunk)
            if sum(map(len, chunks)) > 256:
                raise RuntimeError("Unexpected yabai scripting-addition response")


def move_auxiliary_window(window_id, space_id, socket_path=None):
    """Caller validates identity, source, visibility, owner PID and target UUID.

    Only WINDOW_TO_SPACE is exposed. Destination is a stable macOS Space ID,
    never a Mission Control index. The guardian separately verifies the result.
    """
    if type(window_id) is not int or not 0 < window_id < 2**32 or type(space_id) is not int or not 0 < space_id < 2**64:
        raise ValueError("Invalid window or Space ID")
    path = Path(socket_path or ("/tmp/yabai-sa_" + pwd.getpwuid(os.getuid()).pw_name + ".socket"))
    info = path.lstat()
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
        raise RuntimeError("Expected the current user's private yabai SA socket")
    handshake = _exchange(path, struct.pack("<HB", 1, 0x01))
    version, separator, attributes = handshake.partition(b"\0")
    if not separator or version not in (b"2.1.29", b"2.1.30") or len(attributes) != 5 or attributes[-1:] != b"\n":
        raise RuntimeError("Unsupported yabai scripting-addition protocol")
    _exchange(path, struct.pack("<HBQI", 13, 0x13, space_id, window_id))
    return {"transport": "existing_yabai_sa", "version": version.decode()}
