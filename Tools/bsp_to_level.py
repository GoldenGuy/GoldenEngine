#!/usr/bin/env python3
"""Convert a static Source BSP (VBSP v19/v20) into a GoldenEngine level config.

The output is a KAG ConfigFile containing:
  mesh_tri_count / mesh_triN   static world triangles with UVs and vertex colours
  box_count / boxN_min/max     axis-aligned brush collision boxes
  hull_count / hullN_*         convex collision hulls for slopes/rotated brushes
  spawn_count / spawnN_pos     info_player_start entities
  lightmap_file                path to the generated lightmap atlas (if any)

The baked style-0 lightmaps are decoded from the BSP lighting lump and packed
into <map>_lightmap.png next to the level config. Its UVs become the mesh UVs
and the vertex colours carry the unshaded material base colours; the `unlit`
shader multiplies both. Only static world geometry is converted. Dynamic
brushes, entities, props, displacements, VTF materials and Source entity I/O
are intentionally not handled.
"""

from __future__ import annotations

import argparse
import math
import re
import statistics
import struct
import zlib
from pathlib import Path


LUMP_ENTITIES = 0
LUMP_PLANES = 1
LUMP_TEXDATA = 2
LUMP_VERTICES = 3
LUMP_TEXINFO = 6
LUMP_FACES = 7
LUMP_LIGHTING = 8
LUMP_EDGES = 12
LUMP_SURFEDGES = 13
LUMP_MODELS = 14
LUMP_BRUSHES = 18
LUMP_BRUSHSIDES = 19
LUMP_TEXDATA_STRING_DATA = 43
LUMP_TEXDATA_STRING_TABLE = 44


class Bsp:
    def __init__(self, data: bytes):
        if data[:4] != b"VBSP":
            raise ValueError("not a VBSP file")
        self.version = struct.unpack_from("<i", data, 4)[0]
        if self.version not in (19, 20):
            raise ValueError(f"unsupported VBSP version {self.version}")
        self.data = data
        self.lumps = [
            struct.unpack_from("<ii", data, 8 + 16 * i) for i in range(64)
        ]

    def lump(self, index: int) -> bytes:
        offset, length = self.lumps[index]
        return self.data[offset:offset + length]

    def faces(self):
        lump = self.lump(LUMP_FACES)
        result = []
        for i in range(0, len(lump), 56):
            planenum, side, on_node, firstedge, numedges, texinfo, dispinfo = (
                struct.unpack_from("<HBBiHhh", lump, i)
            )
            styles = struct.unpack_from("<4B", lump, i + 16)
            lightofs = struct.unpack_from("<i", lump, i + 20)[0]
            lm_mins = struct.unpack_from("<2i", lump, i + 28)
            lm_size = struct.unpack_from("<2i", lump, i + 36)
            result.append({
                "planenum": planenum,
                "side": side,
                "firstedge": firstedge,
                "numedges": numedges,
                "texinfo": texinfo,
                "dispinfo": dispinfo,
                "styles": styles,
                "lightofs": lightofs,
                "lm_mins": lm_mins,
                "lm_size": lm_size,
            })
        return result

    def planes(self):
        lump = self.lump(LUMP_PLANES)
        return [struct.unpack_from("<4fi", lump, i) for i in range(0, len(lump), 20)]

    def vertices(self):
        lump = self.lump(LUMP_VERTICES)
        return [struct.unpack_from("<3f", lump, i) for i in range(0, len(lump), 12)]

    def edges(self):
        lump = self.lump(LUMP_EDGES)
        return [struct.unpack_from("<2H", lump, i) for i in range(0, len(lump), 4)]

    def surfedges(self):
        lump = self.lump(LUMP_SURFEDGES)
        return [struct.unpack_from("<i", lump, i)[0] for i in range(0, len(lump), 4)]

    def texinfos(self):
        lump = self.lump(LUMP_TEXINFO)
        result = []
        for i in range(0, len(lump), 72):
            vecs = struct.unpack_from("<8f", lump, i)
            lightmap_vecs = struct.unpack_from("<8f", lump, i + 32)
            flags, texdata = struct.unpack_from("<ii", lump, i + 64)
            result.append({"vecs": vecs, "lightmap_vecs": lightmap_vecs,
                           "flags": flags, "texdata": texdata})
        return result

    def texdatas(self):
        lump = self.lump(LUMP_TEXDATA)
        result = []
        for i in range(0, len(lump), 32):
            name_id, width, height = struct.unpack_from("<iii", lump, i + 12)
            result.append({"name_id": name_id, "width": width, "height": height})
        return result

    def texture_names(self):
        table = self.lump(LUMP_TEXDATA_STRING_TABLE)
        strings = self.lump(LUMP_TEXDATA_STRING_DATA)
        names = []
        for i in range(0, len(table), 4):
            offset = struct.unpack_from("<i", table, i)[0]
            if offset < 0 or offset >= len(strings):
                names.append("")
                continue
            end = strings.find(b"\0", offset)
            if end < 0:
                end = len(strings)
            names.append(strings[offset:end].decode("ascii", "replace"))
        return names

    def models(self):
        lump = self.lump(LUMP_MODELS)
        result = []
        for i in range(0, len(lump), 48):
            mins = struct.unpack_from("<3f", lump, i)
            maxs = struct.unpack_from("<3f", lump, i + 12)
            firstface, numfaces = struct.unpack_from("<ii", lump, i + 40)
            result.append({"mins": mins, "maxs": maxs, "firstface": firstface,
                           "numfaces": numfaces})
        return result

    def brushes(self):
        lump = self.lump(LUMP_BRUSHES)
        return [struct.unpack_from("<iii", lump, i) for i in range(0, len(lump), 12)]

    def brushsides(self):
        lump = self.lump(LUMP_BRUSHSIDES)
        result = []
        for i in range(0, len(lump), 8):
            planenum, texinfo, dispinfo, bevel, thin = struct.unpack_from(
                "<HhhBB", lump, i
            )
            result.append({"planenum": planenum, "texinfo": texinfo,
                           "bevel": bevel})
        return result

    def entities_text(self):
        return self.lump(LUMP_ENTITIES).decode("ascii", "replace")


