"""Blender 4.5 denim back clarity & 3D tangent-space normal map baker.

Builds a crisp 2048x2048 tangent-space normal map (denim-normal.png) from
pixel-aligned pocket/yoke/seam/stitch relief + 3x1 diagonal twill + leather
patch bevel + back-knee honeycombs, enhances back-panel micro-contrast &
clarity in denim.jpg and denim-seat.jpg (backup kept in Build/denim-backup/),
and wires the normal map into Build/Otoha-clothes.blend.

Run with Blender 4.5 bpy:
  /Users/conlinchen/.local/share/misaka-bpy/bin/python3 Tools/bake_denim_detail.py
"""
from pathlib import Path
import shutil
import numpy as np
import bpy


ROOT = Path(__file__).resolve().parent.parent
CLOTHING = ROOT / "Resources" / "Clothing"
BACKUP = ROOT / "Build" / "denim-backup"
BLEND = ROOT / "Build" / "Otoha-clothes.blend"


def load_rgb(path: Path) -> np.ndarray:
    """Load image via Blender as float32 RGB in top-to-bottom (row=0 -> v=0) order, [0, 1]."""
    img = bpy.data.images.load(str(path.resolve()), check_existing=False)
    w, h = img.size
    arr = np.array(img.pixels[:], dtype=np.float32).reshape(h, w, 4)[::-1, :, :3].copy()
    bpy.data.images.remove(img)
    return arr


def save_image(arr: np.ndarray, path: Path, fmt: str = "JPEG", quality: int = 94, non_color: bool = False):
    """Save top-to-bottom float32 RGB array [0, 1] via Blender."""
    h, w, _ = arr.shape
    rgba = np.ones((h, w, 4), dtype=np.float32)
    rgba[:, :, :3] = np.clip(arr[::-1, :, :], 0.0, 1.0)
    img = bpy.data.images.new(name=path.name, width=w, height=h, alpha=False)
    if non_color:
        img.colorspace_settings.name = "Non-Color"
    img.pixels.foreach_set(rgba.ravel())
    scene = bpy.context.scene
    rs = scene.render.image_settings
    rs.file_format = fmt
    rs.color_mode = "RGB"
    rs.color_depth = "8"
    if fmt == "JPEG":
        rs.quality = quality
    else:
        rs.compression = 65
    img.save_render(str(path.resolve()), scene=scene)
    bpy.data.images.remove(img)


def box_blur_2d(a: np.ndarray, radius: int) -> np.ndarray:
    """Fast separable 2D box blur using cumulative sums (exact, O(N))."""
    if radius <= 0:
        return a.copy()
    k = 2 * radius + 1
    # Horizontal
    pad_x = np.pad(a, ((0, 0), (radius, radius)), mode="edge")
    cs = np.cumsum(np.pad(pad_x, ((0, 0), (1, 0)), mode="constant"), axis=1, dtype=np.float64)
    tmp = (cs[:, k:] - cs[:, :-k]) / k
    # Vertical
    pad_y = np.pad(tmp, ((radius, radius), (0, 0)), mode="edge")
    cs = np.cumsum(np.pad(pad_y, ((1, 0), (0, 0)), mode="constant"), axis=0, dtype=np.float64)
    out = (cs[k:, :] - cs[:-k, :]) / k
    return out.astype(np.float32)


