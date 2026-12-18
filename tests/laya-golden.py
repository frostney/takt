#!/usr/bin/env python3
"""Independent pure-Python reference forward pass for Takt.Laya.Test.pas.

Reconstructs the exact deterministic synthetic GGUF fixture from
source/units/Takt.Laya.Test.pas and prints golden probabilities for all three
Laya question kinds (choice with bucketed temperature choice.3_5, score, and
noul).
"""

import math
import struct

VOCAB_SIZE = 32
HIDDEN_SIZE = 128
HEAD_COUNT = 2
HEAD_DIMENSION = HIDDEN_SIZE // HEAD_COUNT
ENCODER_INTERMEDIATE_SIZE = 128
DECISION_INTERMEDIATE_SIZE = 256
GLOBAL_ROPE_THETA = 50000.0
LOCAL_ROPE_THETA = 2500.0
SLIDING_WINDOW_HALF = 4
LAYER_NORM_EPSILON = 1e-5
CHOICE_BUCKET_TEMPERATURE = 1.25


def float16_round(value: float) -> float:
    return struct.unpack("<e", struct.pack("<e", value))[0]


def bfloat16_round(value: float) -> float:
    bits = struct.unpack("<I", struct.pack("<f", value))[0] & 0xFFFF0000
    return struct.unpack("<f", struct.pack("<I", bits))[0]


def deterministic_float(seed: int, index: int, scale: float) -> float:
    mixed = ((seed & 0xFFFFFFFF) * 2654435761) ^ ((index & 0xFFFFFFFF) * 2246822519)
    mixed = (mixed ^ (mixed >> 16)) & 0xFFFFFFFF
    mixed = (mixed * 2246822519) & 0xFFFFFFFF
    mixed = (mixed ^ (mixed >> 13)) & 0xFFFF
    return ((mixed / 32768.0) - 1.0) * scale


def float32_vector(length: int, seed: int, scale: float, bias: float = 0.0):
    return [bias + deterministic_float(seed, i, scale) for i in range(length)]


def float32_matrix(rows: int, cols: int, seed: int, scale: float, bias: float = 0.0):
    return [
        [bias + deterministic_float(seed, r * cols + c, scale) for c in range(cols)]
        for r in range(rows)
    ]


def float16_matrix(rows: int, cols: int, seed: int, scale: float):
    return [
        [float16_round(deterministic_float(seed, r * cols + c, scale)) for c in range(cols)]
        for r in range(rows)
    ]


def bfloat16_vector(length: int, seed: int, scale: float):
    return [bfloat16_round(deterministic_float(seed, i, scale)) for i in range(length)]


def bfloat16_matrix(rows: int, cols: int, seed: int, scale: float):
    return [
        [bfloat16_round(deterministic_float(seed, r * cols + c, scale)) for c in range(cols)]
        for r in range(rows)
    ]


def q8_matrix(rows: int, cols: int, seed: int, scale: float):
    block_scale = float16_round(scale / 64.0)
    return [
        [block_scale * round(deterministic_float(seed, r * cols + c, 60.0)) for c in range(cols)]
        for r in range(rows)
    ]


def layer_norm(matrix, weight, bias=None):
    output = []
    for row in matrix:
        count = len(row)
        mean = sum(row) / count
        variance = sum((v - mean) ** 2 for v in row) / count
        inv_std = 1.0 / math.sqrt(variance + LAYER_NORM_EPSILON)
        if bias is None:
            output.append([(row[c] - mean) * inv_std * weight[c] for c in range(count)])
        else:
            output.append([(row[c] - mean) * inv_std * weight[c] + bias[c] for c in range(count)])
    return output


def matmul_transposed(lhs, rhs):
    return [[sum(xr[k] * wr[k] for k in range(len(xr))) for wr in rhs] for xr in lhs]


def add_bias(matrix, bias):
    return [[row[c] + bias[c] for c in range(len(bias))] for row in matrix]


def add_residual(lhs, rhs):
    return [[lhs[r][c] + rhs[r][c] for c in range(len(lhs[r]))] for r in range(len(lhs))]


def rope_neox(matrix, theta: float):
    seq_len = len(matrix)
    half = HEAD_DIMENSION // 2
    output = [row[:] for row in matrix]
    for pos in range(seq_len):
        for head in range(HEAD_COUNT):
            base = head * HEAD_DIMENSION
            for d in range(half):
                angle = pos * (theta ** (-2.0 * d / HEAD_DIMENSION))
                ca, sa = math.cos(angle), math.sin(angle)
                v0, v1 = output[pos][base + d], output[pos][base + half + d]
                output[pos][base + d] = v0 * ca - v1 * sa
                output[pos][base + half + d] = v0 * sa + v1 * ca
    return output