def face_vertices(face, bsp, verts, edges, surfedges):
    result = []
    for i in range(face["numedges"]):
        surf = surfedges[face["firstedge"] + i]
        edge = edges[abs(surf)]
        vi = edge[0] if surf >= 0 else edge[1]
        result.append(verts[vi])
    return result


def face_uvs(face, bsp, texinfos, texdatas, names, positions):
    info = texinfos[face["texinfo"]]
    td = texdatas[info["texdata"]]
    name = names[td["name_id"]] if 0 <= td["name_id"] < len(names) else ""
    uvec = info["vecs"][0:4]
    vvec = info["vecs"][4:8]
    w = max(1, td["width"])
    h = max(1, td["height"])
    uvs = []
    for p in positions:
        u = (p[0] * uvec[0] + p[1] * uvec[1] + p[2] * uvec[2] + uvec[3]) / w
        v = (p[0] * vvec[0] + p[1] * vvec[1] + p[2] * vvec[2] + vvec[3]) / h
        uvs.append((u, v))
    return name, uvs


def extract_lightmap(face, texinfos, lighting):
    """Return the base (style 0) lightmap as RGB bytes, or None."""
    if face["styles"][0] != 0 or face["lightofs"] < 0:
        return None
    w = face["lm_size"][0] + 1
    h = face["lm_size"][1] + 1
    if w <= 0 or h <= 0 or w > 2048 or h > 2048:
        return None
    start = face["lightofs"]
    if start + w * h * 4 > len(lighting):
        return None

    rgb = bytearray(w * h * 3)
    for i in range(w * h):
        r, g, b, exponent = lighting[start + i * 4:start + i * 4 + 4]
        if exponent > 127:
            exponent -= 256
        scale = 2.0 ** exponent
        for channel, value in enumerate((r, g, b)):
            linear = min(1.0, (value / 255.0) * scale)
            # Linear radiance with a little ambient so pure-black luxels do not
            # turn normal building walls into black holes in the LDR renderer.
            value_out = min(1.0, 0.03 + linear * 1.25)
            rgb[i * 3 + channel] = max(0, min(255, int(round(value_out * 255.0))))
    return {"width": w, "height": h, "rgb": bytes(rgb)}


def lightmap_uvs(face, texinfo, positions):
    lm = texinfo["lightmap_vecs"]
    w = face["lm_size"][0] + 1
    h = face["lm_size"][1] + 1
    mins = face["lm_mins"]
    result = []
    for p in positions:
        s = p[0] * lm[0] + p[1] * lm[1] + p[2] * lm[2] + lm[3]
        t = p[0] * lm[4] + p[1] * lm[5] + p[2] * lm[6] + lm[7]
        u = (s - mins[0] + 0.5) / w
        v = (t - mins[1] + 0.5) / h
        result.append((u, v))
    return result


def next_power_of_two(value):
    result = 1
    while result < value:
        result *= 2
    return result


def pack_lightmaps(faces, atlas_width=2048):
    """Pack each static face's lightmap into one atlas. Returns None if none."""
    entries = [f for f in faces if f.get("lightmap") is not None]
    if not entries:
        return None

    # Lightmaps are sampled with bilinear filtering, so every tile needs a
    # gutter filled with duplicated edge texels. Without it, filtering at a
    # tile edge pulls in empty atlas pixels or neighboring faces (black seams).
    pad = 4
    gap = 2
    white_size = 8
    tile_sizes = []
    for face in entries:
        lm = face["lightmap"]
        tile_sizes.append((lm["width"] + pad * 2, lm["height"] + pad * 2))
    widest = max(tw for tw, th in tile_sizes)
    atlas_width = next_power_of_two(max(atlas_width, white_size + widest + gap + pad * 2))

    # Reserve a white block in the top-left for faces without baked light.
    x = white_size + gap
    y = 0
    row_height = 0
    ordered = sorted(entries, key=lambda f: -f["lightmap"]["height"])
    for face in ordered:
        lm = face["lightmap"]
        tile_w = lm["width"] + pad * 2
        tile_h = lm["height"] + pad * 2
        if x + tile_w > atlas_width:
            x = white_size + gap
            y += row_height + gap
            row_height = 0
        face["atlas_rect"] = (x, y)
        face["atlas_pad"] = pad
        x += tile_w + gap
        row_height = max(row_height, tile_h)

    atlas_height = next_power_of_two(max(16, y + row_height + gap))
    # Empty atlas space is white rather than black: stray samples at the
    # outermost mip levels should not produce dark lines either.
    atlas = bytearray(b"\xff" * (atlas_width * atlas_height * 3))
    for face in entries:
        lm = face["lightmap"]
        rect_x, rect_y = face["atlas_rect"]
        w = lm["width"]
        h = lm["height"]
        tile_w = w + pad * 2
        tile_h = h + pad * 2
        src = lm["rgb"]
        for ty in range(tile_h):
            sy = min(max(ty - pad, 0), h - 1)
            for tx in range(tile_w):
                sx = min(max(tx - pad, 0), w - 1)
                s = (sy * w + sx) * 3
                d = ((rect_y + ty) * atlas_width + rect_x + tx) * 3
                atlas[d:d + 3] = src[s:s + 3]
    return {
        "width": atlas_width,
        "height": atlas_height,
        "rgb": bytes(atlas),
        "pad": pad,
        "white_uv": ((white_size * 0.5) / atlas_width,
                     (white_size * 0.5) / atlas_height),
    }


