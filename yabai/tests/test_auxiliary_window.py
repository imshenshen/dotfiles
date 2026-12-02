import os
from pathlib import Path
import socket
import stat
import struct
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import auxiliaryWindow


class AuxiliaryTransportTests(unittest.TestCase):
    def test_real_unix_socket_sends_only_handshake_and_window_to_space(self):
        for version in [b"2.1.29", b"2.1.30", b"unknown"]:
            with self.subTest(version=version), tempfile.TemporaryDirectory() as directory:
                path = str(Path(directory) / "sa.socket")
                listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                listener.bind(path)
                os.chmod(path, 0o600)
                listener.listen(2)
                listener.settimeout(3)
                requests, errors = [], []
                def server():
                    try:
                        for _ in range(1 if version == b"unknown" else 2):
                            connection, _ = listener.accept()
                            with connection:
                                connection.settimeout(3)
                                header = connection.recv(2)
                                length, = struct.unpack("<H", header)
                                body = b""
                                while len(body) < length:
                                    body += connection.recv(length - len(body))
                                requests.append(body)
                                if body == b"\x01":
                                    connection.sendall(version + b"\0" + struct.pack("<I", 0x7f) + b"\n")
                    except Exception as error:
                        errors.append(error)
                    finally:
                        listener.close()
                thread = threading.Thread(target=server, daemon=True)
                thread.start()
                if version == b"unknown":
                    with self.assertRaisesRegex(RuntimeError, "Unsupported"):
                        auxiliaryWindow.move_auxiliary_window(58566, 865, path)
                else:
                    result = auxiliaryWindow.move_auxiliary_window(58566, 865, path)
                    self.assertEqual(result["version"], version.decode())
                thread.join(timeout=4)
                self.assertFalse(thread.is_alive())
                self.assertEqual(errors, [])
                self.assertEqual(requests[0], b"\x01")
                if version != b"unknown":
                    self.assertEqual(struct.unpack("<BQI", requests[1]), (0x13, 865, 58566))
                else:
                    self.assertEqual(len(requests), 1)

    def test_invalid_identifiers_never_connect(self):
        with patch.object(auxiliaryWindow, "_exchange") as exchange:
            for window, space in [(0, 1), (1, 0), (2**32, 1), (1, 2**64), (True, 1)]:
                with self.assertRaises(ValueError):
                    auxiliaryWindow.move_auxiliary_window(window, space)
            exchange.assert_not_called()

    def test_foreign_or_public_socket_never_receives_command(self):
        for owner, mode in [(os.getuid() + 1, stat.S_IFSOCK | 0o600), (os.getuid(), stat.S_IFSOCK | 0o666), (os.getuid(), stat.S_IFLNK | 0o600)]:
            with patch.object(Path, "lstat", return_value=SimpleNamespace(st_uid=owner, st_mode=mode)), patch.object(auxiliaryWindow, "_exchange") as exchange:
                with self.assertRaises(RuntimeError):
                    auxiliaryWindow.move_auxiliary_window(58566, 865, "/tmp/test.socket")
                exchange.assert_not_called()
