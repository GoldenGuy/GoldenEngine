#!/usr/bin/env python3
"""Convert a static Source BSP (VBSP v19/v20) into a GoldenEngine level config.

The output is a KAG ConfigFile containing:
  mesh_tri_count / mesh_triN   static world triangles with UVs and vertex colours
  box_count / boxN_min/max     axis-aligned brush collision boxes
  hull_count / hullN_*         convex collision hulls for slopes/rotated brushes
  spawn_count / spawnN_pos     info_player_start entities

Only static world geometry is converted. Dynamic brushes, entities, props,
displacements, VTF materials and Source entity I/O are intentionally not handled.
"""

from __future__ import annotations

import argparse
import math
import re
import statistics
import struct
from pathlib import Path


LUMP_ENTITIES = 0
LUMP_PLANES = 1
LUMP_TEXDATA = 2
LUMP_VERTICES = 3
LUMP_TEXINFO = 6
LUMP_FACES = 7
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
            result.append({
                "planenum": planenum,
                "side": side,
                "firstedge": firstedge,
                "numedges": numedges,
                "texinfo": texinfo,
                "dispinfo": dispinfo,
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
            flags, texdata = struct.unpack_from("<ii", lump, i + 64)
            result.append({"vecs": vecs, "flags": flags, "texdata": texdata})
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
            -(p[1] - self.cy) * self.scale,
        )


def brush_geometry(brush, bsp, planes, brushsides):
    firstside, numsides, contents = brush
    if contents != 1:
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


def convert(bsp_path, output_path, scale, max_face_distance):
    data = Path(bsp_path).read_bytes()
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
    brushes = bsp.brushes()
    brushsides = bsp.brushsides()

    world = models[0]
    face_list = faces[world["firstface"]:world["firstface"] + world["numfaces"]]

    raw_faces = []
    for face in face_list:
        if face["numedges"] < 3 or face["numedges"] > 4096:
            continue
        positions = face_vertices(face, bsp, verts, edges, surfedges)
        name, uvs = face_uvs(face, bsp, texinfos, texdatas, names, positions)
        if is_skipped_texture(name):
            continue
        center = tuple(sum(p[i] for p in positions) / len(positions) for i in range(3))
        raw_faces.append({
            "positions": positions,
            "uvs": uvs,
            "texture": name,
            "center": center,
            "planenum": face["planenum"],
            "side": face["side"],
            "numedges": face["numedges"],
        })

    median = median_centroid([f["center"] for f in raw_faces])
    static_faces = []
    for f in raw_faces:
        dx = f["center"][0] - median[0]
        dy = f["center"][1] - median[1]
        dz = f["center"][2] - median[2]
        if math.sqrt(dx * dx + dy * dy + dz * dz) > max_face_distance:
            continue
        static_faces.append(f)

    all_points = [p for f in static_faces for p in f["positions"]]
    bounds = transform_bounds(all_points)
    xf = Transform(bounds, scale)

    triangles = []
    for f in static_faces:
        normal = planes[f["planenum"]][0:3]
        color = shade_color(f["texture"], normal)
        pts = [xf.apply(p) for p in f["positions"]]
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
            tdz = -ny
            tdd = scale * (d - nx * xf.cx - nz * xf.min_z - ny * xf.cy)
            length = math.sqrt(tdx * tdx + tdy * tdy + tdz * tdz)
            if length < 1e-6:
                continue
            hull_planes.append((tdx / length, tdy / length, tdz / length,
                                tdd / length))
        if len(hull_planes) >= 4:
            hulls.append((hull_verts, hull_planes))

    spawns = [xf.apply(p) for p in parse_entities(bsp.entities_text())]
    spawns = [(p[0], p[1] + 0.9, p[2]) for p in spawns]

    def fnum(v):
        return f"{v:.3f}"

    lines = [
        f"// Generated by Tools/bsp_to_level.py from {Path(bsp_path).name}",
        f"// scale={scale}, static_faces={len(static_faces)}, triangles={len(triangles)}",
        f"mesh_tri_count={len(triangles)}",
    ]
    for idx, (a, b, c, ua, ub, uc, color) in enumerate(triangles):
        parts = []
        for p, uv in ((a, ua), (b, ub), (c, uc)):
            parts.extend((fnum(p[0]), fnum(p[1]), fnum(p[2]),
                          fnum(uv[0]), fnum(uv[1])))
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
    print(
        f"wrote {output_path}: faces={len(static_faces)} triangles={len(triangles)} "
        f"boxes={len(boxes)} hulls={len(hulls)} spawns={len(spawns)}"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="Source BSP file (may have a non-.bsp name)")
    parser.add_argument("output", help="GoldenEngine level config to write")
    parser.add_argument("--scale", type=float, default=0.025,
                        help="Source units per GoldenEngine unit (default 0.025)")
    parser.add_argument("--max-face-distance", type=float, default=4096.0,
                        help="Drop faces farther than this from median centroid")
    args = parser.parse_args()
    convert(args.input, args.output, args.scale, args.max_face_distance)


if __name__ == "__main__":
    main()