def _unit_plane(face, planes):
    """Oriented (normal, distance) of a face's plane: dot(normal, p) = d."""
    plane = planes[face["planenum"]]
    nx, ny, nz, d = plane[0], plane[1], plane[2], plane[3]
    if face["side"]:
        nx, ny, nz, d = -nx, -ny, -nz, -d
    length = math.sqrt(nx * nx + ny * ny + nz * nz)
    if length < 1e-6:
        return None
    return nx / length, ny / length, nz / length, d / length


def _plane_key(face, planes):
    plane = _unit_plane(face, planes)
    if plane is None:
        return None
    return (round(plane[0], 2), round(plane[1], 2),
            round(plane[2], 2), round(plane[3], 1))


def _lightmap_sample(rgb, w, h, u, v):
    x = min(max(u * w - 0.5, 0.0), w - 1.0)
    y = min(max(v * h - 0.5, 0.0), h - 1.0)
    x0 = int(math.floor(x))
    y0 = int(math.floor(y))
    x1 = min(x0 + 1, w - 1)
    y1 = min(y0 + 1, h - 1)
    fx = x - x0
    fy = y - y0
    result = [0.0, 0.0, 0.0]
    for c in range(3):
        a = rgb[(y0 * w + x0) * 3 + c]
        b = rgb[(y0 * w + x1) * 3 + c]
        cc = rgb[(y1 * w + x0) * 3 + c]
        d = rgb[(y1 * w + x1) * 3 + c]
        top = a + (b - a) * fx
        bottom = cc + (d - cc) * fx
        result[c] = top + (bottom - top) * fy
    return result


def _texel_coords(face, p):
    """Lightmap texel coordinates of a world point (texel centres are integers)."""
    lm = face["lightmap_vecs"]
    mins = face["lm_mins"]
    x = p[0] * lm[0] + p[1] * lm[1] + p[2] * lm[2] + lm[3] - mins[0]
    y = p[0] * lm[4] + p[1] * lm[5] + p[2] * lm[6] + lm[7] - mins[1]
    return x, y


def _bilinear_texel(rgb, w, h, x, y):
    """Bilinear sample at texel coordinates, clamped to the lightmap rectangle."""
    if x < 0.0:
        x = 0.0
    elif x > w - 1.0:
        x = w - 1.0
    if y < 0.0:
        y = 0.0
    elif y > h - 1.0:
        y = h - 1.0
    x0 = int(math.floor(x))
    y0 = int(math.floor(y))
    x1 = x0 + 1 if x0 + 1 < w else x0
    y1 = y0 + 1 if y0 + 1 < h else y0
    fx = x - x0
    fy = y - y0
    row0 = y0 * w * 3
    row1 = y1 * w * 3
    i00 = row0 + x0 * 3
    i10 = row0 + x1 * 3
    i01 = row1 + x0 * 3
    i11 = row1 + x1 * 3
    out = [0.0, 0.0, 0.0]
    for c in range(3):
        a = rgb[i00 + c]
        b = rgb[i10 + c]
        cc = rgb[i01 + c]
        d = rgb[i11 + c]
        top = a + (b - a) * fx
        bottom = cc + (d - cc) * fx
        out[c] = top + (bottom - top) * fy
    return out


def _accumulate_bilinear_target(acc, w, h, x, y, r, g, b):
    """Accumulate a target color into every texel used by a bilinear sample.

    A seam is the difference between the two faces' bilinear samples at the
    shared boundary, so both texels on each side of the boundary (the
    bilinear footprint) need the averaged color, weighted by how much they
    contribute to that boundary sample.
    """
    x0 = int(math.floor(x))
    y0 = int(math.floor(y))
    x1 = x0 + 1 if x0 + 1 < w else x0
    y1 = y0 + 1 if y0 + 1 < h else y0
    fx = x - x0
    fy = y - y0
    weights = (
        (y0 * w + x0, (1.0 - fx) * (1.0 - fy)),
        (y0 * w + x1, fx * (1.0 - fy)),
        (y1 * w + x0, (1.0 - fx) * fy),
        (y1 * w + x1, fx * fy),
    )
    for texel, weight in weights:
        if weight <= 1e-9:
            continue
        slot = acc.get(texel)
        if slot is None:
            acc[texel] = [r * weight, g * weight, b * weight, weight]
        else:
            slot[0] += r * weight
            slot[1] += g * weight
            slot[2] += b * weight
            slot[3] += weight