def attention(query, key, value, window_half: int):
    seq_len = len(query)
    scale = 1.0 / math.sqrt(HEAD_DIMENSION)
    output = [[0.0] * HIDDEN_SIZE for _ in range(seq_len)]
    for head in range(HEAD_COUNT):
        base = head * HEAD_DIMENSION
        for i in range(seq_len):
            start_j = max(0, i - window_half) if window_half > 0 else 0
            end_j = min(seq_len, i + window_half + 1) if window_half > 0 else seq_len
            scores = [
                sum(query[i][base + d] * key[j][base + d] for d in range(HEAD_DIMENSION)) * scale
                for j in range(start_j, end_j)
            ]
            max_score = max(scores)
            exps = [math.exp(s - max_score) for s in scores]
            denom = sum(exps)
            for d in range(HEAD_DIMENSION):
                output[i][base + d] = (
                    sum(exps[idx] * value[start_j + idx][base + d] for idx in range(len(exps)))
                    / denom
                )
    return output


def gelu_erf(value: float) -> float:
    return 0.5 * value * (1.0 + math.erf(value / math.sqrt(2.0)))


def tokenize_simple(text: str):
    return [5 + (ord(ch) - ord("a")) if "a" <= ch <= "z" else 0 for ch in text]


def run_forward(tokens, question_type_index: int):
    markers = [i for i, tok in enumerate(tokens) if tok == 4]
    embedding = q8_matrix(VOCAB_SIZE, HIDDEN_SIZE, 11, 0.4)
    hidden = layer_norm([embedding[t] for t in tokens], float32_vector(HIDDEN_SIZE, 12, 0.05, 1.0))

    for layer_idx in range(2):
        normed = (
            layer_norm(hidden, float32_vector(HIDDEN_SIZE, 100 + layer_idx, 0.05, 1.0))
            if layer_idx > 0
            else hidden
        )
        qkv = matmul_transposed(normed, q8_matrix(3 * HIDDEN_SIZE, HIDDEN_SIZE, 110 + layer_idx, 0.15))
        q = [r[:HIDDEN_SIZE] for r in qkv]
        k = [r[HIDDEN_SIZE : 2 * HIDDEN_SIZE] for r in qkv]
        v = [r[2 * HIDDEN_SIZE :] for r in qkv]
        theta = GLOBAL_ROPE_THETA if layer_idx == 0 else LOCAL_ROPE_THETA
        window_half = 0 if layer_idx == 0 else SLIDING_WINDOW_HALF
        q = rope_neox(q, theta)
        k = rope_neox(k, theta)
        attn_out = attention(q, k, v, window_half)
        out_weight = (
            float16_matrix(HIDDEN_SIZE, HIDDEN_SIZE, 120 + layer_idx, 0.15)
            if layer_idx == 0
            else bfloat16_matrix(HIDDEN_SIZE, HIDDEN_SIZE, 120 + layer_idx, 0.15)
        )
        hidden = add_residual(hidden, matmul_transposed(attn_out, out_weight))
        ffn_norm = layer_norm(hidden, float32_vector(HIDDEN_SIZE, 130 + layer_idx, 0.05, 1.0))
        ffn_up = matmul_transposed(
            ffn_norm,
            q8_matrix(2 * ENCODER_INTERMEDIATE_SIZE, HIDDEN_SIZE, 140 + layer_idx, 0.15),
        )
        gated = [
            [gelu_erf(r[c]) * r[ENCODER_INTERMEDIATE_SIZE + c] for c in range(ENCODER_INTERMEDIATE_SIZE)]
            for r in ffn_up
        ]
        hidden = add_residual(
            hidden,
            matmul_transposed(gated, q8_matrix(HIDDEN_SIZE, ENCODER_INTERMEDIATE_SIZE, 150 + layer_idx, 0.15)),
        )

    token_types = float32_matrix(3, HIDDEN_SIZE, 14, 0.1, 0.0)
    hidden = add_bias(
        layer_norm(hidden, float32_vector(HIDDEN_SIZE, 13, 0.05, 1.0)),
        token_types[question_type_index],
    )

    # Decision layer 2
    dec_norm = layer_norm(
        hidden,
        float32_vector(HIDDEN_SIZE, 201, 0.05, 1.0),
        float32_vector(HIDDEN_SIZE, 202, 0.05, 0.0),
    )
    qkv = add_bias(
        matmul_transposed(dec_norm, q8_matrix(3 * HIDDEN_SIZE, HIDDEN_SIZE, 203, 0.15)),
        float32_vector(3 * HIDDEN_SIZE, 204, 0.05, 0.0),
    )
    q = [r[:HIDDEN_SIZE] for r in qkv]
    k = [r[HIDDEN_SIZE : 2 * HIDDEN_SIZE] for r in qkv]
    v = [r[2 * HIDDEN_SIZE :] for r in qkv]
    attn_out = attention(q, k, v, 0)
    hidden = add_residual(
        hidden,
        add_bias(
            matmul_transposed(attn_out, q8_matrix(HIDDEN_SIZE, HIDDEN_SIZE, 205, 0.15)),
            float32_vector(HIDDEN_SIZE, 206, 0.05, 0.0),
        ),
    )
    ffn_norm = layer_norm(
        hidden,
        float32_vector(HIDDEN_SIZE, 207, 0.05, 1.0),
        float32_vector(HIDDEN_SIZE, 208, 0.05, 0.0),
    )
    ffn_up = add_bias(
        matmul_transposed(ffn_norm, q8_matrix(DECISION_INTERMEDIATE_SIZE, HIDDEN_SIZE, 209, 0.15)),
        float32_vector(DECISION_INTERMEDIATE_SIZE, 210, 0.05, 0.0),
    )
    ffn_up = [[max(0.0, v) for v in row] for row in ffn_up]
    hidden = add_residual(
        hidden,
        add_bias(
            matmul_transposed(ffn_up, q8_matrix(HIDDEN_SIZE, DECISION_INTERMEDIATE_SIZE, 211, 0.15)),
            float32_vector(HIDDEN_SIZE, 212, 0.05, 0.0),
        ),
    )

    marker_hidden = [hidden[m] for m in markers]
    scorer_norm = layer_norm(
        marker_hidden,
        float32_vector(HIDDEN_SIZE, 21, 0.05, 1.0),
        float32_vector(HIDDEN_SIZE, 22, 0.05, 0.0),
    )
    scorer_hidden = add_bias(
        matmul_transposed(scorer_norm, q8_matrix(HIDDEN_SIZE, HIDDEN_SIZE, 23, 0.2)),
        float32_vector(HIDDEN_SIZE, 24, 0.05, 0.0),
    )
    scorer_hidden = [[gelu_erf(v) for v in row] for row in scorer_hidden]
    out_w = bfloat16_vector(HIDDEN_SIZE, 25, 0.3)
    out_b = float32_vector(1, 26, 0.05, 0.0)[0]
    return [sum(row[c] * out_w[c] for c in range(HIDDEN_SIZE)) + out_b for row in scorer_hidden]