def smoothstep(lo: float, hi: float, x: np.ndarray) -> np.ndarray:
    t = np.clip((x - lo) / (hi - lo), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def build_uv_grids(h: int, w: int):
    """Return u, v, t (around-leg 0..1), pat_h (mm 750..115), and back mask."""
    ys = (np.arange(h, dtype=np.float32) + 0.5) / h
    xs = (np.arange(w, dtype=np.float32) + 0.5) / w
    u = xs[None, :]  # (1, w)
    v = ys[:, None]  # (h, 1)
    t = (u * 2.0) % 1.0  # 0=front, 0.25=outseam, 0.50=back center, 0.75=inseam
    pat_h = 750.0 - 635.0 * v

    # Smooth back mask:
    # Above crotch (v < 0.215): back is t in [0.23..0.52]
    # Below crotch (v >= 0.215): back is t in [0.23..0.77]
    upper_back = smoothstep(0.21, 0.26, t) * (1.0 - smoothstep(0.50, 0.55, t))
    lower_back = smoothstep(0.21, 0.26, t) * (1.0 - smoothstep(0.74, 0.79, t))
    below_crotch = smoothstep(0.195, 0.235, v)
    back_mask = upper_back * (1.0 - below_crotch) + lower_back * below_crotch
    return u, v, t, pat_h, back_mask


def enhance_and_build_height(rgb: np.ndarray, is_seated: bool = False):
    """Return (enhanced_rgb, height_mm) at full 4096x4096 resolution."""
    h, w, _ = rgb.shape
    u, v, t, pat_h, back_mask = build_uv_grids(h, w)

    lum = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]

    # Multi-scale luminance decomposition (zero color-fringing)
    blur_fine = box_blur_2d(lum, 3)
    blur_mid = box_blur_2d(lum, 12)
    blur_wide = box_blur_2d(lum, 36)

    detail_fine = lum - blur_fine          # fine yarn, stitch threads, sharp edges
    detail_mid = blur_fine - blur_mid      # pocket edges, yoke lap, seam grooves, folds
    detail_wide = blur_mid - blur_wide     # broad wash & honeycomb contours

    # Golden-ochre topstitch detector (warm threads on indigo denim)
    warmth = np.clip((rgb[:, :, 0] - rgb[:, :, 2]) - 0.06, 0.0, 1.0)
    # Exclude the solid orange leather patch from the thread detector
    in_patch = (
        (u >= 0.156) & (u <= 0.203) & (v >= 0.0005) & (v <= 0.0445)
    )
    stitch_raw = np.clip(warmth * 3.8, 0.0, 1.0) * (~in_patch)
    stitch_sharp = stitch_raw * np.clip((detail_fine + detail_mid) * 8.0 + 0.35, 0.0, 1.0)

    # ---- 1. Build physical 3D height field H (in mm) ----
    # Photo-registered structural relief (pockets, yoke, seams, creases)
    # Stronger on back where details need crisp 3D definition
    photo_gain = 0.85 + 0.45 * back_mask
    H = (detail_mid * 3.2 + detail_fine * 1.45) * photo_gain
    H += stitch_sharp * 0.38

    # 3x1 right-hand diagonal denim twill + subtle vertical warp slub
    # Physical scale: half-width (~320mm), height (635mm). ~1.2mm twill pitch at desktop visibility.
    twill_phase = (t * 280.0 - v * 390.0) * (2.0 * np.pi)
    twill = 0.55 * np.sin(twill_phase) + 0.20 * np.sin(twill_phase * 2.0 + 0.6)
    slub = np.sin(t * 2.0 * np.pi * 173.0 + 0.7 * np.sin(v * 26.0)) * np.cos(v * 34.0 + t * 91.0)
    twill_amp = (0.085 + 0.035 * back_mask) * (~in_patch)
    H += twill * twill_amp + slub * 0.035 * (~in_patch)

    # Center-back flat-felled riser seam (t ~ 0.494, v in 0..0.24)
    cb_dist = (t - 0.494) * 320.0  # mm across seam
    cb_mask = (1.0 - smoothstep(0.205, 0.245, v)).astype(np.float32)
    cb_groove = -0.52 * np.exp(-((cb_dist) / 1.1) ** 2)
    cb_lap = 0.28 * np.tanh(cb_dist / 1.8) * np.exp(-((cb_dist) / 8.0) ** 2)
    cb_rope = 0.14 * np.sin(v * 635.0 / 4.2 * 2.0 * np.pi + cb_dist * 0.45) * np.exp(-((cb_dist) / 4.0) ** 2)
    H += (cb_groove + cb_lap + cb_rope) * cb_mask

    # Outseam (t = 0.25) and Inseam (t = 0.75, below crotch) felled seam & roping
    out_dist = (t - 0.25) * 320.0
    out_groove = -0.32 * np.exp(-((out_dist) / 1.2) ** 2)
    out_rope = 0.13 * np.sin(v * 635.0 / 5.5 * 2.0 * np.pi - out_dist * 0.5) * np.exp(-((out_dist) / 4.5) ** 2)
    H += (out_groove + out_rope) * smoothstep(0.03, 0.06, v)

    in_dist = (t - 0.75) * 320.0
    in_mask = smoothstep(0.215, 0.255, v)
    in_groove = -0.32 * np.exp(-((in_dist) / 1.2) ** 2)
    in_rope = 0.13 * np.sin(v * 635.0 / 5.5 * 2.0 * np.pi + in_dist * 0.5) * np.exp(-((in_dist) / 4.5) ** 2)
    H += (in_groove + in_rope) * in_mask

    # Hem cuff chain-stitch roping (bottom 15mm of leg, v in 0.975..1.0)
    hem_mask = smoothstep(0.972, 0.986, v)
    hem_ridge = 0.26 * np.sin((t * 320.0 / 6.5 + v * 635.0 / 4.0) * 2.0 * np.pi)
    hem_groove = -0.35 * np.exp(-(((v - 0.984) * 635.0) / 1.0) ** 2)
    H += (hem_ridge + hem_groove) * hem_mask

    # Back-of-knee subtle anatomical honeycomb creases (standing/non-seated)
    if not is_seated:
        knee_y = (pat_h - 405.0) / 34.0
        knee_x = (t - 0.50) / 0.14
        knee_env = np.exp(-(knee_y * knee_y + knee_x * knee_x))
        # Gently arched compression ridges behind the knee
        arch = pat_h - 405.0 + 10.0 * (knee_x * knee_x)
        honeycomb = np.sin(arch / 14.5 * 2.0 * np.pi) * knee_env
        H += 0.24 * honeycomb

    # Leather patch 3D slab + bevel + perimeter saddle stitch + pebble grain
    px0, px1 = 0.1582, 0.2007
    py0, py1 = 0.0012, 0.0430
    dx_edge = np.minimum(u - px0, px1 - u) * 320.0 * 2.0  # mm from left/right edge
    dy_edge = np.minimum(v - py0, py1 - v) * 635.0        # mm from top/bottom edge
    d_in = np.minimum(dx_edge, dy_edge)
    patch_slab = smoothstep(-0.4, 1.4, d_in)
    # Perimeter stitch channel 2.6mm inside the patch edge
    p_stitch_d = np.abs(d_in - 2.6)
    p_stitch_groove = -0.22 * np.exp(-((p_stitch_d) / 0.45) ** 2) * (d_in > 0.5)
    # Leather pebble grain
    pebble = 0.045 * np.sin(u * 4200.0) * np.cos(v * 4200.0) + 0.03 * np.sin((u + v) * 6100.0)
    H = np.where(d_in > -1.0, H * (1.0 - 0.85 * patch_slab) + 0.65 * patch_slab + p_stitch_groove + pebble * patch_slab, H)

    # ---- 2. Enhance Diffuse Clarity & Micro-Contrast (focused on the back) ----
    out = rgb.copy()
    # Gentle tonal lift on the darker back panels so back details read clearly like the front
    back_lift = 1.0 + 0.065 * back_mask * (1.0 - lum * 0.5)
    out *= back_lift[:, :, None]

    # Multi-scale luminance unsharp mask (stronger on back, subtle on front)
    # Adds crispness to pockets, yoke, seams, twill, and back leg fading without haloing
    sharp_fine = 0.34 + 0.58 * back_mask
    sharp_mid = 0.16 + 0.46 * back_mask
    sharp_wide = 0.04 + 0.14 * back_mask
    delta_l = detail_fine * sharp_fine + detail_mid * sharp_mid + detail_wide * sharp_wide
    # Softly clamp extreme highlights/shadows to prevent clipping or crunchy noise
    delta_l = np.tanh(delta_l * 3.2) / 3.2

    # Apply luminance delta proportionally to preserve authentic washed-indigo hue
    safe_lum = np.maximum(lum, 0.04)
    scale_l = np.clip((safe_lum + delta_l) / safe_lum, 0.68, 1.38)
    out *= scale_l[:, :, None]

    # Subtle micro-AO in center-back, outseam, inseam, and hem grooves + crisp ochre stitch pop
    seam_ao = np.clip(cb_groove * cb_mask + out_groove * smoothstep(0.03, 0.06, v) + in_groove * in_mask + hem_groove * hem_mask, -0.6, 0.0)
    out *= (1.0 + 0.24 * seam_ao)[:, :, None]

    # Crisp golden-ochre stitch clarity on the back (pockets, yoke, waistband)
    stitch_boost = stitch_sharp * (0.12 + 0.18 * back_mask)
    out[:, :, 0] += stitch_boost * 0.26
    out[:, :, 1] += stitch_boost * 0.17
    out[:, :, 2] -= stitch_boost * 0.05

    # Subtle back-of-knee honeycomb wash highlight/shadow so back legs have natural 3D depth
    if not is_seated:
        out *= (1.0 + 0.045 * honeycomb)[:, :, None]

    # Leather patch: crisp dark perimeter saddle-stitching & warm leather grain
    if not is_seated:
        # Dashed stitch along the perimeter at d_in ~ 2.6mm
        perim_dash = 0.5 + 0.5 * np.cos((u * 640.0 + v * 635.0) * 2.0 * np.pi / 2.8)
        p_stitch_vis = np.exp(-((p_stitch_d) / 0.42) ** 2) * (d_in > 0.6)
        p_edge_shade = np.exp(-((d_in - 0.1) / 0.7) ** 2) * (d_in > -0.8)
        patch_grain = 1.0 + 0.05 * np.sin(u * 3800.0) * np.cos(v * 3800.0)
        in_p = (d_in > 0.0).astype(np.float32)
        out *= (1.0 - 0.22 * p_edge_shade - 0.24 * p_stitch_vis * (0.4 + 0.6 * perim_dash))[:, :, None]
        out = out * (1.0 - in_p[:, :, None]) + (out * patch_grain[:, :, None]) * in_p[:, :, None]

    out = np.clip(out, 0.0, 1.0).astype(np.float32)
    return out, H.astype(np.float32)


