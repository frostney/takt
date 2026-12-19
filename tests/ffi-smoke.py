#!/usr/bin/env python3
"""Portable ctypes smoke test for libtakt.dylib / libtakt.so (used in CI)."""

import argparse
import ctypes
import json
import math
import os
from pathlib import Path
import platform
import re
import sys
import threading


def check(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(f"FFI check failed: {message}")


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


def verify_threaded_fp_safety(lib: ctypes.CDLL, model: int, payload: bytes) -> None:
    """Verify foreign host threads keep both FP trap mask and rounding mode."""
    errors = []
    libm = ctypes.CDLL(None)
    if not hasattr(libm, "fesetround") and sys.platform.startswith("linux"):
        libm = ctypes.CDLL("libm.so.6")
    fe_towardzero = None
    if sys.platform == "darwin" and platform.machine() == "arm64":
        fe_towardzero = 0x00C00000
    elif sys.platform.startswith("linux") and platform.machine() == "x86_64":
        fe_towardzero = 0x0C00
    if fe_towardzero is not None:
        libm.fesetround.argtypes = [ctypes.c_int]
        libm.fesetround.restype = ctypes.c_int
        libm.fegetround.argtypes = []
        libm.fegetround.restype = ctypes.c_int

    def worker() -> None:
        orig_round = None
        try:
            if fe_towardzero is not None:
                orig_round = libm.fegetround()
                check(libm.fesetround(fe_towardzero) == 0, "fesetround(FE_TOWARDZERO) failed")
                check(libm.fegetround() == fe_towardzero, "fegetround did not stick")

            eng = lib.takt_engine_create(model)
            check(bool(eng), f"worker engine create failed: {lib.takt_last_error().decode()}")
            res = json.loads(take_string(lib, lib.takt_engine_decide_json(eng, payload)))
            check(res["ok"] is True, f"worker decide failed: {res}")
            lib.takt_engine_free(eng)

            if fe_towardzero is not None:
                after_round = libm.fegetround()
                check(
                    after_round == fe_towardzero,
                    f"rounding mode clobbered: expected {fe_towardzero:#x}, got {after_round:#x}",
                )

            # Trigger IEEE-754 invalid op (inf - inf -> NaN) on the host thread;
            # if FPC HookThread/SysInitFPU enabled FPCR/MXCSR traps, this kills the process.
            nan_val = float("inf") - float("inf")
            check(math.isnan(nan_val), "expected NaN from inf - inf")
        except BaseException as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            if orig_round is not None:
                libm.fesetround(orig_round)

    threads = [threading.Thread(target=worker) for _ in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    check(not errors, f"worker thread errors: {errors}")


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    lib_name = "libtakt.dylib" if sys.platform == "darwin" else "libtakt.so"
    default_lib = str(repo_root / "build" / lib_name)

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lib", default=default_lib, help="Path to libtakt shared library")
    parser.add_argument("--model", default="", help="Optional path to Laya GGUF model")
    args = parser.parse_args()

    if not os.path.exists(args.lib):
        raise FileNotFoundError(f"Shared library not found: {args.lib}")
    if args.model and not os.path.exists(args.model):
        raise FileNotFoundError(f"Requested --model file not found: {args.model}")

    lib = load_library(args.lib)
    version = lib.takt_version().decode("utf-8")
    check(bool(re.match(r"^\d+\.\d+\.\d+$", version)), f"Unexpected version format: {version}")

    model = lib.takt_model_load_reference()
    check(bool(model), "takt_model_load_reference returned NULL")
    check(lib.takt_last_error().decode("utf-8") == "", "expected empty takt_last_error")
    check(lib.takt_model_is_loaded(model) == 1, "reference model should be loaded")

    info = json.loads(take_string(lib, lib.takt_model_info_json(model)))
    check(info["architecture"] == "reference", f"Unexpected info: {info}")

    engine = lib.takt_engine_create(model)
    check(bool(engine), "takt_engine_create returned NULL")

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
    check(result["ok"] is True, f"Decide failed: {result}")
    check(lib.takt_last_error().decode("utf-8") == "", "expected empty error after Decide")
    bucket = result["answers"]["bucket"]
    check(bucket["choice"] == "finance", f"Expected finance, got {bucket['choice']}")
    probs = bucket["probabilities"]
    check(0.0 <= probs["finance"] <= 1.0 and 0.0 <= probs["code"] <= 1.0, f"bad probs: {probs}")
    check(abs(probs["finance"] + probs["code"] - 1.0) < 1e-6, f"probs sum != 1: {probs}")

    # Threaded FPCR + concurrent engine check
    verify_threaded_fp_safety(lib, model, payload)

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
    check(batch_result["ok"] is True and len(batch_result["results"]) == 2, f"batch failed: {batch_result}")
    for item in batch_result["results"]:
        check(item["ok"] is True, f"batch item failed: {item}")

    # Error handling via takt_last_error (NULL + non-NULL ok=False + clearing on success)
    check(not lib.takt_engine_decide_json(engine, b"{invalid"), "invalid JSON should return NULL")
    check(len(lib.takt_last_error().decode("utf-8")) > 0, "expected error for invalid JSON")
    check(not lib.takt_model_load_file(b"/nonexistent.gguf", 99, None), "invalid backend should return NULL")
    check("Invalid backend" in lib.takt_last_error().decode("utf-8"), "expected Invalid backend message")

    single_opt = json.dumps(
        {
            "state": "test",
            "questions": {"b": {"type": "choice", "instructions": "pick", "criteria": {"only": "one"}}},
        }
    ).encode("utf-8")
    bad_q_res = json.loads(take_string(lib, lib.takt_engine_decide_json(engine, single_opt)))
    check(bad_q_res["ok"] is False, "single-option choice should return ok=False")
    check(len(lib.takt_last_error().decode("utf-8")) > 0, "ok=False should populate takt_last_error")

    # Successful call clears takt_last_error
    ok_again = json.loads(take_string(lib, lib.takt_engine_decide_json(engine, payload)))
    check(ok_again["ok"] is True, "expected Decide success")
    check(lib.takt_last_error().decode("utf-8") == "", "expected takt_last_error cleared after success")

    # Unload refusal
    lib.takt_model_unload(model)
    check(lib.takt_model_is_loaded(model) == 0, "expected unloaded status")
    after_unload = json.loads(take_string(lib, lib.takt_engine_decide_json(engine, payload)))
    check(after_unload["ok"] is False, "expected ok=False after unload")
    check("unloaded" in lib.takt_last_error().decode("utf-8").lower(), "expected unloaded error")

    lib.takt_engine_free(engine)
    lib.takt_model_free(model)
    print(f"Python ctypes FFI reference smoke PASS (version={version}, lib={args.lib})")

    if args.model:
        laya_model = lib.takt_model_load_file(args.model.encode("utf-8"), 0, None)
        check(bool(laya_model), f"Failed to load {args.model}: {lib.takt_last_error().decode()}")
        laya_info = json.loads(take_string(lib, lib.takt_model_info_json(laya_model)))
        laya_engine = lib.takt_engine_create(laya_model)
        check(bool(laya_engine), "Failed to create Laya engine")
        laya_res = json.loads(take_string(lib, lib.takt_engine_decide_json(laya_engine, payload)))
        check(laya_res["ok"] is True, f"Laya Decide failed: {laya_res}")
        check(laya_res["answers"]["bucket"]["choice"] == "finance", "Expected finance on Laya")
        verify_threaded_fp_safety(lib, laya_model, payload)
        lib.takt_engine_free(laya_engine)
        lib.takt_model_free(laya_model)
        print(
            f"Python ctypes FFI live Laya PASS (backend={laya_info['backend']}, "
            f"choice={laya_res['answers']['bucket']['choice']})"
        )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
