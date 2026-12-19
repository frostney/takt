#!/usr/bin/env python3
"""Portable ctypes smoke test for libtakt.dylib / libtakt.so (used in CI)."""

import argparse
import ctypes
import json
import os
import sys


def load_library(path: str) -> ctypes.CDLL:
    lib = ctypes.CDLL(path)
    lib.takt_version.argtypes = []
    lib.takt_version.restype = ctypes.c_char_p

    lib.takt_last_error.argtypes = []
    lib.takt_last_error.restype = ctypes.c_char_p

    lib.takt_free_string.argtypes = [ctypes.c_void_p]
    lib.takt_free_string.restype = None

    lib.takt_model_load_file.argtypes = [ctypes.c_char_p, ctypes.c_int32, ctypes.c_char_p]
    lib.takt_model_load_file.restype = ctypes.c_void_p

    lib.takt_model_load_reference.argtypes = []
    lib.takt_model_load_reference.restype = ctypes.c_void_p

    lib.takt_model_info_json.argtypes = [ctypes.c_void_p]
    lib.takt_model_info_json.restype = ctypes.c_void_p

    lib.takt_model_is_loaded.argtypes = [ctypes.c_void_p]
    lib.takt_model_is_loaded.restype = ctypes.c_int32

    lib.takt_model_unload.argtypes = [ctypes.c_void_p]
    lib.takt_model_unload.restype = None

    lib.takt_model_free.argtypes = [ctypes.c_void_p]
    lib.takt_model_free.restype = None

    lib.takt_engine_create.argtypes = [ctypes.c_void_p]
    lib.takt_engine_create.restype = ctypes.c_void_p

    lib.takt_engine_decide_json.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    lib.takt_engine_decide_json.restype = ctypes.c_void_p

    lib.takt_engine_decide_batch_json.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    lib.takt_engine_decide_batch_json.restype = ctypes.c_void_p

    lib.takt_engine_free.argtypes = [ctypes.c_void_p]
    lib.takt_engine_free.restype = None
    return lib


def take_string(lib: ctypes.CDLL, raw_ptr: int) -> str:
    if not raw_ptr:
        raise AssertionError(
            f"Unexpected NULL string; takt_last_error={lib.takt_last_error().decode()}"
        )
    text = ctypes.cast(raw_ptr, ctypes.c_char_p).value.decode("utf-8")
    lib.takt_free_string(raw_ptr)
    return text


def main() -> int:
    default_lib = "build/libtakt.dylib" if sys.platform == "darwin" else "build/libtakt.so"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lib", default=default_lib, help="Path to libtakt shared library")
    parser.add_argument("--model", default="", help="Optional path to Laya GGUF model")
    args = parser.parse_args()

    if not os.path.exists(args.lib):
        raise FileNotFoundError(f"Shared library not found: {args.lib}")

    lib = load_library(args.lib)
    version = lib.takt_version().decode("utf-8")
    assert version == "0.1.0", f"Unexpected version: {version}"

    model = lib.takt_model_load_reference()
    assert model, "takt_model_load_reference returned NULL"
    assert lib.takt_model_is_loaded(model) == 1

    info = json.loads(take_string(lib, lib.takt_model_info_json(model)))
    assert info["architecture"] == "reference"

    engine = lib.takt_engine_create(model)
    assert engine, "takt_engine_create returned NULL"

    payload = json.dumps(
        {
            "state": '{"file":"invoice_2026_04.pdf","text":"Tax Invoice #4421 EUR 420.00"}',
            "questions": {
                "bucket": {
                    "type": "choice",
                    "instructions": "Pick folder",
                    "criteria": {
                        "finance": "Invoices and tax receipts",
                        "code": "Source code",
                    },
                }
            },
        }
    ).encode("utf-8")

    result = json.loads(take_string(lib, lib.takt_engine_decide_json(engine, payload)))
    assert result["ok"] is True
    assert result["answers"]["bucket"]["choice"] == "finance"

    batch_payload = json.dumps(
        {
            "items": [
                {"state": "invoice", "questions": {"q": {"type": "noul", "instructions": "financial?"}}},
                {"state": "code", "questions": {"q": {"type": "noul", "instructions": "financial?"}}},
            ]
        }
    ).encode("utf-8")
    batch_result = json.loads(
        take_string(lib, lib.takt_engine_decide_batch_json(engine, batch_payload))
    )
    assert batch_result["ok"] is True and len(batch_result["results"]) == 2

    # Error handling via takt_last_error
    assert not lib.takt_engine_decide_json(engine, b"{invalid")
    assert len(lib.takt_last_error().decode("utf-8")) > 0
    assert not lib.takt_model_load_file(b"/nonexistent.gguf", 99, None)
    assert "Invalid backend" in lib.takt_last_error().decode("utf-8")

    # Unload refusal
    lib.takt_model_unload(model)
    assert lib.takt_model_is_loaded(model) == 0
    after_unload = json.loads(take_string(lib, lib.takt_engine_decide_json(engine, payload)))
    assert after_unload["ok"] is False

    lib.takt_engine_free(engine)
    lib.takt_model_free(model)
    print(f"Python ctypes FFI reference smoke PASS (version={version}, lib={args.lib})")

    if args.model and os.path.exists(args.model):
        laya_model = lib.takt_model_load_file(args.model.encode("utf-8"), 0, None)
        assert laya_model, f"Failed to load {args.model}: {lib.takt_last_error().decode()}"
        laya_info = json.loads(take_string(lib, lib.takt_model_info_json(laya_model)))
        laya_engine = lib.takt_engine_create(laya_model)
        assert laya_engine, "Failed to create Laya engine"
        laya_res = json.loads(take_string(lib, lib.takt_engine_decide_json(laya_engine, payload)))
        assert laya_res["ok"] is True
        assert laya_res["answers"]["bucket"]["choice"] == "finance"
        lib.takt_engine_free(laya_engine)
        lib.takt_model_free(laya_model)
        print(
            f"Python ctypes FFI live Laya PASS (backend={laya_info['backend']}, "
            f"choice={laya_res['answers']['bucket']['choice']})"
        )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