def softmax(logits, temperature: float):
    scaled = [v / temperature for v in logits]
    max_val = max(scaled)
    exps = [math.exp(v - max_val) for v in scaled]
    denom = sum(exps)
    return [e / denom for e in exps]


def main() -> int:
    choice_tokens = (
        [1]
        + tokenize_simple("choice question: pick")
        + [2]
        + [4] + tokenize_simple(" alpha: abc")
        + [4] + tokenize_simple(" beta: def")
        + [4] + tokenize_simple(" gamma: ghi")
        + [2]
        + tokenize_simple("abcdefghi")
        + [2]
    )
    choice_probs = softmax(run_forward(choice_tokens, 0), CHOICE_BUCKET_TEMPERATURE)

    score_tokens = (
        [1]
        + tokenize_simple("score question: score")
        + [2]
        + [4] + tokenize_simple(" level 0: low")
        + [4] + tokenize_simple(" level 1: high")
        + [2]
        + tokenize_simple("abcdefghi")
        + [2]
    )
    score_probs = softmax(run_forward(score_tokens, 1), 1.0)
    score_value = sum(i * p for i, p in enumerate(score_probs))

    noul_tokens = (
        [1]
        + tokenize_simple("noul question: holds")
        + [2]
        + [4] + tokenize_simple(" false: no, the statement does not hold")
        + [4] + tokenize_simple(" true: yes, the statement holds")
        + [2]
        + tokenize_simple("abcdefghi")
        + [2]
    )
    noul_probs = softmax(run_forward(noul_tokens, 2), 1.0)

    print("choice (temp 1.25):", [f"{p:.6f}" for p in choice_probs])
    print("score  (temp 1.00):", [f"{p:.6f}" for p in score_probs], f"expected={score_value:.6f}")
    print("noul   (temp 1.00):", [f"{p:.6f}" for p in noul_probs], f"prob_true={noul_probs[1]:.6f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