def height_to_normal(H: np.ndarray, out_size: int = 2048) -> np.ndarray:
    """Convert 4096x4096 height map (mm) to crisp OpenGL tangent-space normal map."""
    h, w = H.shape
    # Downsample cleanly via 2x2 area average if out_size == h // 2
    if out_size == h // 2:
        Hs = H.reshape(out_size, 2, out_size, 2).mean(axis=(1, 3))
    else:
        Hs = H
    # Physical pixel spacing in mm:
    # Full width = 2 legs -> ~640mm across w pixels; full height = 635mm across h pixels.
    dx_mm = 640.0 / Hs.shape[1]
    dy_mm = 635.0 / Hs.shape[0]

    # Central differences
    dH_du = (np.roll(Hs, -1, axis=1) - np.roll(Hs, 1, axis=1)) / (2.0 * dx_mm)
    dH_dv = (np.roll(Hs, -1, axis=0) - np.roll(Hs, 1, axis=0)) / (2.0 * dy_mm)

    # Tangent space: +X = +u (right), +Y = -v (up, since row=0 is top v=0 -> OpenGL +Y up)
    strength = 1.35
    nx = -dH_du * strength
    ny = +dH_dv * strength
    nz = np.ones_like(nx)
    inv_len = 1.0 / np.sqrt(nx * nx + ny * ny + nz * nz)
    nx *= inv_len
    ny *= inv_len
    nz *= inv_len

    normal = np.stack([nx * 0.5 + 0.5, ny * 0.5 + 0.5, nz * 0.5 + 0.5], axis=-1)
    return np.clip(normal, 0.0, 1.0).astype(np.float32)