def _coplanar_face_groups(faces, planes, plane_tol=0.5):
    """Group lightmapped faces by outward normal and supporting plane.

    Faces from one BSP plane share an exact normal; the plane distance is
    clustered with a small tolerance because separate BSP planes can still
    describe the same surface (e.g. slightly different pipe faces).
    """
    buckets = {}
    for index, face in enumerate(faces):
        if face.get("lightmap") is None:
            continue
        plane = _unit_plane(face, planes)
        if plane is None:
            continue
        key = (round(plane[0], 2), round(plane[1], 2), round(plane[2], 2))
        buckets.setdefault(key, []).append((plane[3], index))
    groups = []
    for items in buckets.values():
        items.sort()
        group = []
        previous_d = None
        for d, index in items:
            if previous_d is not None and d - previous_d > plane_tol:
                groups.append(group)
                group = []
            group.append(index)
            previous_d = d
        if group:
            groups.append(group)
    return groups


def _face_edge_data(face):
    """Boundary edges: start, end, unit direction, length and AABB."""
    ps = face["positions"]
    n = len(ps)
    result = []
    for i in range(n):
        a = ps[i]
        b = ps[(i + 1) % n]
        dx = b[0] - a[0]
        dy = b[1] - a[1]
        dz = b[2] - a[2]
        length = math.sqrt(dx * dx + dy * dy + dz * dz)
        if length < 1e-6:
            continue
        result.append((
            a, b, dx / length, dy / length, dz / length, length,
            min(a[0], b[0]), min(a[1], b[1]), min(a[2], b[2]),
            max(a[0], b[0]), max(a[1], b[1]), max(a[2], b[2]),
        ))
    return result


def _shared_edge_segments(faces, planes, plane_tol=0.5, pos_tol=0.05,
                          min_length=0.01):
    """Find boundary segments shared by coplanar, edge-adjacent faces.

    Edges are matched against all coplanar neighbors whose AABB overlaps, not
    only against identical vertex pairs, so a vertex of one face sitting in
    the middle of another face's edge (a T-junction) is handled: the overlap
    of the two collinear edge intervals is returned. Edges must run in
    opposite winding directions, which rejects overlapping duplicate faces.
    Returns a list of (face_a, face_b, p0, p1) tuples in source world units.
    """
    bounds = {}
    edges = {}
    normals = {}
    for index, face in enumerate(faces):
        if face.get("lightmap") is None:
            continue
        xs = [p[0] for p in face["positions"]]
        ys = [p[1] for p in face["positions"]]
        zs = [p[2] for p in face["positions"]]
        bounds[index] = (min(xs), min(ys), min(zs),
                         max(xs), max(ys), max(zs))
        edges[index] = _face_edge_data(face)
        normals[index] = _unit_plane(face, planes)

    bh = pos_tol
    bh2 = bh * bh
    segments = []
    for group in _coplanar_face_groups(faces, planes, plane_tol):
        if len(group) < 2:
            continue
        # Sweep along X so only faces with overlapping AABBs are compared.
        order = sorted(group, key=lambda i: bounds[i][0])
        for ai in range(len(order)):
            ia = order[ai]
            ba = bounds[ia]
            na = normals[ia]
            if na is None:
                continue
            ea_list = edges[ia]
            for bi in range(ai + 1, len(order)):
                ib = order[bi]
                bb = bounds[ib]
                if bb[0] > ba[3] + bh:
                    break
                if bb[1] > ba[4] + bh or bb[4] < ba[1] - bh:
                    continue
                if bb[2] > ba[5] + bh or bb[5] < ba[2] - bh:
                    continue
                nb = normals[ib]
                if nb is None:
                    continue
                if na[0] * nb[0] + na[1] * nb[1] + na[2] * nb[2] < 0.9999:
                    continue
                if abs(na[3] - nb[3]) > plane_tol:
                    continue
                eb_list = edges[ib]
                for ea in ea_list:
                    ax, ay, az = ea[2], ea[3], ea[4]
                    alen = ea[5]
                    for eb in eb_list:
                        # Cheap per-edge AABB rejection before collinearity.
                        if ea[6] > eb[9] + bh or eb[6] > ea[9] + bh:
                            continue
                        if ea[7] > eb[10] + bh or eb[7] > ea[10] + bh:
                            continue
                        if ea[8] > eb[11] + bh or eb[8] > ea[11] + bh:
                            continue
                        # Adjacent faces wind their shared edge in opposite
                        # directions. Same-direction overlaps are duplicate
                        # coplanar faces and must not be blended.
                        if ax * eb[2] + ay * eb[3] + az * eb[4] > -0.9999:
                            continue
                        vx = eb[0][0] - ea[0][0]
                        vy = eb[0][1] - ea[0][1]
                        vz = eb[0][2] - ea[0][2]
                        t0 = vx * ax + vy * ay + vz * az
                        px = vx - t0 * ax
                        py = vy - t0 * ay
                        pz = vz - t0 * az
                        if px * px + py * py + pz * pz > bh2:
                            continue
                        vx = eb[1][0] - ea[0][0]
                        vy = eb[1][1] - ea[0][1]
                        vz = eb[1][2] - ea[0][2]
                        t1 = vx * ax + vy * ay + vz * az
                        px = vx - t1 * ax
                        py = vy - t1 * ay
                        pz = vz - t1 * az
                        if px * px + py * py + pz * pz > bh2:
                            continue
                        lo = max(0.0, min(t0, t1))
                        hi = min(alen, max(t0, t1))
                        if hi - lo <= min_length:
                            continue
                        p0 = (ea[0][0] + ax * lo, ea[0][1] + ay * lo,
                              ea[0][2] + az * lo)
                        p1 = (ea[0][0] + ax * hi, ea[0][1] + ay * hi,
                              ea[0][2] + az * hi)
                        segments.append((ia, ib, p0, p1))
    return segments


