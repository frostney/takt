#!/usr/bin/env bun
/**
 * Live Bun FFI smoke test for libtakt.dylib / libtakt.so.
 *
 * Usage:
 *   bun run tests/ffi-smoke.ts [--lib build/libtakt.dylib] [--model ~/.cache/takt/Laya-Q8_0.gguf]
 */

import { dlopen, FFIType, CString, ptr, type Pointer } from "bun:ffi";
import { existsSync } from "node:fs";
import { platform } from "node:os";

function parseArgs(): { libPath: string; modelPath: string } {
  const args = process.argv.slice(2);
  let libPath =
    platform() === "darwin" ? "build/libtakt.dylib" : "build/libtakt.so";
  let modelPath = process.env.TAKT_MODEL_PATH ?? "";
  for (let i = 0; i < args.length; i += 1) {
    if (args[i] === "--lib" && i + 1 < args.length) {
      libPath = args[++i];
    } else if (args[i] === "--model" && i + 1 < args.length) {
      modelPath = args[++i];
    }
  }
  return { libPath, modelPath };
}

function toCStringBuffer(value: string): Buffer {
  return Buffer.from(`${value}\0`, "utf8");
}

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) {
    throw new Error(`FFI assertion failed: ${message}`);
  }
}

const { libPath, modelPath } = parseArgs();
assert(existsSync(libPath), `Shared library not found: ${libPath}`);

const { symbols } = dlopen(libPath, {
  takt_version: { args: [], returns: FFIType.cstring },
  takt_last_error: { args: [], returns: FFIType.cstring },
  takt_free_string: { args: [FFIType.ptr], returns: FFIType.void },
  takt_model_load_file: {
    args: [FFIType.ptr, FFIType.i32, FFIType.ptr],
    returns: FFIType.ptr,
  },
  takt_model_load_reference: { args: [], returns: FFIType.ptr },
  takt_model_info_json: { args: [FFIType.ptr], returns: FFIType.ptr },
  takt_model_is_loaded: { args: [FFIType.ptr], returns: FFIType.i32 },
  takt_model_unload: { args: [FFIType.ptr], returns: FFIType.void },
  takt_model_free: { args: [FFIType.ptr], returns: FFIType.void },
  takt_engine_create: { args: [FFIType.ptr], returns: FFIType.ptr },
  takt_engine_decide_json: {
    args: [FFIType.ptr, FFIType.ptr],
    returns: FFIType.ptr,
  },
  takt_engine_decide_batch_json: {
    args: [FFIType.ptr, FFIType.ptr],
    returns: FFIType.ptr,
  },
  takt_engine_free: { args: [FFIType.ptr], returns: FFIType.void },
});

function takeString(raw: Pointer | null): string {
  assert(raw !== null, `Unexpected NULL string; last_error=${symbols.takt_last_error()}`);
  const text = new CString(raw).toString();
  symbols.takt_free_string(raw);
  return text;
}

const version = String(symbols.takt_version());
assert(version === "0.1.0", `Unexpected version: ${version}`);

// 1. Reference model + Decide + DecideBatch + error handling + Unload
const refModel = symbols.takt_model_load_reference();
assert(refModel !== null, "takt_model_load_reference returned NULL");
assert(symbols.takt_model_is_loaded(refModel) === 1, "Reference model not loaded");

const refInfo = JSON.parse(takeString(symbols.takt_model_info_json(refModel)));
assert(refInfo.architecture === "reference", `Unexpected info: ${JSON.stringify(refInfo)}`);

const refEngine = symbols.takt_engine_create(refModel);
assert(refEngine !== null, "takt_engine_create returned NULL");

const decidePayload = JSON.stringify({
  state: '{"file":"invoice_2026_04.pdf","text":"Tax Invoice #4421 Total EUR 420.00"}',
  questions: {
    bucket: {
      type: "choice",
      instructions: "Pick the best folder",
      criteria: {
        finance: "Invoices, bank statements, and tax receipts",
        medical: "Clinical scans, prescriptions, and lab reports",
        code: "Source code archives and developer screenshots",
      },
    },
  },
});
const refDecision = JSON.parse(
  takeString(symbols.takt_engine_decide_json(refEngine, ptr(toCStringBuffer(decidePayload))))
);
assert(refDecision.ok === true, `Reference Decide failed: ${JSON.stringify(refDecision)}`);
assert(refDecision.answers.bucket.choice === "finance", `Expected finance, got ${refDecision.answers.bucket.choice}`);

const batchPayload = JSON.stringify({
  items: [
    { state: "invoice tax", questions: { q: { type: "noul", instructions: "financial?" } } },
    { state: "source unit", questions: { q: { type: "noul", instructions: "financial?" } } },
  ],
});
const refBatch = JSON.parse(
  takeString(symbols.takt_engine_decide_batch_json(refEngine, ptr(toCStringBuffer(batchPayload))))
);
assert(refBatch.ok === true && refBatch.results.length === 2, "Reference DecideBatch failed");

// Invalid JSON must return NULL and populate takt_last_error
const badPtr = symbols.takt_engine_decide_json(refEngine, ptr(toCStringBuffer("{bad json")));
assert(badPtr === null, "Invalid JSON should return NULL");
assert(String(symbols.takt_last_error()).length > 0, "Expected non-empty takt_last_error");

// Unload must refuse subsequent calls cleanly
symbols.takt_model_unload(refModel);
assert(symbols.takt_model_is_loaded(refModel) === 0, "Expected unloaded status");
const afterUnload = JSON.parse(
  takeString(symbols.takt_engine_decide_json(refEngine, ptr(toCStringBuffer(decidePayload))))
);
assert(afterUnload.ok === false, "Decide after Unload should report ok=false");

symbols.takt_engine_free(refEngine);
symbols.takt_model_free(refModel);

console.log(`Bun FFI reference smoke PASS (version=${version}, lib=${libPath})`);

// 2. Optional live Laya GGUF smoke test when --model or TAKT_MODEL_PATH is provided
if (modelPath && existsSync(modelPath)) {
  const pathBuf = toCStringBuffer(modelPath);
  const layaModel = symbols.takt_model_load_file(ptr(pathBuf), 0, null);
  assert(layaModel !== null, `Failed to load ${modelPath}: ${symbols.takt_last_error()}`);
  const layaInfo = JSON.parse(takeString(symbols.takt_model_info_json(layaModel)));
  const layaEngine = symbols.takt_engine_create(layaModel);
  assert(layaEngine !== null, `Failed to create Laya engine: ${symbols.takt_last_error()}`);

  const layaDecision = JSON.parse(
    takeString(symbols.takt_engine_decide_json(layaEngine, ptr(toCStringBuffer(decidePayload))))
  );
  assert(layaDecision.ok === true, `Laya Decide failed: ${JSON.stringify(layaDecision)}`);
  assert(
    layaDecision.answers.bucket.choice === "finance",
    `Expected finance on Laya, got ${layaDecision.answers.bucket.choice}`
  );
  assert(
    layaDecision.answers.bucket.probabilities.finance > 0.8,
    `Unexpected low finance prob: ${layaDecision.answers.bucket.probabilities.finance}`
  );

  symbols.takt_engine_free(layaEngine);
  symbols.takt_model_free(layaModel);
  console.log(
    `Bun FFI live Laya PASS (backend=${layaInfo.backend}, choice=${layaDecision.answers.bucket.choice}, ` +
      `prob=${layaDecision.answers.bucket.probabilities.finance.toFixed(4)}, ` +
      `latency=${layaDecision.usage.latency_ms}ms)`
  );
}
