#!/usr/bin/env python3
"""Load the macOS bridge and exercise its local C ABI commands."""

import argparse
import ctypes
import json
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--library",
        type=Path,
        default=Path("/Applications/p2pRemote.app/Contents/MacOS/libp2premote_flutter.dylib"),
    )
    arguments = parser.parse_args()
    bridge = ctypes.CDLL(str(arguments.library.resolve(strict=True)))
    bridge.p2premote_command.argtypes = [ctypes.c_char_p]
    bridge.p2premote_command.restype = ctypes.c_void_p
    bridge.p2premote_free.argtypes = [ctypes.c_void_p]
    bridge.p2premote_free.restype = None
    for text in (
        "设备代码: ABC123\n临时密码: 123456",
        "Device code: ABC123\nTemporary password: 123456",
    ):
        request = json.dumps(
            {"t": "ParseInviteInfo", "c": {"input": text}}, ensure_ascii=False
        ).encode("utf-8")
        result = bridge.p2premote_command(request)
        if not result:
            raise RuntimeError("Native bridge returned a null response")
        try:
            envelope = json.loads(ctypes.string_at(result))
            reply = json.loads(envelope["response"])
            data = reply["c"]["data"]
            if not reply["c"]["ok"] or data != {
                "deviceCode": "ABC123",
                "temporaryPassword": "123456",
            }:
                raise RuntimeError("Native invitation parsing did not preserve the input")
        finally:
            bridge.p2premote_free(result)
    print("macOS bridge loaded; Chinese and English invitation parsing passed")


if __name__ == "__main__":
    main()