def smooth_lightmap_seams(faces, planes, passes=8):
    """Blend per-face lightmaps along shared boundary segments.

    Baked Source lightmaps are per-face, so adjacent coplanar faces can
    disagree along their shared edge even though they form one continuous
    surface. Finding shared edges as collinear overlapping segments (rather
    than only rectangular lightmap borders) also covers polygon/triangle
    faces and T-junctions.

    For each shared segment the two faces' bilinear-filtered lightmaps are
    sampled at the same world points. The averaged color is written to the
    bilinear footprint of each sample in both faces (the texels on both
    sides of the boundary, weighted by bilinear weight): a boundary can sit
    between texel centers, and the renderer's bilinear filter reads both of
    those texels at the edge. Passes are Jacobi-style: all samples in a
    pass read the buffers from the start of that pass, so the correction
    spreads a little further inward with each pass.
    """
    if passes <= 0:
        return
    segments = _shared_edge_segments(faces, planes)
    if not segments:
        return

    # Precompute sample points once; geometry does not change between passes.
    sample_sets = []
    for ia, ib, p0, p1 in segments:
        fa = faces[ia]
        fb = faces[ib]
        wa = fa["lightmap"]["width"]
        ha = fa["lightmap"]["height"]
        wb = fb["lightmap"]["width"]
        hb = fb["lightmap"]["height"]
        xa0, ya0 = _texel_coords(fa, p0)
        xa1, ya1 = _texel_coords(fa, p1)
        xb0, yb0 = _texel_coords(fb, p0)
        xb1, yb1 = _texel_coords(fb, p1)
        span = max(abs(xa1 - xa0), abs(ya1 - ya0),
                   abs(xb1 - xb0), abs(yb1 - yb0))
        count = max(1, int(math.ceil(span / 0.5)))
        samples = []
        for k in range(count):
            t = (k + 0.5) / count
            xa = xa0 + (xa1 - xa0) * t
            ya = ya0 + (ya1 - ya0) * t
            xb = xb0 + (xb1 - xb0) * t
            yb = yb0 + (yb1 - yb0) * t
            xa = min(max(xa, 0.0), wa - 1.0)
            ya = min(max(ya, 0.0), ha - 1.0)
            xb = min(max(xb, 0.0), wb - 1.0)
            yb = min(max(yb, 0.0), hb - 1.0)
            samples.append((xa, ya, xb, yb))
        sample_sets.append((ia, ib, wa, ha, wb, hb, samples))

    current = {}
    for index, face in enumerate(faces):
        if face.get("lightmap") is not None:
            current[index] = bytearray(face["lightmap"]["rgb"])

    for pass_index in range(passes):
        # face index -> texel index -> [r, g, b, sample count]
        targets = {}
        for ia, ib, wa, ha, wb, hb, samples in sample_sets:
            rgb_a = current[ia]
            rgb_b = current[ib]
            acc_a = targets.get(ia)
            if acc_a is None:
                acc_a = {}
                targets[ia] = acc_a
            acc_b = targets.get(ib)
            if acc_b is None:
                acc_b = {}
                targets[ib] = acc_b
            for xa, ya, xb, yb in samples:
                va = _bilinear_texel(rgb_a, wa, ha, xa, ya)
                vb = _bilinear_texel(rgb_b, wb, hb, xb, yb)
                r = (va[0] + vb[0]) * 0.5
                g = (va[1] + vb[1]) * 0.5
                b = (va[2] + vb[2]) * 0.5
                _accumulate_bilinear_target(acc_a, wa, ha, xa, ya, r, g, b)
                _accumulate_bilinear_target(acc_b, wb, hb, xb, yb, r, g, b)
        updated = 0
        for face_index, texels in targets.items():
            rgb = current[face_index]
            for texel, slot in texels.items():
                inv = 1.0 / slot[3]
                base = texel * 3
                nr = max(0, min(255, int(round(slot[0] * inv))))
                ng = max(0, min(255, int(round(slot[1] * inv))))
                nb = max(0, min(255, int(round(slot[2] * inv))))
                if rgb[base] != nr or rgb[base + 1] != ng or rgb[base + 2] != nb:
                    updated += 1
                rgb[base] = nr
                rgb[base + 1] = ng
                rgb[base + 2] = nb
        print(f"seam smoothing pass {pass_index + 1}: {updated} texels changed")

    for index, face in enumerate(faces):
        if face.get("lightmap") is not None:
            face["lightmap"]["rgb"] = bytes(current[index])


