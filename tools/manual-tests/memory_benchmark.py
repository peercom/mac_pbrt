#!/usr/bin/env python3
"""Paired Release memory/performance benchmark; requires numpy and OpenEXR.

Prepare workloads once, then run with matching binary/metallib pairs. All scene
derivatives, logs, EXRs and measurements stay under --output. Compilation must
finish before timing starts. The first run of each workload is a warmup.
"""
import argparse
import json
import os
from pathlib import Path
import re
import resource
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]


def prepare(out):
    scenes = out / "scenes"
    scenes.mkdir(parents=True, exist_ok=True)
    cases = []

    def variant(name, source, resolution, integrator=None, mode="render", samples=8, radius=None):
        source = ROOT / source
        text = source.read_text()
        # Resolve every existing quoted asset relative to its original file.
        text = re.sub(r'"([^"\n]+)"', lambda m: '"' + str((source.parent / m[1]).resolve()) + '"'
                      if (source.parent / m[1]).is_file() else m[0], text)
        for axis in ("x", "y"):
            text = re.sub(r'("integer ' + axis + r'resolution"\s*)(?:\[\s*\d+\s*\]|\d+)',
                          lambda m: m[1] + f"[{resolution}]", text)
        if integrator:
            text = re.sub(r'Integrator\s+"[^"]+"', f'Integrator "{integrator}"', text)
        if radius is not None:
            text = text.replace('Integrator "sppm"', f'Integrator "sppm" "float radius" [{radius}]')
        path = scenes / (name + ".pbrt")
        path.write_text(text)
        cases.append(dict(name=name, scene=str(path), mode=mode, samples=samples))

    variant("wavefront", "Tests/Fixtures/render/glass_sphere.pbrt", 1024, samples=128)
    variant("sppm", "Tests/Fixtures/render/glass_sphere.pbrt", 512, "sppm", samples=128)
    variant("bdpt", "Tests/Fixtures/render/glass_sphere.pbrt", 512, "bdpt", samples=128)
    variant("gpubdpt", "Tests/Fixtures/render/glass_sphere.pbrt", 512, "gpubdpt", samples=32)
    variant("textures", "test_scenes/texture_profile_test/scene.pbrt", 512, samples=128)
    variant("volume", "test_scenes/full scenes/bunny-cloud/bunny-cloud.pbrt", 256, samples=4)
    variant("geometry", "test_scenes/full scenes/ganesha/ganesha.pbrt", 256, samples=128)
    variant("sppm-caustic", "test_scenes/volumetric-caustic/scene-v4.pbrt", 256, "sppm", samples=16, radius=0.03)
    variant("bdpt-caustic", "test_scenes/volumetric-caustic/scene-v4.pbrt", 256, "bdpt", samples=256)
    variant("gpubdpt-caustic", "test_scenes/volumetric-caustic/scene-v4.pbrt", 256, "gpubdpt", samples=16)
    variant("gzip", "test_scenes/full scenes/ganesha/ganesha.pbrt", 256, mode="import")
    # Repeated glTF nodes exercise sharing independent of third-party asset packs.
    import struct
    side = 192
    vertices = [(x / side, y / side, 0.0) for y in range(side + 1) for x in range(side + 1)]
    indices = []
    for y in range(side):
        for x in range(side):
            a = y * (side + 1) + x
            indices.extend((a, a + 1, a + side + 2, a, a + side + 2, a + side + 1))
    vb = b"".join(struct.pack("<3f", *v) for v in vertices)
    ib = struct.pack("<" + "I" * len(indices), *indices)
    (scenes / "instances.bin").write_bytes(vb + ib)
    gltf = dict(asset={"version": "2.0"}, scene=0, scenes=[{"nodes": list(range(24))}],
                nodes=[{"mesh": 0, "translation": [i % 6, i // 6, 0]} for i in range(24)],
                meshes=[{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1}]}],
                buffers=[{"uri": "instances.bin", "byteLength": len(vb) + len(ib)}],
                bufferViews=[{"buffer": 0, "byteOffset": 0, "byteLength": len(vb)},
                             {"buffer": 0, "byteOffset": len(vb), "byteLength": len(ib)}],
                accessors=[{"bufferView": 0, "componentType": 5126, "count": len(vertices), "type": "VEC3"},
                           {"bufferView": 1, "componentType": 5125, "count": len(indices), "type": "SCALAR"}])
    path = scenes / "instances.gltf"
    path.write_text(json.dumps(gltf))
    cases.append(dict(name="instances", scene=str(path), mode="build", samples=1))
    (out / "cases.json").write_text(json.dumps(cases, indent=2))


def run(args):
    out = args.output
    cases = json.loads((out / "cases.json").read_text())
    if args.cases:
        cases = [c for c in cases if c["name"] in args.cases.split(",")]
    targets = [("baseline", args.baseline, args.baseline_metal)]
    if args.candidate:
        targets.append(("candidate", args.candidate, args.candidate_metal))
    results = json.loads((out / "measurements.json").read_text()) if args.append else []
    selected = {c["name"] for c in cases}
    if any(r["case"] in selected for r in results):
        raise ValueError("--append requires cases not already measured; use a separate output for reruns")
    for case in cases:
        for repeat in range(args.repetitions + 1):
            # Alternate order to reduce systematic thermal/cache bias.
            for label, binary, metal in targets[::1 if repeat % 2 == 0 else -1]:
                dest = out / "results" / label
                dest.mkdir(parents=True, exist_ok=True)
                stem = dest / f"{case['name']}-{repeat}"
                image = stem.with_suffix(".exr")
                image.unlink(missing_ok=True)
                command = [str(binary), "--file", case["scene"], "--samples", str(case["samples"]), "--out", str(image)]
                if case["mode"] != "render":
                    command.append("--import-only" if case["mode"] == "import" else "--build-only")
                env = dict(os.environ, PBRT_MEMORY_BENCHMARK="1", PBRT_DIAGNOSTICS="summary",
                           PBRT_WRITE_DEBUG_ARTIFACTS="0")
                if args.bundled_metal:
                    env.pop("RAYLOOM_METALLIB_PATH", None)
                else:
                    env["RAYLOOM_METALLIB_PATH"] = str(metal)
                before = resource.getrusage(resource.RUSAGE_CHILDREN)
                started = time.monotonic()
                result = subprocess.run(command, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, text=True, timeout=900)
                elapsed = time.monotonic() - started
                after = resource.getrusage(resource.RUSAGE_CHILDREN)
                stem.with_suffix(".log").write_text(result.stdout)
                marker = {"render": "Finished Render.", "build": "Build-only complete.", "import": "Import-only complete."}[case["mode"]]
                if result.returncode or marker not in result.stdout:
                    raise RuntimeError(f"{label}/{case['name']} failed: {stem}.log")
                if case["mode"] == "render" and not image.is_file():
                    raise RuntimeError(f"Missing rendered image: {image}")
                match = re.search(r'^\[MemoryBenchmark\] (.+)$', result.stdout, re.M)
                if not match:
                    raise RuntimeError("Missing phase measurements")
                record = dict(label=label, case=case["name"], config=case, repeat=repeat, wallSeconds=elapsed,
                              cpuSeconds=after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime,
                              phases=json.loads(match[1]), image=str(image) if image.exists() else None)
                results.append(record)
                (out / "measurements.json").write_text(json.dumps(results, indent=2))
                print(f"{label:9} {case['name']:10} {repeat}: {elapsed:.3f}s", flush=True)
    return results


def summarize(out, repetitions, selected_cases, image_tolerance, corrected_references=None):
    import numpy as np
    import OpenEXR
    records = json.loads((out / "measurements.json").read_text())
    summary = []
    failures = []
    cases = json.loads((out / "cases.json").read_text())
    selected = set(selected_cases.split(",")) if selected_cases else {case["name"] for case in cases}
    if not selected.issubset({case["name"] for case in cases}):
        raise ValueError("Unknown benchmark case")
    for config in sorted((c for c in cases if c["name"] in selected), key=lambda c: c["name"]):
        case = config["name"]
        case_runs = [r for r in records if r["case"] == case and r["repeat"] > 0]
        expected = {(label, repeat) for label in ("baseline", "candidate") for repeat in range(1, repetitions + 1)}
        actual = [(r["label"], r["repeat"]) for r in case_runs]
        if set(actual) != expected or len(actual) != len(expected):
            failures.append(f"{case}: incomplete or duplicate paired measurements")
            continue
        required = {"parse"}
        if config["mode"] != "import":
            required.update(("setup", "scene-build"))
        if config["mode"] == "render":
            required.add("render")
        if any(not required.issubset({p["phase"] for p in r["phases"] if p["seconds"] > 0})
               or (config["mode"] == "render" and not r["image"]) for r in case_runs):
            failures.append(f"{case}: missing required phase or image")
            continue
        row = {"case": case}
        for label in ("baseline", "candidate"):
            runs = [r for r in records if r["case"] == case and r["label"] == label and r["repeat"] > 0]
            if not runs:
                continue
            def median(fn):
                return statistics.median(fn(r) for r in runs)
            row[label] = dict(wallSeconds=median(lambda r: r["wallSeconds"]),
                              startupSeconds=median(lambda r: sum(p["seconds"] for p in r["phases"] if p["phase"] in ("parse", "setup", "scene-build"))),
                              renderSeconds=median(lambda r: sum(p["seconds"] for p in r["phases"] if p["phase"] == "render")),
                              peakFootprintMiB=median(lambda r: max(p["peakFootprintBytes"] for p in r["phases"]) / 2**20),
                              peakMetalMiB=median(lambda r: max(p["peakMetalBytes"] for p in r["phases"]) / 2**20))
            if all("cpuSeconds" in r for r in runs):
                row[label]["cpuSeconds"] = median(lambda r: r["cpuSeconds"])
            row[label]["phases"] = {
                phase: dict(seconds=median(lambda r: next(p["seconds"] for p in r["phases"] if p["phase"] == phase)),
                            peakFootprintMiB=median(lambda r: next(p["peakFootprintBytes"] / 2**20 for p in r["phases"] if p["phase"] == phase)),
                            peakMetalMiB=median(lambda r: next(p["peakMetalBytes"] / 2**20 for p in r["phases"] if p["phase"] == phase)))
                for phase in {p["phase"] for r in runs for p in r["phases"]}
            }
        pairs = []
        for repeat in sorted({r["repeat"] for r in records if r["case"] == case and r["repeat"] > 0}):
            pair = {r["label"]: r for r in records if r["case"] == case and r["repeat"] == repeat}
            if "baseline" in pair and "candidate" in pair:
                pairs.append(pair)
        row["pairedRunCount"] = len(pairs)
        row["pairedSlowdownPercent"] = {}
        for stage, phases in (("startup", ("parse", "setup", "scene-build")), ("render", ("render",))):
            deltas = []
            for pair in pairs:
                durations = {label: sum(p["seconds"] for p in run["phases"] if p["phase"] in phases)
                             for label, run in pair.items()}
                if durations["baseline"] > 0:
                    deltas.append(100 * (durations["candidate"] / durations["baseline"] - 1))
            if deltas:
                row["pairedSlowdownPercent"][stage] = dict(median=statistics.median(deltas), runs=deltas,
                                                          underThreePercent=statistics.median(deltas) < 3)
                if statistics.median(deltas) >= 3:
                    failures.append(f"{case}: {stage} slowdown {statistics.median(deltas):.2f}%")
        image_pairs = [pair for pair in pairs if all(r["image"] for r in pair.values())]
        if image_pairs:
            def pixels(path):
                channels = OpenEXR.File(path).channels()
                if "RGB" in channels:
                    return channels["RGB"].pixels.astype(np.float64)
                if "RGBA" in channels:
                    return channels["RGBA"].pixels[..., :3].astype(np.float64)
                return np.stack([channels[c].pixels for c in ("R", "G", "B")], axis=-1).astype(np.float64)
            def difference(a, b):
                if a.shape != b.shape:
                    raise RuntimeError(f"Image shape changed: {case}")
                if not np.isfinite(a).all() or not np.isfinite(b).all():
                    raise RuntimeError(f"Nonfinite output: {case}")
                return dict(exact=bool(np.array_equal(a, b)), maxAbs=float(np.max(np.abs(a-b))),
                            relativeRMSE=float(np.sqrt(np.mean((a-b)**2)) / max(1e-12, np.sqrt(np.mean(a*a)))),
                            meanRelativeDifference=float(abs(a.mean()-b.mean()) / max(1e-12, abs(a.mean()))))
            comparisons, baseline_noise, original_differences = [], [], []
            reference = (corrected_references or {}).get(case)
            def reference_image(pair):
                if reference is None:
                    return pair["baseline"]["image"]
                return str(reference / f"{case}-{pair['baseline']['repeat']}.exr")
            first_baseline = pixels(reference_image(image_pairs[0]))
            for pair in image_pairs:
                a, b = [pixels(pair[label]["image"]) for label in ("baseline", "candidate")]
                if reference is not None:
                    original_differences.append(difference(a, b))
                    a = pixels(reference_image(pair))
                comparisons.append(difference(a, b))
                baseline_noise.append(difference(first_baseline, a))
            row["image"] = dict(exact=all(c["exact"] for c in comparisons),
                                maxAbs=max(c["maxAbs"] for c in comparisons),
                                relativeRMSE=max(c["relativeRMSE"] for c in comparisons),
                                meanRelativeDifference=max(c["meanRelativeDifference"] for c in comparisons),
                                baselineRepeatRelativeRMSE=max(c["relativeRMSE"] for c in baseline_noise),
                                comparedPairs=len(comparisons))
            if original_differences:
                row["image"]["reference"] = "correctness fixes before performance changes"
                row["image"]["originalBaselineMaxAbs"] = max(c["maxAbs"] for c in original_differences)
            noise = max(c["relativeRMSE"] for c in baseline_noise)
            limit = max(image_tolerance, noise * 1.01)
            row["image"]["relativeRMSELimit"] = limit
            if max(c["relativeRMSE"] for c in comparisons) > limit:
                failures.append(f"{case}: image error exceeds relative RMSE limit {limit:.6g}")
        summary.append(row)
    (out / "summary.json").write_text(json.dumps(summary, indent=2))
    print(json.dumps(summary, indent=2))
    if failures:
        raise SystemExit("\n".join(failures))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--prepare", action="store_true")
    parser.add_argument("--summarize", action="store_true")
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--baseline-metal", type=Path)
    parser.add_argument("--candidate", type=Path)
    parser.add_argument("--candidate-metal", type=Path)
    parser.add_argument("--bundled-metal", action="store_true",
                        help="Use each Release app's bundled shader library")
    parser.add_argument("--repetitions", type=int, default=6)
    parser.add_argument("--cases")
    parser.add_argument("--image-tolerance", type=float, default=1e-6, help="Absolute floor for the relative RMSE gate")
    parser.add_argument("--corrected-reference", action="append", default=[], metavar="CASE=DIRECTORY",
                        help="Use pre-optimization images with a verified intentional correctness fix for this case")
    parser.add_argument("--append", action="store_true", help="Append new cases to existing measurements")
    args = parser.parse_args()
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=True)
    if args.prepare:
        prepare(args.output)
    elif args.summarize:
        if args.repetitions < 1 or args.image_tolerance < 0:
            parser.error("Expected positive repetitions and a nonnegative image tolerance")
        references = {}
        for item in args.corrected_reference:
            case, separator, directory = item.partition("=")
            if not separator or not Path(directory).is_dir():
                parser.error("Expected --corrected-reference CASE=DIRECTORY")
            references[case] = Path(directory)
        summarize(args.output, args.repetitions, args.cases, args.image_tolerance, references)
    else:
        if args.bundled_metal and (args.baseline_metal or args.candidate_metal):
            parser.error("--bundled-metal is incompatible with explicit shader paths")
        required = ["baseline"] + (["candidate"] if args.candidate else [])
        if not args.bundled_metal:
            required += [name + "_metal" for name in required]
        for name in required:
            value = getattr(args, name)
            if value is None or not value.is_file():
                parser.error(f"--{name.replace('_', '-')} must name an existing file")
            setattr(args, name, value.resolve())
        if args.repetitions < 1:
            parser.error("--repetitions must be positive")
        run(args)