def update_blend_project(denim_path: Path, normal_path: Path):
    """Wire denim-normal.png and refreshed denim.jpg into Build/Otoha-clothes.blend."""
    if not BLEND.exists():
        print(f"Skipping .blend update ({BLEND} not found)")
        return
    bpy.ops.wm.open_mainfile(filepath=str(BLEND.resolve()))
    # Reload or replace Washed denim image
    if "Washed denim" in bpy.data.images:
        img = bpy.data.images["Washed denim"]
        img.filepath = str(denim_path.resolve())
        img.reload()
        img.pack()
    # Load and pack Denim normal map
    if "Denim normal" in bpy.data.images:
        bpy.data.images.remove(bpy.data.images["Denim normal"])
    nimg = bpy.data.images.load(str(normal_path.resolve()))
    nimg.name = "Denim normal"
    nimg.colorspace_settings.name = "Non-Color"
    nimg.pack()

    for mat_name in ("denim", "loops"):
        mat = bpy.data.materials.get(mat_name)
        if not mat or not mat.use_nodes:
            continue
        tree = mat.node_tree
        bsdf = tree.nodes.get("Principled BSDF")
        if not bsdf:
            continue
        # Remove old normal map nodes if re-running
        for node in list(tree.nodes):
            if node.name in ("DenimNormalTex", "DenimNormalMap"):
                tree.nodes.remove(node)
        ntex = tree.nodes.new("ShaderNodeTexImage")
        ntex.name = "DenimNormalTex"
        ntex.image = nimg
        ntex.location = (-680, -140)
        nmap = tree.nodes.new("ShaderNodeNormalMap")
        nmap.name = "DenimNormalMap"
        nmap.inputs["Strength"].default_value = 0.90
        nmap.location = (-340, -140)
        tree.links.new(ntex.outputs["Color"], nmap.inputs["Color"])
        tree.links.new(nmap.outputs["Normal"], bsdf.inputs["Normal"])

    bpy.ops.wm.save_as_mainfile(filepath=str(BLEND.resolve()), compress=True)
    print(f"Updated {BLEND} with packed Denim normal map & enhanced Washed denim")