def write_png(path, width, height, rgb):
    def chunk(kind, payload):
        return (struct.pack(">I", len(payload)) + kind + payload
                + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF))

    stride = width * 3
    raw = bytearray()
    for row in range(height):
        raw.append(0)
        raw.extend(rgb[row * stride:(row + 1) * stride])
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
           + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
           + chunk(b"IEND", b""))
    Path(path).write_bytes(png)


def is_skipped_texture(name: str) -> bool:
    lower = name.lower()
    if lower.startswith("tools/"):
        return True
    return any(key in lower for key in ("sky", "nodraw", "trigger"))


def median_centroid(centers):
    if not centers:
        return (0.0, 0.0, 0.0)
    return tuple(statistics.median(c[i] for c in centers) for i in range(3))


def transform_bounds(points):
    min_x = min(p[0] for p in points)
    max_x = max(p[0] for p in points)
    min_y = min(p[1] for p in points)
    max_y = max(p[1] for p in points)
    min_z = min(p[2] for p in points)
    max_z = max(p[2] for p in points)
    return (min_x, min_y, min_z), (max_x, max_y, max_z)


class Transform:
    def __init__(self, bounds, scale):
        lo, hi = bounds
        self.min_z = lo[2]
        self.cx = (lo[0] + hi[0]) * 0.5
        self.cy = (lo[1] + hi[1]) * 0.5
        self.scale = scale

    def apply(self, p):
        return (
            (p[0] - self.cx) * self.scale,
            (p[2] - self.min_z) * self.scale,
            (p[1] - self.cy) * self.scale,
        )


def brush_geometry(brush, bsp, planes, brushsides):
    firstside, numsides, contents = brush
    if not (contents & 1):
        return None
    sides = []
    for i in range(numsides):
        side = brushsides[firstside + i]
        if side["bevel"]:
            continue
        plane = planes[side["planenum"]]
        nx, ny, nz, d = plane[0], plane[1], plane[2], plane[3]
        length = math.sqrt(nx * nx + ny * ny + nz * nz)
        if length < 1e-6:
            continue
        sides.append((nx / length, ny / length, nz / length, d / length))
    if len(sides) < 4:
        return None

    points = []
    eps = 0.01
    for i in range(len(sides)):
        a = sides[i]
        for j in range(i + 1, len(sides)):
            b = sides[j]
            for k in range(j + 1, len(sides)):
                c = sides[k]
                # intersect three planes
                det = (
                    a[0] * (b[1] * c[2] - b[2] * c[1])
                    - a[1] * (b[0] * c[2] - b[2] * c[0])
                    + a[2] * (b[0] * c[1] - b[1] * c[0])
                )
                if abs(det) < 1e-6:
                    continue
                x = (
                    a[3] * (b[1] * c[2] - b[2] * c[1])
                    - a[1] * (b[3] * c[2] - b[2] * c[3])
                    + a[2] * (b[3] * c[1] - b[1] * c[3])
                ) / det
                y = (
                    a[0] * (b[3] * c[2] - b[2] * c[3])
                    - a[3] * (b[0] * c[2] - b[2] * c[0])
                    + a[2] * (b[0] * c[3] - b[3] * c[0])
                ) / det
                z = (
                    a[0] * (b[1] * c[3] - b[3] * c[1])
                    - a[1] * (b[0] * c[3] - b[3] * c[0])
                    + a[3] * (b[0] * c[1] - b[1] * c[0])
                ) / det
                p = (x, y, z)
                if all(
                    s[0] * x + s[1] * y + s[2] * z <= s[3] + eps
                    for s in sides
                ):
                    points.append(p)
    if not points:
        return None
    unique = []
    seen = set()
    for p in points:
        key = (round(p[0], 2), round(p[1], 2), round(p[2], 2))
        if key in seen:
            continue
        seen.add(key)
        unique.append(p)
    if len(unique) < 4:
        return None
    return unique, sides


def parse_entities(text):
    spawns = []
    for block in re.findall(r"\{(.*?)\}", text, flags=re.S):
        pairs = dict(re.findall(r'"([^"]+)"\s+"([^"]*)"', block))
        if pairs.get("classname") == "info_player_start":
            origin = pairs.get("origin", "").split()
            if len(origin) == 3:
                try:
                    spawns.append(tuple(float(v) for v in origin))
                except ValueError:
                    pass
    return spawns


def parse_entity_origin(text, classname: str):
    for block in re.findall(r"\{(.*?)\}", text, flags=re.S):
        pairs = dict(re.findall(r'"([^"]+)"\s+"([^"]*)"', block))
        if pairs.get("classname") != classname:
            continue
        origin = pairs.get("origin", "").split()
        if len(origin) == 3:
            try:
                return tuple(float(v) for v in origin)
            except ValueError:
                pass
    return None


