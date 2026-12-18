unit Takt.Metal.Shaders;

{$I Takt.Shared.inc}

interface

const
  TAKT_METAL_MAX_HEAD_DIMENSION = 64;
  TAKT_BIAS_MODE_RESIDUAL = 1;
  TAKT_BIAS_MODE_RESIDUAL_AND_BIAS = 2;
  TAKT_BIAS_MODE_BIAS_ONLY = 3;

function TaktMetalShaderSource: UTF8String;

implementation

uses
  SysUtils,

  Takt.Quant;

function TaktMetalShaderSource: UTF8String;
var
  HeaderDefines: UTF8String;
begin
  HeaderDefines := UTF8String(
    '#include <metal_stdlib>'#10 +
    'using namespace metal;'#10 +
    '#define TAKT_Q8_BLOCK_ELEMENTS ' + IntToStr(Q8_0_BLOCK_ELEMENTS) + 'u'#10 +
    '#define TAKT_Q8_BLOCK_BYTES ' + IntToStr(Q8_0_BLOCK_BYTES) + 'u'#10 +
    '#define TAKT_MAX_HEAD_DIMENSION ' +
      IntToStr(TAKT_METAL_MAX_HEAD_DIMENSION) + 'u'#10 +
    '#define TAKT_BIAS_MODE_RESIDUAL ' +
      IntToStr(TAKT_BIAS_MODE_RESIDUAL) + 'u'#10 +
    '#define TAKT_BIAS_MODE_RESIDUAL_AND_BIAS ' +
      IntToStr(TAKT_BIAS_MODE_RESIDUAL_AND_BIAS) + 'u'#10 +
    '#define TAKT_BIAS_MODE_BIAS_ONLY ' +
      IntToStr(TAKT_BIAS_MODE_BIAS_ONLY) + 'u'#10#10);

  Result := HeaderDefines +
    'static inline float decode_q8_0_element('#10 +
    '    device const uchar* raw, uint element_index) {'#10 +
    '  uint block_index = element_index / TAKT_Q8_BLOCK_ELEMENTS;'#10 +
    '  uint lane = element_index % TAKT_Q8_BLOCK_ELEMENTS;'#10 +
    '  device const uchar* block_ptr = raw + block_index * TAKT_Q8_BLOCK_BYTES;'#10 +
    '  ushort scale_bits = (ushort)block_ptr[0] | ((ushort)block_ptr[1] << 8);'#10 +
    '  float scale = float(as_type<half>(scale_bits));'#10 +
    '  int8_t quantized = as_type<int8_t>(block_ptr[2u + lane]);'#10 +
    '  return scale * float(quantized);'#10 +
    '}'#10 +
    #10 +
    'static inline float decode_embedding_element('#10 +
    '    device const uchar* emb_raw, uint element_index, uint is_q8) {'#10 +
    '  return (is_q8 != 0u)'#10 +
    '    ? decode_q8_0_element(emb_raw, element_index)'#10 +
    '    : float(((device const half*)emb_raw)[element_index]);'#10 +
    '}'#10 +
    #10 +
    'static inline float reduce_sum('#10 +
    '    threadgroup float* scratch, float value, uint tid, uint tg_size) {'#10 +
    '  scratch[tid] = value;'#10 +
    '  threadgroup_barrier(mem_flags::mem_threadgroup);'#10 +
    '  for (uint stride = tg_size >> 1; stride > 0u; stride >>= 1) {'#10 +
    '    if (tid < stride) scratch[tid] += scratch[tid + stride];'#10 +
    '    threadgroup_barrier(mem_flags::mem_threadgroup);'#10 +
    '  }'#10 +
    '  float total = scratch[0];'#10 +
    '  threadgroup_barrier(mem_flags::mem_threadgroup);'#10 +
    '  return total;'#10 +
    '}'#10 +
    #10 +
    'kernel void dequant_q8_0_to_f16('#10 +
    '    device const uchar* src [[buffer(0)]],'#10 +
    '    device half* dst [[buffer(1)]],'#10 +
    '    constant uint& count [[buffer(2)]],'#10 +
    '    uint gid [[thread_position_in_grid]]) {'#10 +
    '  if (gid >= count) return;'#10 +
    '  dst[gid] = half(decode_q8_0_element(src, gid));'#10 +
    '}'#10 +
    #10 +
    'struct EmbedParams {'#10 +
    '  uint seq_len;'#10 +
    '  uint hidden;'#10 +
    '  uint is_q8;'#10 +
    '  float eps;'#10 +
    '};'#10 +
    #10 +
    'kernel void embed_and_norm('#10 +
    '    device const int* token_ids [[buffer(0)]],'#10 +
    '    device const uchar* emb_raw [[buffer(1)]],'#10 +
    '    device const float* norm_w [[buffer(2)]],'#10 +
    '    device half* out_buf [[buffer(3)]],'#10 +
    '    constant EmbedParams& p [[buffer(4)]],'#10 +
    '    uint row [[threadgroup_position_in_grid]],'#10 +
    '    uint tid [[thread_index_in_threadgroup]],'#10 +
    '    uint tg_size [[threads_per_threadgroup]]) {'#10 +
    '  if (row >= p.seq_len) return;'#10 +
    '  threadgroup float shared_sum[256];'#10 +
    '  uint tok_base = (uint)token_ids[row] * p.hidden;'#10 +
    '  float local_sum = 0.0f;'#10 +
    '  for (uint c = tid; c < p.hidden; c += tg_size) {'#10 +
    '    local_sum += decode_embedding_element(emb_raw, tok_base + c, p.is_q8);'#10 +
    '  }'#10 +
    '  float mean = reduce_sum(shared_sum, local_sum, tid, tg_size) / float(p.hidden);'#10 +
    '  float local_var = 0.0f;'#10 +
    '  for (uint c = tid; c < p.hidden; c += tg_size) {'#10 +
    '    float d = decode_embedding_element(emb_raw, tok_base + c, p.is_q8) - mean;'#10 +
    '    local_var += d * d;'#10 +
    '  }'#10 +
    '  float variance = reduce_sum(shared_sum, local_var, tid, tg_size) / float(p.hidden);'#10 +
    '  float inv_std = rsqrt(variance + p.eps);'#10 +
    '  for (uint c = tid; c < p.hidden; c += tg_size) {'#10 +
    '    float v = decode_embedding_element(emb_raw, tok_base + c, p.is_q8);'#10 +
    '    out_buf[row * p.hidden + c] = half((v - mean) * inv_std * norm_w[c]);'#10 +
    '  }'#10 +
    '}'#10 +
    #10 +
    'struct NormParams {'#10 +
    '  uint rows;'#10 +
    '  uint cols;'#10 +
    '  uint has_bias;'#10 +
    '  float eps;'#10 +
    '};'#10 +
    #10 +
    'kernel void layernorm_f16('#10 +
    '    device const half* inp [[buffer(0)]],'#10 +
    '    device const float* w [[buffer(1)]],'#10 +
    '    device const float* b [[buffer(2)]],'#10 +
    '    device half* out_buf [[buffer(3)]],'#10 +
    '    constant NormParams& p [[buffer(4)]],'#10 +
    '    uint row [[threadgroup_position_in_grid]],'#10 +
    '    uint tid [[thread_index_in_threadgroup]],'#10 +
    '    uint tg_size [[threads_per_threadgroup]]) {'#10 +
    '  if (row >= p.rows) return;'#10 +
    '  threadgroup float scratch[256];'#10 +
    '  uint base = row * p.cols;'#10 +
    '  float s = 0.0f;'#10 +
    '  for (uint c = tid; c < p.cols; c += tg_size) s += float(inp[base + c]);'#10 +
    '  float mean = reduce_sum(scratch, s, tid, tg_size) / float(p.cols);'#10 +
    '  float v = 0.0f;'#10 +
    '  for (uint c = tid; c < p.cols; c += tg_size) {'#10 +
    '    float d = float(inp[base + c]) - mean;'#10 +
    '    v += d * d;'#10 +
    '  }'#10 +
    '  float variance = reduce_sum(scratch, v, tid, tg_size) / float(p.cols);'#10 +
    '  float inv_std = rsqrt(variance + p.eps);'#10 +
    '  for (uint c = tid; c < p.cols; c += tg_size) {'#10 +
    '    float y = (float(inp[base + c]) - mean) * inv_std * w[c];'#10 +
    '    if (p.has_bias != 0u) y += b[c];'#10 +
    '    out_buf[base + c] = half(y);'#10 +
    '  }'#10 +
    '}'#10 +
    #10 +
    'struct BiasParams {'#10 +
    '  uint rows;'#10 +
    '  uint cols;'#10 +
    '  uint add_residual;'#10 +
    '  uint apply_relu;'#10 +
    '};'#10 +
    #10 +
    'kernel void bias_res_relu_f16('#10 +
    '    device half* target [[buffer(0)]],'#10 +
    '    device const half* residual [[buffer(1)]],'#10 +
    '    device const float* bias [[buffer(2)]],'#10 +
    '    constant BiasParams& p [[buffer(3)]],'#10 +
    '    uint gid [[thread_position_in_grid]]) {'#10 +
    '  uint total = p.rows * p.cols;'#10 +
    '  if (gid >= total) return;'#10 +
    '  uint col = gid % p.cols;'#10 +
    '  float x = float(target[gid]);'#10 +
    '  if (p.add_residual == TAKT_BIAS_MODE_RESIDUAL) x += float(residual[gid]);'#10 +
    '  if (p.add_residual == TAKT_BIAS_MODE_RESIDUAL_AND_BIAS) x += float(residual[gid]) + bias[col];'#10 +
    '  if (p.add_residual == TAKT_BIAS_MODE_BIAS_ONLY) x += bias[col];'#10 +
    '  if (p.apply_relu != 0u && x < 0.0f) x = 0.0f;'#10 +
    '  target[gid] = half(x);'#10 +
    '}'#10 +
    #10 +
    'struct RoPEParams {'#10 +
    '  uint seq_len;'#10 +
    '  uint num_heads;'#10 +
    '  uint head_dim;'#10 +
    '  uint has_bias;'#10 +
    '  uint apply_rope;'#10 +
    '  float rope_theta;'#10 +
    '};'#10 +
    #10 +
    'kernel void split_qkv_rope_f16('#10 +
    '    device const half* qkv [[buffer(0)]],'#10 +
    '    device const float* bias [[buffer(1)]],'#10 +
    '    device half* q_out [[buffer(2)]],'#10 +
    '    device half* k_out [[buffer(3)]],'#10 +
    '    device half* v_out [[buffer(4)]],'#10 +
    '    constant RoPEParams& p [[buffer(5)]],'#10 +
    '    uint3 gid [[thread_position_in_grid]]) {'#10 +
    '  uint half_dim = p.head_dim >> 1;'#10 +
    '  uint d = gid.x;'#10 +
    '  uint head = gid.y;'#10 +
    '  uint pos = gid.z;'#10 +
    '  if (d >= half_dim || head >= p.num_heads || pos >= p.seq_len) return;'#10 +
    '  uint hidden = p.num_heads * p.head_dim;'#10 +
    '  uint base_qkv = pos * (3u * hidden);'#10 +
    '  uint h_off = head * p.head_dim;'#10 +
    '  uint idx0 = h_off + d;'#10 +
    '  uint idx1 = h_off + half_dim + d;'#10 +
    '  float q0 = float(qkv[base_qkv + idx0]);'#10 +
    '  float q1 = float(qkv[base_qkv + idx1]);'#10 +
    '  float k0 = float(qkv[base_qkv + hidden + idx0]);'#10 +
    '  float k1 = float(qkv[base_qkv + hidden + idx1]);'#10 +
    '  float v0 = float(qkv[base_qkv + 2u * hidden + idx0]);'#10 +
    '  float v1 = float(qkv[base_qkv + 2u * hidden + idx1]);'#10 +
    '  if (p.has_bias != 0u) {'#10 +
    '    q0 += bias[idx0]; q1 += bias[idx1];'#10 +
    '    k0 += bias[hidden + idx0]; k1 += bias[hidden + idx1];'#10 +
    '    v0 += bias[2u * hidden + idx0]; v1 += bias[2u * hidden + idx1];'#10 +
    '  }'#10 +
    '  if (p.apply_rope != 0u) {'#10 +
    '    float freq = pow(p.rope_theta, -2.0f * float(d) / float(p.head_dim));'#10 +
    '    float angle = float(pos) * freq;'#10 +
    '    float ca = cos(angle);'#10 +
    '    float sa = sin(angle);'#10 +
    '    float rq0 = q0 * ca - q1 * sa;'#10 +
    '    float rq1 = q0 * sa + q1 * ca;'#10 +
    '    float rk0 = k0 * ca - k1 * sa;'#10 +
    '    float rk1 = k0 * sa + k1 * ca;'#10 +
    '    q0 = rq0; q1 = rq1; k0 = rk0; k1 = rk1;'#10 +
    '  }'#10 +
    '  uint out_base = (head * p.seq_len + pos) * p.head_dim;'#10 +
    '  q_out[out_base + d] = half(q0);'#10 +
    '  q_out[out_base + half_dim + d] = half(q1);'#10 +
    '  k_out[out_base + d] = half(k0);'#10 +
    '  k_out[out_base + half_dim + d] = half(k1);'#10 +
    '  v_out[out_base + d] = half(v0);'#10 +
    '  v_out[out_base + half_dim + d] = half(v1);'#10 +
    '}'#10 +
    #10 +
    'struct AttnParams {'#10 +
    '  uint seq_len;'#10 +
    '  uint num_heads;'#10 +
    '  uint head_dim;'#10 +
    '  uint window_half;'#10 +
    '  float scale;'#10 +
    '};'#10 +
    #10 +
    'kernel void online_attention_f16('#10 +
    '    device const half* q_buf [[buffer(0)]],'#10 +
    '    device const half* k_buf [[buffer(1)]],'#10 +
    '    device const half* v_buf [[buffer(2)]],'#10 +
    '    device half* out_buf [[buffer(3)]],'#10 +
    '    constant AttnParams& p [[buffer(4)]],'#10 +
    '    uint2 tg_pos [[threadgroup_position_in_grid]],'#10 +
    '    uint tid [[thread_index_in_threadgroup]]) {'#10 +
    '  uint q_pos = tg_pos.x;'#10 +
    '  uint head = tg_pos.y;'#10 +
    '  if (q_pos >= p.seq_len || head >= p.num_heads) return;'#10 +
    '  threadgroup float dot_scratch[TAKT_MAX_HEAD_DIMENSION];'#10 +
    '  uint head_base = head * p.seq_len * p.head_dim;'#10 +
    '  float q_val = (tid < p.head_dim) ? float(q_buf[head_base + q_pos * p.head_dim + tid]) : 0.0f;'#10 +
    '  uint start_k = 0u;'#10 +
    '  uint end_k = p.seq_len;'#10 +
    '  if (p.window_half > 0u) {'#10 +
    '    start_k = (q_pos > p.window_half) ? (q_pos - p.window_half) : 0u;'#10 +
    '    uint w_end = q_pos + p.window_half + 1u;'#10 +
    '    if (w_end < end_k) end_k = w_end;'#10 +
    '  }'#10 +
    '  float m_val = -1e30f;'#10 +
    '  float l_val = 0.0f;'#10 +
    '  float acc = 0.0f;'#10 +
    '  for (uint k_pos = start_k; k_pos < end_k; ++k_pos) {'#10 +
    '    uint k_off = head_base + k_pos * p.head_dim + tid;'#10 +
    '    float k_val = (tid < p.head_dim) ? float(k_buf[k_off]) : 0.0f;'#10 +
    '    float dot_sum = reduce_sum(dot_scratch, q_val * k_val, tid, TAKT_MAX_HEAD_DIMENSION);'#10 +
    '    float score = dot_sum * p.scale;'#10 +
    '    float m_new = max(m_val, score);'#10 +
    '    float alpha = exp(m_val - m_new);'#10 +
    '    float prob = exp(score - m_new);'#10 +
    '    l_val = l_val * alpha + prob;'#10 +
    '    float v_val = (tid < p.head_dim) ? float(v_buf[k_off]) : 0.0f;'#10 +
    '    acc = acc * alpha + prob * v_val;'#10 +
    '    m_val = m_new;'#10 +
    '  }'#10 +
    '  if (tid < p.head_dim) {'#10 +
    '    uint hidden = p.num_heads * p.head_dim;'#10 +
    '    out_buf[q_pos * hidden + head * p.head_dim + tid] = half(acc / l_val);'#10 +
    '  }'#10 +
    '}'#10 +
    #10 +
    'static inline float gelu_erf_f32(float x) {'#10 +
    '  float ax = fabs(x) * 0.7071067811865475f;'#10 +
    '  float t = 1.0f / (1.0f + 0.3275911f * ax);'#10 +
    '  float poly = (((((1.061405429f * t - 1.453152027f) * t) + 1.421413741f) * t'#10 +
    '    - 0.284496736f) * t + 0.254829592f) * t;'#10 +
    '  float erf_v = 1.0f - poly * exp(-ax * ax);'#10 +
    '  if (x < 0.0f) erf_v = -erf_v;'#10 +
    '  return 0.5f * x * (1.0f + erf_v);'#10 +
    '}'#10 +
    #10 +
    'struct GeGLUParams {'#10 +
    '  uint rows;'#10 +
    '  uint inter;'#10 +
    '};'#10 +
    #10 +
    'kernel void geglu_f16('#10 +
    '    device const half* inp [[buffer(0)]],'#10 +
    '    device half* out_buf [[buffer(1)]],'#10 +
    '    constant GeGLUParams& p [[buffer(2)]],'#10 +
    '    uint2 gid [[thread_position_in_grid]]) {'#10 +
    '  uint col = gid.x;'#10 +
    '  uint row = gid.y;'#10 +
    '  if (col >= p.inter || row >= p.rows) return;'#10 +
    '  uint in_base = row * (2u * p.inter);'#10 +
    '  float a = float(inp[in_base + col]);'#10 +
    '  float g = float(inp[in_base + p.inter + col]);'#10 +
    '  out_buf[row * p.inter + col] = half(gelu_erf_f32(a) * g);'#10 +
    '}'#10;
end;

end.
