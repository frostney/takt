#!/usr/bin/env python3
"""Numerical parity harness comparing takt against llama-server /v1/systemone.

Score questions return an expected ordinal index in [0, N - 1], so probability
differences are checked against --tolerance while expected-score differences
are checked against --score-tolerance.
"""

import argparse
import json
import os
import subprocess
import urllib.parse
import urllib.request


CASES = [
    {
        "name": "Organiser: Tax Invoice (3-way choice + noul)",
        "state": '{"file":"invoice_2026_04.pdf","text":"Tax Invoice #4421 Total EUR 420.00 VAT 19% Due 2026-05-01"}',
        "questions": {
            "bucket": {
                "type": "choice",
                "instructions": "Pick the best folder for this file",
                "criteria": {
                    "finance": "Invoices, bank statements, and tax receipts",
                    "medical": "Clinical scans, prescriptions, and lab reports",
                    "code": "Source code archives and developer screenshots",
                },
            },
            "is_invoice": {
                "type": "noul",
                "instructions": "Is this file a financial invoice or receipt?",
            },
        },
    },
    {
        "name": "Organiser: Clinical Scan OCR (4-way choice + score)",
        "state": '{"file":"IMG_4021.jpg","ocr":"OB ULTRASOUND GA 22w4d BPD 5.4cm FHR 148bpm Obstetrics Clinic"}',
        "questions": {
            "bucket": {
                "type": "choice",
                "instructions": "Pick the best folder for this file",
                "criteria": {
                    "finance": "Invoices, bank statements, and tax receipts",
                    "medical": "Clinical scans, prescriptions, and lab reports",
                    "personal_photos": "Vacation, family, and everyday snapshots",
                    "code": "Source code archives and developer screenshots",
                },
            },
            "sensitivity": {
                "type": "score",
                "instructions": "Rate privacy sensitivity of this document",
                "criteria": [
                    "Public or generic content",
                    "Mildly personal",
                    "Highly sensitive medical or financial record",
                ],
            },
        },
    },
    {
        "name": "Command Launcher: Intent routing (5-way choice)",
        "state": "query: kill port 3000 dev server",
        "questions": {
            "action": {
                "type": "choice",
                "instructions": "Choose which launcher provider should handle this query",
                "criteria": {
                    "shell": "Run a terminal command or manage local processes",
                    "app": "Open or focus a macOS desktop application",
                    "file": "Search and open a local document or folder",
                    "browser": "Open a URL or search web bookmarks",
                    "calc": "Evaluate arithmetic or unit conversions",
                },
            }
        },
    },
    {
        "name": "Long document (>200 tokens, exercises sliding window + global attention)",
        "state": " ".join(
            [
                "Quarterly software architecture review notes covering FreePascal Metal shaders, "
                "MPS matrix multiplication, GGUF quantization, and tokenizer benchmarks."
            ]
            * 18
        ),
        "questions": {
            "topic": {
                "type": "choice",
                "instructions": "Classify the primary subject of this long note",
                "criteria": {
                    "engineering": "Software engineering, compilers, GPUs, and benchmarks",
                    "cooking": "Recipes, ingredients, and kitchen techniques",
                    "travel": "Flights, hotels, itineraries, and packing lists",
                },
            }
        },
    },
]


def verify_server_model(endpoint: str, model_path: str, timeout: float) -> None:
    parsed = urllib.parse.urlsplit(endpoint)
    models_url = urllib.parse.urlunsplit(
        (parsed.scheme, parsed.netloc, "/v1/models", "", "")
    )
    with urllib.request.urlopen(models_url, timeout=timeout) as resp:
        data = json.loads(resp.read())
    ids = [entry.get("id", "") for entry in data.get("data", []) if entry.get("id")]
    if not ids:
        raise AssertionError(f"llama-server {models_url} returned no loaded models")
    expected_base = os.path.basename(model_path).lower()
    if not any(expected_base in os.path.basename(mid).lower() for mid in ids):
        raise AssertionError(
            f"llama-server models {ids} do not match expected model file {expected_base}"
        )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--takt", default="./build/takt", help="Path to takt CLI binary")
    parser.add_argument("--model", required=True, help="Path to Laya GGUF model")
    parser.add_argument(
        "--endpoint",
        default="http://127.0.0.1:8080/v1/systemone",
        help="Running llama-server /v1/systemone URL",
    )
    parser.add_argument("--backend", default="metal", choices=["auto", "metal", "cpu"])
    parser.add_argument("--tolerance", type=float, default=0.01)
    parser.add_argument(
        "--score-tolerance",
        type=float,
        default=0.02,
        help="Max allowed diff for expected score value (scale [0, N-1])",
    )
    parser.add_argument("--timeout", type=float, default=30.0)
    args = parser.parse_args()

    verify_server_model(args.endpoint, args.model, args.timeout)

    max_diff = 0.0
    max_score_diff = 0.0
    for case in CASES:
        payload = json.dumps({"state": case["state"], "questions": case["questions"]})
        proc = subprocess.run(
            [args.takt, "decide", "--stdin", "--model", args.model, "--backend", args.backend],
            input=payload,
            text=True,
            capture_output=True,
            timeout=args.timeout,
        )
        if proc.returncode != 0:
            raise RuntimeError(
                f"takt failed (exit {proc.returncode}) on {case['name']}:\n"
                f"stderr: {proc.stderr}\nstdout: {proc.stdout}"
            )
        takt_res = json.loads(proc.stdout)

        req = urllib.request.Request(
            args.endpoint,
            data=payload.encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(req, timeout=args.timeout) as resp:
            llama_res = json.loads(resp.read())

        print(f"=== {case['name']} ===")
        for qid, question in case["questions"].items():
            la = llama_res["answers"][qid]
            ta = takt_res["answers"][qid]
            qtype = question["type"]
            if qtype == "choice":
                md = max(
                    abs(la["probabilities"][k] - ta["probabilities"][k])
                    for k in la["probabilities"]
                )
                max_diff = max(max_diff, md)
                print(
                    f"  [{qid}] choice: takt={ta['choice']} vs llama={la['choice']} "
                    f"(max_diff={md:.5f})"
                )
                if ta["choice"] != la["choice"]:
                    raise AssertionError(
                        f"Choice mismatch on {qid}: {ta['choice']} != {la['choice']}"
                    )
            elif qtype == "score":
                md = max(
                    abs(la["probabilities"][str(i)] - ta["probabilities"][str(i)])
                    for i in range(len(la["probabilities"]))
                )
                sd = abs(la["score"] - ta["score"])
                max_diff = max(max_diff, md)
                max_score_diff = max(max_score_diff, sd)
                print(
                    f"  [{qid}] score : takt={ta['score']:.4f} vs llama={la['score']:.4f} "
                    f"(prob_diff={md:.5f}, score_diff={sd:.5f})"
                )
            elif qtype == "noul":
                md = abs(la["noul"] - ta["probability"])
                max_diff = max(max_diff, md)
                print(
                    f"  [{qid}] noul  : takt={ta['probability']:.4f} vs llama={la['noul']:.4f} "
                    f"(diff={md:.5f})"
                )

    print(
        f"\nMax probability diff: {max_diff:.5f} (tolerance {args.tolerance}), "
        f"max score diff: {max_score_diff:.5f} (tolerance {args.score_tolerance})"
    )
    if max_diff >= args.tolerance:
        raise AssertionError(f"Max probability diff {max_diff:.5f} >= {args.tolerance}")
    if max_score_diff >= args.score_tolerance:
        raise AssertionError(
            f"Max score diff {max_score_diff:.5f} >= {args.score_tolerance}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