def material_base_color(texture: str):
    lower = texture.lower()
    palette = [
        ("concrete", (0x95, 0x8f, 0x85)),
        ("plaster", (0x8d, 0x88, 0x7e)),
        ("grass", (0x6b, 0x7a, 0x4a)),
        ("dirt", (0x6b, 0x58, 0x3e)),
        ("sand", (0x9c, 0x8e, 0x6a)),
        ("brick", (0x82, 0x7d, 0x74)),
        ("tile", (0x72, 0x72, 0x72)),
        ("metal", (0x6f, 0x75, 0x7a)),
        ("wood", (0x6a, 0x4f, 0x36)),
        ("glass", (0x55, 0x6f, 0x78)),
        ("water", (0x44, 0x7b, 0xa9)),
        ("lights/white", (0x73, 0x6f, 0x67)),
        ("roof", (0x6f, 0x75, 0x7c)),
        ("black", (0x77, 0x8b, 0x8f)),
    ]
    for key, color in palette:
        if key in lower:
            return color
    # muted fallback derived from the material name
    h = sum((i + 1) * ord(c) for i, c in enumerate(lower))
    return (90 + h % 40, 90 + (h // 7) % 40, 90 + (h // 13) % 40)


def shade_color(texture: str, normal):
    r, g, b = material_base_color(texture)
    # Same simple two-sided directional lighting on every face.
    length = math.sqrt(0.35 * 0.35 + 0.50 * 0.50 + 0.82 * 0.82)
    light = (0.35 / length, 0.50 / length, 0.82 / length)
    dot = abs(normal[0] * light[0] + normal[1] * light[1] + normal[2] * light[2])
    factor = 0.55 + 0.45 * min(1.0, dot)
    return (
        max(0, min(255, int(round(r * factor)))),
        max(0, min(255, int(round(g * factor)))),
        max(0, min(255, int(round(b * factor)))),
    )


def convert(bsp_path, output_path, scale, smooth_passes=8):
    data = Path(bsp_path).read_bytes()
    map_name = Path(bsp_path).stem
    lightmap_name = f"{map_name}_lightmap.png"
    bsp = Bsp(data)
    planes = bsp.planes()
    verts = bsp.vertices()
    edges = bsp.edges()
    surfedges = bsp.surfedges()
    texinfos = bsp.texinfos()
    texdatas = bsp.texdatas()
    names = bsp.texture_names()
    models = bsp.models()
    faces = bsp.faces()
    lighting = bsp.lump(LUMP_LIGHTING)
    brushes = bsp.brushes()
    brushsides = bsp.brushsides()

    world = models[0]
    face_list = faces[world["firstface"]:world["firstface"] + world["numfaces"]]

    raw_faces = []
    entities_text = bsp.entities_text()
    sky_camera = parse_entity_origin(entities_text, "sky_camera")
    for face in face_list:
        if face["numedges"] < 3 or face["numedges"] > 4096:
            continue
        positions = face_vertices(face, bsp, verts, edges, surfedges)
        name, uvs = face_uvs(face, bsp, texinfos, texdatas, names, positions)
        if is_skipped_texture(name):
            continue
        center = tuple(sum(p[i] for p in positions) / len(positions) for i in range(3))
        # 3D skybox geometry lives in a small cluster high above the sky_camera.
        # Do not use a global distance-from-median filter: a large map has
        # legitimate geometry far from its median centroid. Only skip the
        # sky_camera's upper cluster.
        if sky_camera is not None and center[2] > sky_camera[2] - 4096.0:
            continue
        lm = extract_lightmap(face, texinfos, lighting)
        info = texinfos[face["texinfo"]]
        raw_faces.append({
            "positions": positions,
            "uvs": uvs,
            "texture": name,
            "center": center,
            "planenum": face["planenum"],
            "side": face["side"],
            "numedges": face["numedges"],
            "lightmap": lm,
            "lightmap_uvs": lightmap_uvs(face, info,
                                         positions) if lm is not None else None,
            "lightmap_vecs": info["lightmap_vecs"],
            "lm_mins": face["lm_mins"],
        })

    static_faces = raw_faces

    all_points = [p for f in static_faces for p in f["positions"]]
    bounds = transform_bounds(all_points)
    xf = Transform(bounds, scale)

    smooth_lightmap_seams(static_faces, planes, smooth_passes)
    atlas = pack_lightmaps(static_faces)
    triangles = []
    for f in static_faces:
        normal = planes[f["planenum"]][0:3]
        pts = [xf.apply(p) for p in f["positions"]]
        lm = f["lightmap"]
        if atlas is not None and lm is not None:
            color = material_base_color(f["texture"])
            rect_x, rect_y = f["atlas_rect"]
            pad = f.get("atlas_pad", atlas.get("pad", 0))
            aw, ah = atlas["width"], atlas["height"]
            uvs = []
            for u, v in f["lightmap_uvs"]:
                u = max(0.5 / lm["width"],
                        min(1.0 - 0.5 / lm["width"], u))
                v = max(0.5 / lm["height"],
                        min(1.0 - 0.5 / lm["height"], v))
                uvs.append(((rect_x + pad + u * lm["width"]) / aw,
                            (rect_y + pad + v * lm["height"]) / ah))
        elif atlas is not None:
            color = shade_color(f["texture"], normal)
            uvs = [atlas["white_uv"]] * len(pts)
        else:
            color = shade_color(f["texture"], normal)
            uvs = f["uvs"]
        for i in range(1, len(pts) - 1):
            triangles.append((pts[0], pts[i], pts[i + 1],
                              uvs[0], uvs[i], uvs[i + 1], color))

    boxes = []
    hulls = []
    play_lo, play_hi = bounds
    for brush in brushes:
        geom = brush_geometry(brush, bsp, planes, brushsides)
        if geom is None:
            continue
        points, sides = geom
        lo, hi = transform_bounds(points)
        # Floor slabs under the level are represented by the implicit ground.
        if hi[2] <= play_lo[2]:
            continue
        if (hi[0] <= play_lo[0] or lo[0] >= play_hi[0] or
                hi[1] <= play_lo[1] or lo[1] >= play_hi[1]):
            continue
        if hi[2] > play_hi[2] + 100.0:
            continue
        hull_verts = [xf.apply(p) for p in points]
        axis_aligned = True
        for nx, ny, nz, d in sides:
            if max(abs(nx), abs(ny), abs(nz)) < 0.999 or (
                    abs(nx) > 0.001 and abs(ny) > 0.001 or
                    abs(nx) > 0.001 and abs(nz) > 0.001 or
                    abs(ny) > 0.001 and abs(nz) > 0.001):
                axis_aligned = False
                break
        if axis_aligned:
            tlo = (
                min(p[0] for p in hull_verts),
                min(p[1] for p in hull_verts),
                min(p[2] for p in hull_verts),
            )
            thi = (
                max(p[0] for p in hull_verts),
                max(p[1] for p in hull_verts),
                max(p[2] for p in hull_verts),
            )
            boxes.append((tlo, thi))
            continue
        hull_planes = []
        for nx, ny, nz, d in sides:
            tdx = nx
            tdy = nz
            tdz = ny
            tdd = scale * (d - nx * xf.cx - nz * xf.min_z - ny * xf.cy)
            length = math.sqrt(tdx * tdx + tdy * tdy + tdz * tdz)
            if length < 1e-6:
                continue
            hull_planes.append((tdx / length, tdy / length, tdz / length,
                                tdd / length))
        if len(hull_planes) >= 4:
            hulls.append((hull_verts, hull_planes))

    spawns = [xf.apply(p) for p in parse_entities(entities_text)]
    spawns = [(p[0], p[1] + 0.9, p[2]) for p in spawns]

    def fnum(v):
        return f"{v:.3f}"

    def fuv(v):
        # Atlas UVs need much more precision than world positions. One step
        # of the 3-decimal format is ~2 texels on a 2048-wide atlas, which
        # moves the bilinear sample by up to a texel per face and shows up
        # as a seam along face borders.
        return f"{v:.6f}"

    lines = [
        f"// Generated by Tools/bsp_to_level.py from {Path(bsp_path).name}",
        f"// scale={scale}, static_faces={len(static_faces)}, triangles={len(triangles)}",
        f"mesh_tri_count={len(triangles)}",
    ]
    if atlas is not None:
        lines.append(f"lightmap_file={lightmap_name}")
    for idx, (a, b, c, ua, ub, uc, color) in enumerate(triangles):
        parts = []
        for p, uv in ((a, ua), (b, ub), (c, uc)):
            parts.extend((fnum(p[0]), fnum(p[1]), fnum(p[2]),
                          fuv(uv[0]), fuv(uv[1])))
        parts.append("%02x%02x%02x" % color)
        lines.append(f"mesh_tri{idx}=" + ",".join(parts))
    lines.append(f"box_count={len(boxes)}")
    for idx, (lo, hi) in enumerate(boxes):
        lines.append(f"box{idx}_min=" + ",".join(fnum(v) for v in lo))
        lines.append(f"box{idx}_max=" + ",".join(fnum(v) for v in hi))
        lines.append(f"box{idx}_layer=1")
    lines.append(f"hull_count={len(hulls)}")
    for idx, (verts, hull_planes) in enumerate(hulls):
        vert_text = ";".join(
            ",".join(f"{v:.4f}" for v in p) for p in verts
        )
        plane_text = ";".join(
            ",".join(f"{v:.4f}" for v in plane) for plane in hull_planes
        )
        lines.append(f"hull{idx}_verts=" + vert_text)
        lines.append(f"hull{idx}_planes=" + plane_text)
        lines.append(f"hull{idx}_layer=1")
    lines.append(f"spawn_count={len(spawns)}")
    for idx, p in enumerate(spawns):
        lines.append(f"spawn{idx}_pos=" + ",".join(fnum(v) for v in p))

    Path(output_path).write_text("\n".join(lines) + "\n", encoding="utf-8")
    if atlas is not None:
        write_png(Path(output_path).parent / lightmap_name,
                  atlas["width"], atlas["height"], atlas["rgb"])
    print(
        f"wrote {output_path}: faces={len(static_faces)} triangles={len(triangles)} "
        f"boxes={len(boxes)} hulls={len(hulls)} spawns={len(spawns)} "
        f"lightmap={'%dx%d' % (atlas['width'], atlas['height']) if atlas else 'none'}"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="Source BSP file (may have a non-.bsp name)")
    parser.add_argument("output", nargs="?",
                        help="GoldenEngine level config to write "
                             "(default: <map>_level.cfg next to input)")
    parser.add_argument("--scale", type=float, default=0.025,
                        help="Source units per GoldenEngine unit (default 0.025)")
    parser.add_argument("--smooth-passes", type=int, default=8,
                        help="Lightmap seam blending passes (default 8, 0 disables)")
    args = parser.parse_args()
    output = args.output
    if output is None:
        source = Path(args.input)
        output = str(source.with_name(f"{source.stem}_level.cfg"))
    convert(args.input, output, args.scale, args.smooth_passes)


if __name__ == "__main__":
    main()