def main():
    BACKUP.mkdir(parents=True, exist_ok=True)
    denim_src = BACKUP / "denim.jpg"
    seat_src = BACKUP / "denim-seat.jpg"
    # Always read from the clean pre-enhancement backup so re-running is idempotent!
    if not denim_src.exists():
        shutil.copy2(CLOTHING / "denim.jpg", denim_src)
    if not seat_src.exists():
        shutil.copy2(CLOTHING / "denim-seat.jpg", seat_src)

    bpy.ops.wm.read_factory_settings(use_empty=True)

    print("Processing denim.jpg...")
    rgb = load_rgb(denim_src)
    enhanced, H = enhance_and_build_height(rgb, is_seated=False)
    save_image(enhanced, CLOTHING / "denim.jpg", fmt="JPEG", quality=94)

    print("Baking 2048x2048 tangent-space denim-normal.png...")
    normal = height_to_normal(H, out_size=2048)
    save_image(normal, CLOTHING / "denim-normal.png", fmt="PNG", non_color=True)

    print("Processing denim-seat.jpg...")
    seat_rgb = load_rgb(seat_src)
    seat_enhanced, _ = enhance_and_build_height(seat_rgb, is_seated=True)
    save_image(seat_enhanced, CLOTHING / "denim-seat.jpg", fmt="JPEG", quality=94)

    update_blend_project(CLOTHING / "denim.jpg", CLOTHING / "denim-normal.png")
    print("Done!")


if __name__ == "__main__":
    main()
