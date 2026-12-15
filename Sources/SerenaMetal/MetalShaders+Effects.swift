extension MetalShaders {
  /// Metal Shading Language (MSL) shader suite for `PrimitiveKind.effect` covering all 6 built-in
  /// effects (`meshGradient`, `glow`, `pulse`, `grain`, `shimmer`, `liquidGlass` with polynomial
  /// `smin` smooth union, and `audioBars`) plus custom `ShaderEffect`/`LayerEffect` template.
  static var effectsMSL: String {
    "\(effectsCoreMSL)\n\(effectsGlassAndEntryMSL)"
  }

  private static let effectsCoreMSL = #"""
    constant uint EFFECT_MESH_GRADIENT = 0u;
    constant uint EFFECT_GLOW = 1u;
    constant uint EFFECT_PULSE = 2u;
    constant uint EFFECT_GRAIN = 3u;
    constant uint EFFECT_SHIMMER = 4u;
    constant uint EFFECT_LIQUID_GLASS = 5u;
    constant uint EFFECT_AUDIO_BARS = 6u;
    constant uint EFFECT_CUSTOM = 7u;

    struct EffectPassUniform {
      float4 viewport_time;
      float4 flags;
      float4 projection;
      float4 backdrop_place;
      uint4 fade;
    };
    static_assert(sizeof(EffectPassUniform) == 80, "EffectPassUniform must be 80 bytes");

    struct GPUEffectPayload {
      float4 rect;
      float4 radii;
      float4 clip;
      uint4 header;
      float4 timing;
      float4 params;
      float4 color0;
      float4 color1;
      float4 color2;
      float4 color3;
      float4 sibling_rect;
      float4 sibling_radii;
      float4 bars0;
      float4 bars1;
      float4 bars2;
      float4 bars3;
    };
    static_assert(sizeof(GPUEffectPayload) == 256, "GPUEffectPayload must be 256 bytes");

    struct EffectOut {
      float4 pos [[position]];
    };

    inline float eff_smoothstep(float e0, float e1, float x) {
      float denom = e1 - e0;
      if (abs(denom) <= 1e-6f) {
        return (x >= e1) ? 1.0f : 0.0f;
      }
      float t = clamp((x - e0) / denom, 0.0f, 1.0f);
      return t * t * (3.0f - 2.0f * t);
    }

    inline bool eff_valid_rect(float4 r) {
      return isfinite(r.x) && isfinite(r.y) && isfinite(r.z) && isfinite(r.w)
        && r.z > 0.0f && r.w > 0.0f;
    }

    inline bool eff_valid_sibling(constant GPUEffectPayload &payload) {
      return eff_valid_rect(payload.sibling_rect)
        && isfinite(payload.params.y) && payload.params.y > 0.0f && payload.params.y < 1e20f;
    }

    inline float4 eff_draw_bounds(constant GPUEffectPayload &payload) {
      float4 r = payload.rect;
      if (!eff_valid_rect(r)) { return float4(0.0f); }
      float min_x = r.x;
      float min_y = r.y;
      float max_x = r.x + r.z;
      float max_y = r.y + r.w;
      if (payload.header.x == EFFECT_LIQUID_GLASS && eff_valid_sibling(payload)) {
        min_x = min(min_x, payload.sibling_rect.x);
        min_y = min(min_y, payload.sibling_rect.y);
        max_x = max(max_x, payload.sibling_rect.x + payload.sibling_rect.z);
        max_y = max(max_y, payload.sibling_rect.y + payload.sibling_rect.w);
      }
      float rad = clamp(payload.timing.z, 0.0f, 256.0f);
      float pad = 1.5f;
      if (payload.header.x == EFFECT_GLOW) {
        pad = rad * 3.0f + 2.0f;
      } else if (payload.header.x == EFFECT_PULSE) {
        pad = rad + 2.0f;
      }
      float ox = min_x - pad;
      float oy = min_y - pad;
      return float4(ox, oy, max((max_x + pad) - ox, 0.0f), max((max_y + pad) - oy, 0.0f));
    }

    vertex EffectOut effect_vs(
      uint vi [[vertex_id]],
      constant EffectPassUniform &pass_u [[buffer(0)]],
      constant GPUEffectPayload &payload [[buffer(1)]]
    ) {
      float4 bounds = eff_draw_bounds(payload);
      float2 corner = float2(float(vi & 1u), float(vi >> 1u));
      float2 p = bounds.xy + corner * bounds.zw;
      float2 size_px = (pass_u.projection.z > 0.0f)
        ? pass_u.projection.zw
        : pass_u.viewport_time.xy;
      float2 local = p - pass_u.projection.xy;
      float nx = local.x / max(size_px.x, 1.0f) * 2.0f - 1.0f;
      float ny = 1.0f - local.y / max(size_px.y, 1.0f) * 2.0f;
      EffectOut o;
      o.pos = float4(nx, ny, 0.0f, 1.0f);
      return o;
    }

    inline float2 eff_glass_sdf(float2 pt, constant GPUEffectPayload &payload) {
      float2 h1 = payload.rect.zw * 0.5f;
      float d1 = sd_rounded(pt - (payload.rect.xy + h1), h1, payload.radii);
      if (eff_valid_sibling(payload)) {
        float2 h2 = payload.sibling_rect.zw * 0.5f;
        float d2 = sd_rounded(
          pt - (payload.sibling_rect.xy + h2), h2, payload.sibling_radii);
        float k = min(payload.params.y, 4096.0f);
        float h = clamp(0.5f + 0.5f * (d2 - d1) / k, 0.0f, 1.0f);
        float d = mix(d2, d1, h) - k * h * (1.0f - h);
        return float2(d, h);
      }
      return float2(d1, 1.0f);
    }

    inline float4 eff_sample_place(
      texture2d<float> tex,
      sampler linear_smp,
      float4 place,
      float2 world_pt
    ) {
      if (place.z <= 0.0f || place.w <= 0.0f) { return float4(0.0f); }
      float2 uv = clamp((world_pt - place.xy) / place.zw, float2(0.0f), float2(1.0f));
      return tex.sample(linear_smp, uv, level(0.0f));
    }

    inline float4 eff_mesh_gradient(
      constant GPUEffectPayload &payload,
      float2 uv,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      float speed = (payload.params.x != 0.0f) ? payload.params.x : 1.0f;
      float t = payload.timing.x * speed;
      float amp = clamp(payload.timing.y, 0.0f, 0.5f);
      float wx = sin(uv.y * 3.14159265f + t) * cos(uv.x * 2.0f - t * 0.7f) * amp;
      float wy = cos(uv.x * 3.14159265f - t * 0.8f) * sin(uv.y * 2.0f + t * 0.6f) * amp;
      float u = clamp(uv.x + wx, 0.0f, 1.0f);
      float v = clamp(uv.y + wy, 0.0f, 1.0f);
      float su = u * u * (3.0f - 2.0f * u);
      float sv = v * v * (3.0f - 2.0f * v);
      float4 top = mix(payload.color0, payload.color1, su);
      float4 bot = mix(payload.color2, payload.color3, su);
      return mix(top, bot, sv) * (shape_cov * opacity);
    }

    inline float4 eff_glow(
      constant GPUEffectPayload &payload,
      float2 local,
      float d,
      float opacity
    ) {
      float radius = max(payload.timing.z, 1.0f);
      float intensity = max(payload.timing.y, 0.0f);
      float outside = max(d, 0.0f);
      float cut = 1.0f - eff_smoothstep(radius * 2.2f, radius * 3.0f, outside);
      if (cut <= 0.0f) { return float4(0.0f); }
      uint style = payload.header.z;
      if (style == 1u) {
        float core = exp(-abs(d) / max(radius * 0.18f, 1.0f));
        float halo = exp(-outside / radius) * 0.55f;
        float w = clamp((core + halo) * cut * intensity, 0.0f, 1.0f);
        float core_boost = clamp(core * 0.6f * intensity, 0.0f, 1.0f);
        float a = clamp(payload.color0.a * w, 0.0f, 1.0f);
        float boost = payload.color0.a * core_boost * 0.5f;
        float3 rgb = min(payload.color0.rgb * w + float3(boost), float3(a));
        return float4(rgb, a) * opacity;
      }
      if (style == 2u) {
        float angle = (abs(local.x) < 1e-6f && abs(local.y) < 1e-6f)
          ? (payload.timing.x * 1.2f)
          : (atan2(local.y, local.x) + payload.timing.x * 1.2f);
        float mix_t = 0.5f + 0.5f * sin(angle * 2.0f);
        float4 c2 = (payload.color1.a > 0.001f)
          ? payload.color1
          : float4(payload.color0.b, payload.color0.r, payload.color0.g, payload.color0.a);
        float4 tint = mix(payload.color0, c2, mix_t);
        float halo = exp(-outside / radius) * cut;
        float rim = exp(-abs(d) / max(radius * 0.35f, 1.0f)) * 0.4f * cut;
        float w = clamp((halo + rim) * intensity, 0.0f, 1.0f);
        return tint * (w * opacity);
      }
      float w = clamp(exp(-outside / radius) * cut * intensity, 0.0f, 1.0f);
      return payload.color0 * (w * opacity);
    }

    inline float4 eff_pulse(constant GPUEffectPayload &payload, float d, float opacity) {
      float radius = max(payload.timing.z, 1.0f);
      float intensity = max(payload.timing.y, 0.0f);
      float time = max(payload.timing.x, 0.0f);
      float speed = (payload.params.x > 0.0f) ? payload.params.x : 1.0f;
      float phase = fract(time * speed);
      uint style = payload.header.z;
      if (style == 1u) {
        float breath = 0.5f - 0.5f * cos(time * speed * 6.28318530f);
        float reach = max(radius * (0.35f + 0.65f * breath), 1.0f);
        float outside = max(d, 0.0f);
        float falloff = exp(-outside / reach)
          * (1.0f - eff_smoothstep(radius * 0.75f, radius + 1.0f, outside));
        float w = clamp(falloff * (0.35f + 0.65f * breath) * intensity, 0.0f, 1.0f);
        return payload.color0 * (w * opacity);
      }
      if (style == 2u) {
        float p1 = fract(phase + 0.5f);
        float rw = max(radius * 0.12f, 1.75f);
        float q0 = (d - phase * radius) / rw;
        float q1 = (d - p1 * radius) / rw;
        float r0 = exp(-(q0 * q0)) * (1.0f - phase);
        float r1 = exp(-(q1 * q1)) * (1.0f - p1);
        float mask = eff_smoothstep(-2.0f, 0.5f, d)
          * (1.0f - eff_smoothstep(radius - 2.0f, radius + 1.0f, d));
        float w = clamp((r0 + r1) * mask * intensity, 0.0f, 1.0f);
        return payload.color0 * (w * opacity);
      }
      float ring_dist = phase * radius;
      float ring_w = max(radius * 0.14f, 2.0f);
      float q = (d - ring_dist) / ring_w;
      float band = exp(-(q * q));
      float mask = (1.0f - phase) * eff_smoothstep(-2.0f, 0.5f, d)
        * (1.0f - eff_smoothstep(radius - 2.0f, radius + 1.0f, d));
      float w = clamp(band * mask * intensity, 0.0f, 1.0f);
      return payload.color0 * (w * opacity);
    }

    inline float4 eff_grain(
      constant GPUEffectPayload &payload,
      float2 p,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      float intensity = clamp(payload.timing.y, 0.0f, 1.0f);
      float raw_t = (isfinite(payload.timing.x) && payload.timing.x > 0.0f)
        ? min(payload.timing.x, 100000.0f)
        : 0.0f;
      uint hx = uint(clamp(floor(p.x), 0.0f, 1048575.0f));
      uint hy = uint(clamp(floor(p.y), 0.0f, 1048575.0f));
      uint ht = uint(clamp(floor(raw_t * 24.0f), 0.0f, 2400000.0f));
      uint h = (hx * 73856093u) ^ (hy * 19349663u) ^ (ht * 83492791u);
      h = (h ^ (h >> 16u)) * 0x45d9f3bu;
      h = (h ^ (h >> 16u)) * 0x45d9f3bu;
      h = h ^ (h >> 16u);
      float n = float(h & 0xFFFFu) / 65535.0f;
      float4 tint = (payload.color0.a > 0.001f) ? payload.color0 : float4(1.0f);
      return tint * (n * intensity * shape_cov * opacity);
    }

    inline float4 eff_shimmer(
      constant GPUEffectPayload &payload,
      float2 uv,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      float time = max(payload.timing.x, 0.0f);
      float intensity = clamp(payload.timing.y, 0.0f, 1.0f);
      float speed = (payload.params.x > 0.0f) ? payload.params.x : 1.0f;
      float angle = payload.params.y;
      float band_w = (payload.timing.z > 0.0f) ? clamp(payload.timing.z, 0.05f, 1.0f) : 0.28f;
      float2 dir = float2(cos(angle), sin(angle));
      float proj = dot(uv - float2(0.5f), dir) + 0.5f;
      float sweep = fract(time * speed) * 2.2f - 0.6f;
      float highlight = clamp(1.0f - abs(proj - sweep) / band_w, 0.0f, 1.0f);
      float soft = highlight * highlight * (3.0f - 2.0f * highlight);
      float4 tint = (payload.color0.a > 0.001f) ? payload.color0 : float4(1.0f);
      return tint * (soft * intensity * shape_cov * opacity);
    }
    """#
}

extension MetalShaders {
  private static let effectsGlassAndEntryMSL = #"""
    inline float4 eff_liquid_glass(
      constant GPUEffectPayload &payload,
      float2 p,
      float opacity,
      float4 place,
      texture2d<float> backdrop_tex,
      texture2d<float> blurred_tex,
      sampler linear_smp
    ) {
      float2 sdf_h = eff_glass_sdf(p, payload);
      float d = sdf_h.x;
      float blend_h = sdf_h.y;
      float cov = clamp(0.5f - d, 0.0f, 1.0f);
      if (cov <= 0.0f) { return float4(0.0f); }

      float eps = 0.75f;
      float gx = eff_glass_sdf(p + float2(eps, 0.0f), payload).x
        - eff_glass_sdf(p - float2(eps, 0.0f), payload).x;
      float gy = eff_glass_sdf(p + float2(0.0f, eps), payload).x
        - eff_glass_sdf(p - float2(0.0f, eps), payload).x;
      float glen = sqrt(gx * gx + gy * gy);
      float2 n = (glen > 1e-4f) ? float2(gx / glen, gy / glen) : float2(0.0f, -1.0f);

      float bevel = clamp((payload.params.x > 0.0f) ? payload.params.x : 14.0f, 2.0f, 48.0f);
      float intensity = clamp(payload.timing.y, 0.0f, 2.0f);
      float edge_depth = clamp(-d / bevel, 0.0f, 1.0f);
      float slope = (1.0f - edge_depth) * (1.0f - edge_depth);
      float2 refract_px = n * (-slope * bevel * 0.55f * intensity);
      float2 disp_px = n * (slope * min(bevel * 0.14f, 3.0f) * intensity);

      float frost = (payload.header.z == 1u) ? 0.25f : mix(0.35f, 0.72f, edge_depth);
      float2 p_r = p + refract_px + disp_px;
      float2 p_g = p + refract_px;
      float2 p_b = p + refract_px - disp_px;
      float4 sharp_r = eff_sample_place(backdrop_tex, linear_smp, place, p_r);
      float4 sharp_g = eff_sample_place(backdrop_tex, linear_smp, place, p_g);
      float4 sharp_b = eff_sample_place(backdrop_tex, linear_smp, place, p_b);
      float4 blur_r = eff_sample_place(blurred_tex, linear_smp, place, p_r);
      float4 blur_g = eff_sample_place(blurred_tex, linear_smp, place, p_g);
      float4 blur_b = eff_sample_place(blurred_tex, linear_smp, place, p_b);
      float4 refracted = float4(
        mix(sharp_r.r, blur_r.r, frost),
        mix(sharp_g.g, blur_g.g, frost),
        mix(sharp_b.b, blur_b.b, frost),
        clamp(mix(sharp_g.a, blur_g.a, frost), 0.0f, 1.0f)
      );

      float4 tint = (eff_valid_sibling(payload) && payload.color2.a > 0.001f)
        ? mix(payload.color2, payload.color0, blend_h)
        : payload.color0;
      float3 base_rgb = tint.rgb + refracted.rgb * (1.0f - tint.a);
      float base_a = clamp(tint.a + refracted.a * (1.0f - tint.a), 0.0f, 1.0f);

      float3 n3 = normalize(float3(
        n.x * slope * 1.15f, n.y * slope * 1.15f, max(1.0f - slope * 0.65f, 0.25f)));
      float3 v3 = float3(0.0f, 0.0f, 1.0f);
      float ndotv = clamp(n3.z, 0.0f, 1.0f);
      float fresnel = 0.04f + 0.96f * safe_pow(1.0f - ndotv, 4.0f);
      float rim_band = exp(-abs(d + 0.75f) * 0.9f);
      float3 dir_light = normalize(float3(-0.45f, -0.75f, 0.48f));
      float3 dir_half = normalize(dir_light + v3);
      float dir_spec = safe_pow(max(dot(n3, dir_half), 0.0f), 28.0f) * (0.28f + 0.52f * slope);

      float ptr_spec = 0.0f;
      float ptr_sheen = 0.0f;
      if (isfinite(payload.params.z) && isfinite(payload.params.w)
        && payload.params.z >= 0.0f && payload.params.w >= 0.0f)
      {
        float4 ptr_box = payload.rect;
        if (eff_valid_sibling(payload)) {
          float ux0 = min(ptr_box.x, payload.sibling_rect.x);
          float uy0 = min(ptr_box.y, payload.sibling_rect.y);
          float ux1 = max(ptr_box.x + ptr_box.z, payload.sibling_rect.x + payload.sibling_rect.z);
          float uy1 = max(ptr_box.y + ptr_box.w, payload.sibling_rect.y + payload.sibling_rect.w);
          ptr_box = float4(ux0, uy0, ux1 - ux0, uy1 - uy0);
        }
        float2 ptr_uv = float2(payload.params.z, payload.params.w);
        float2 ptr_px = ptr_box.xy + ptr_uv * ptr_box.zw;
        float2 to_ptr = ptr_px - p;
        float ptr_dist = length(to_ptr);
        float denom = max(min(ptr_box.z, ptr_box.w) * 0.85f, 24.0f);
        float falloff = exp(-ptr_dist / denom);
        float3 ptr_dir = normalize(float3(to_ptr.x, to_ptr.y, max(bevel * 2.5f, 28.0f)));
        float3 ptr_half = normalize(ptr_dir + v3);
        ptr_spec = safe_pow(max(dot(n3, ptr_half), 0.0f), 18.0f) * falloff * 0.65f;
        ptr_sheen = falloff * 0.14f;
      }
      float spec = clamp(
        (fresnel * 0.55f + rim_band * 0.32f + dir_spec + ptr_spec + ptr_sheen) * intensity,
        0.0f, 1.0f
      );
      float3 rim_col = (payload.color1.a > 0.001f) ? payload.color1.rgb : float3(1.0f);
      float out_a = clamp(max(base_a, spec), 0.0f, 1.0f);
      float3 rgb = clamp(
        base_rgb + rim_col * spec * (1.0f - base_rgb * 0.35f), float3(0.0f), float3(out_a));
      return float4(rgb, out_a) * (cov * opacity);
    }

    inline float eff_fetch_bar(constant GPUEffectPayload &payload, int idx) {
      int q = idx >> 2;
      int m = idx & 3;
      float4 v = (q == 0) ? payload.bars0
        : ((q == 1) ? payload.bars1 : ((q == 2) ? payload.bars2 : payload.bars3));
      return v[m];
    }

    inline float4 eff_audio_bars(
      constant GPUEffectPayload &payload,
      float2 p,
      float shape_cov,
      float opacity
    ) {
      if (shape_cov <= 0.0f) { return float4(0.0f); }
      uint ucount = (payload.header.z > 0u) ? min(payload.header.z, 16u) : 16u;
      int count = int(max(ucount, 1u));
      float slot_w = payload.rect.z / float(count);
      float2 rel = p - payload.rect.xy;
      int idx = clamp(int(floor(rel.x / max(slot_w, 1e-4f))), 0, count - 1);
      float level = clamp(eff_fetch_bar(payload, idx), 0.0f, 1.0f);
      float gap_ratio = (payload.params.x > 0.0f) ? clamp(payload.params.x, 0.05f, 0.8f) : 0.32f;
      float bar_w = max(slot_w * (1.0f - gap_ratio), 1.0f);
      float min_h = min(bar_w, payload.rect.w);
      float bar_h = mix(min_h, payload.rect.w, level);
      float bar_cx = (float(idx) + 0.5f) * slot_w;
      float bar_cy = (payload.params.y > 0.5f)
        ? (payload.rect.w - bar_h * 0.5f)
        : (payload.rect.w * 0.5f);
      float2 bar_half = float2(bar_w * 0.5f, bar_h * 0.5f);
      float max_pill = min(bar_half.x, bar_half.y);
      float pill_r = (payload.timing.z > 0.0f) ? min(payload.timing.z, max_pill) : max_pill;
      float bd = sd_rounded(rel - float2(bar_cx, bar_cy), bar_half, float4(pill_r));
      float bar_cov = clamp(0.5f - bd, 0.0f, 1.0f) * shape_cov;
      if (bar_cov <= 0.0f) { return float4(0.0f); }
      float grad_t = clamp(1.0f - (rel.y - (bar_cy - bar_half.y)) / max(bar_h, 1.0f), 0.0f, 1.0f);
      float4 top_col = (payload.color1.a > 0.001f) ? payload.color1 : payload.color0;
      return mix(payload.color0, top_col, grad_t) * (bar_cov * opacity);
    }

    fragment float4 effect_fs(
      EffectOut v_in [[stage_in]],
      constant EffectPassUniform &pass_u [[buffer(0)]],
      constant GPUEffectPayload &payload [[buffer(1)]],
      texture2d<float> backdrop_tex [[texture(0)]],
      texture2d<float> blurred_tex [[texture(1)]],
      sampler linear_smp [[sampler(0)]]
    ) {
      if (!eff_valid_rect(payload.rect)) { return float4(0.0f); }
      float opacity = isfinite(payload.timing.w) ? clamp(payload.timing.w, 0.0f, 1.0f) : 0.0f;
      if (opacity <= 0.0f) { return float4(0.0f); }
      float2 p = v_in.pos.xy + pass_u.projection.xy;
      float clip_cov = clip_alpha_stops(p, payload.clip, pass_u.fade, pass_u.flags.zw);
      if (clip_cov <= 0.0f) { return float4(0.0f); }

      float2 half_ext = payload.rect.zw * 0.5f;
      float2 local = p - (payload.rect.xy + half_ext);
      float2 uv = clamp((p - payload.rect.xy) / max(payload.rect.zw, float2(1e-4f)), 0.0f, 1.0f);
      float d = sd_rounded(local, half_ext, payload.radii);
      float shape_cov = clamp(0.5f - d, 0.0f, 1.0f);

      uint kind = payload.header.x;
      float4 col = float4(0.0f);
      if (kind == EFFECT_MESH_GRADIENT) {
        col = eff_mesh_gradient(payload, uv, shape_cov, opacity);
      } else if (kind == EFFECT_GLOW) {
        col = eff_glow(payload, local, d, opacity);
      } else if (kind == EFFECT_PULSE) {
        col = eff_pulse(payload, d, opacity);
      } else if (kind == EFFECT_GRAIN) {
        col = eff_grain(payload, p, shape_cov, opacity);
      } else if (kind == EFFECT_SHIMMER) {
        col = eff_shimmer(payload, uv, shape_cov, opacity);
      } else if (kind == EFFECT_LIQUID_GLASS) {
        col = eff_liquid_glass(
          payload, p, opacity, pass_u.backdrop_place, backdrop_tex, blurred_tex, linear_smp);
      } else if (kind == EFFECT_AUDIO_BARS) {
        col = eff_audio_bars(payload, p, shape_cov, opacity);
      } else if (shape_cov > 0.0f) {
        float4 c1 = (payload.color1.a > 0.001f) ? payload.color1 : payload.color0;
        float4 tint = mix(payload.color0, c1, uv.x);
        float w = clamp(payload.timing.y, 0.0f, 1.0f);
        if (payload.header.y == 0u) {
          float4 bg = eff_sample_place(backdrop_tex, linear_smp, pass_u.backdrop_place, p);
          col = mix(bg, tint, w) * (shape_cov * opacity);
        } else {
          col = tint * (w * shape_cov * opacity);
        }
      }
      return col * clip_cov;
    }
    """#

  private static let effectInputsMSL = #"""
    struct EffectInputs {
      device const float4 *values;
      uint count;
      texture2d<float> auxiliary0;
      texture2d<float> auxiliary1;
      sampler linear_smp;
    };

    inline float4 effect_uniform(thread const EffectInputs &inputs, uint i) {
      return i < inputs.count ? inputs.values[i] : float4(0.0f);
    }

    inline float4 effect_sample(thread const EffectInputs &inputs, uint slot, float2 uv) {
      if (slot == 0u) { return inputs.auxiliary0.sample(inputs.linear_smp, uv, level(0)); }
      if (slot == 1u) { return inputs.auxiliary1.sample(inputs.linear_smp, uv, level(0)); }
      return float4(0.0f);
    }
    """#

  /// Composes a standalone MSL library splicing a custom `eval_custom_effect` fragment function.
  static func customEffectMSL(body: String) -> String {
    let customEntry = #"""
      fragment float4 effect_custom_fs(
        EffectOut v_in [[stage_in]],
        constant EffectPassUniform &pass_u [[buffer(0)]],
        constant GPUEffectPayload &payload [[buffer(1)]],
        device const float4 *arena [[buffer(2)]],
        texture2d<float> auxiliary0 [[texture(2)]],
        texture2d<float> auxiliary1 [[texture(3)]],
        texture2d<float> backdrop_tex [[texture(0)]],
        texture2d<float> blurred_tex [[texture(1)]],
        sampler linear_smp [[sampler(0)]]
      ) {
        if (!eff_valid_rect(payload.rect)) { return float4(0.0f); }
        float opacity = isfinite(payload.timing.w) ? clamp(payload.timing.w, 0.0f, 1.0f) : 0.0f;
        if (opacity <= 0.0f) { return float4(0.0f); }
        float2 p = v_in.pos.xy + pass_u.projection.xy;
        float clip_cov = clip_alpha_stops(p, payload.clip, pass_u.fade, pass_u.flags.zw);
        if (clip_cov <= 0.0f) { return float4(0.0f); }
        float2 half_ext = payload.rect.zw * 0.5f;
        float2 local = p - (payload.rect.xy + half_ext);
        float2 uv = clamp((p - payload.rect.xy) / max(payload.rect.zw, float2(1e-4f)), 0.0f, 1.0f);
        float d = sd_rounded(local, half_ext, payload.radii);
        float shape_cov = clamp(0.5f - d, 0.0f, 1.0f);
        if (shape_cov <= 0.0f) { return float4(0.0f); }
        float4 bg = eff_sample_place(backdrop_tex, linear_smp, pass_u.backdrop_place, p);
        float4 blur_bg = eff_sample_place(blurred_tex, linear_smp, pass_u.backdrop_place, p);
        EffectInputs inputs = {
          arena + as_type<uint>(payload.bars3.x), as_type<uint>(payload.bars3.y),
          auxiliary0, auxiliary1, linear_smp
        };
        return eval_custom_effect(p, uv, payload, bg, blur_bg, inputs)
          * (shape_cov * opacity * clip_cov);
      }
      """#
    return [headerAndTypesMSL, clipMSL, effectsMSL, effectInputsMSL, body, customEntry]
      .joined(separator: "\n")
  }
}
