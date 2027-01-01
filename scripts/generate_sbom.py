#!/usr/bin/env python3
"""Generate a CycloneDX 1.5 SBOM for the omnizip Ruby gem (stdlib + Ruby).

The gem ships Ruby runtime dependencies (declared in ``omnizip.gemspec`` and
resolved in ``Gemfile.lock``) and native Rust extensions (``ext/formats_native``
and ``ext/extraction_native`` built from the Rust workspace in ``Cargo.lock``,
including the ``omnizip`` engine crate and the ``omnizip-ffi`` cdylib vendored
by the precompiled platform gems).

Usage:
    bundle lock   # Gemfile.lock is untracked; resolve the runtime closure
    python3 scripts/generate_sbom.py \
        --gemspec omnizip.gemspec --lockfile Gemfile.lock --cargo-lock Cargo.lock \
        --output sbom/omnizip.cdx.json --check sbom/omnizip.cdx.json
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import subprocess
import sys
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from validate_sbom import validate as validate_sbom  # noqa: E402

RUBY_SPEC_DUMP = r'''
require "json"
require "rubygems"
spec = Gem::Specification.load(ARGV.fetch(0))
abort("cannot load gemspec #{ARGV[0]}") if spec.nil?
puts JSON.generate(
  "name" => spec.name,
  "version" => spec.version.to_s,
  "runtime_dependencies" => spec.runtime_dependencies.map do |dep|
    { "name" => dep.name, "requirement" => dep.requirement.to_s }
  end
)
'''


def timestamp() -> str:
    epoch = os.environ.get("SOURCE_DATE_EPOCH")
    if epoch:
        moment = datetime.datetime.fromtimestamp(int(epoch), datetime.timezone.utc)
    else:
        moment = datetime.datetime.now(datetime.timezone.utc)
    return moment.replace(microsecond=0).isoformat().replace("+00:00", "Z")


def load_gemspec(gemspec: Path, ruby_bin: str) -> dict:
    if not gemspec.exists():
        raise SystemExit(f"missing {gemspec}")
    result = subprocess.run(
        [ruby_bin, "-e", RUBY_SPEC_DUMP, str(gemspec)],
        cwd=str(gemspec.resolve().parent),
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        print(result.stderr.strip(), file=sys.stderr)
        raise SystemExit(f"ruby could not load {gemspec}")
    return json.loads(result.stdout)


def parse_cargo_lock(text: str) -> list[dict[str, str]]:
    packages: list[dict[str, str]] = []
    current: dict[str, str] | None = None
    for line in text.splitlines():
        line = line.strip()
        if line == "[[package]]":
            if current:
                packages.append(current)
            current = {}
        elif current is not None and " = " in line:
            key, value = line.split(" = ", 1)
            if key in ("name", "version", "source", "checksum"):
                current[key] = value.strip('"')
    if current:
        packages.append(current)
    return packages


def parse_gemfile_lock(text: str) -> dict[str, list[dict]]:
    """Parse GEM/PATH specs and their dependencies from Gemfile.lock."""
    specs: dict[str, list[dict]] = {}
    section = None
    in_specs = False
    current: dict | None = None
    for raw in text.splitlines():
        if not raw.strip():
            continue
        if not raw.startswith(" "):
            section = raw.strip()
            in_specs = False
            current = None
            continue
        if section not in ("GEM", "PATH", "GIT"):
            continue
        stripped = raw.strip()
        if stripped == "specs:":
            in_specs = True
            current = None
            continue
        if not in_specs:
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if indent == 4:
            match = re.match(r"([A-Za-z0-9_.\-]+) \(([^)]+)\)$", stripped)
            if not match:
                continue
            name, full_version = match.groups()
            if "-" in full_version:
                version, platform = full_version.split("-", 1)
            else:
                version, platform = full_version, None
            current = {"name": name, "version": version, "platform": platform, "deps": []}
            specs.setdefault(name, []).append(current)
        elif indent == 6 and current is not None:
            match = re.match(r"([A-Za-z0-9_.\-]+)", stripped)
            if match:
                current["deps"].append(match.group(1))
    return specs


def resolve_runtime_closure(specs: dict[str, list[dict]], roots: list[str]) -> list[dict]:
    """Return resolved components for the transitive runtime dependency closure."""
    resolved: dict[str, dict] = {}
    queue = list(roots)
    while queue:
        name = queue.pop(0)
        if name in resolved:
            continue
        entries = specs.get(name) or []
        if not entries:
            raise SystemExit(
                f"runtime dependency {name!r} is not in Gemfile.lock; run `bundle lock`"
            )
        # Prefer the platform-independent (ruby) entry, else the first platform.
        ordered = sorted(
            entries,
            key=lambda entry: (
                entry["platform"] is not None,
                entry["platform"] or "",
                entry["version"],
            ),
        )
        chosen = ordered[0]
        deps: set[str] = set()
        for entry in entries:
            if entry["version"] == chosen["version"]:
                deps.update(entry["deps"])
        resolved[name] = {"version": chosen["version"], "deps": sorted(deps)}
        for dep in sorted(deps):
            if dep not in resolved:
                queue.append(dep)
    return [
        {"name": name, "version": resolved[name]["version"]}
        for name in sorted(resolved)
    ]


def build_sbom(args: argparse.Namespace) -> dict:
    repo_root = Path(args.gemspec).resolve().parent
    spec = load_gemspec(Path(args.gemspec), args.ruby)
    root_name = spec["name"]
    root_version = spec["version"]
    root_purl = f"pkg:gem/{root_name}@{root_version}"
    runtime_deps = sorted(dep["name"] for dep in spec["runtime_dependencies"])

    lock_path = Path(args.lockfile)
    if not lock_path.exists():
        raise SystemExit(
            f"missing {lock_path}; run `bundle lock` to resolve the runtime dependencies"
        )
    specs = parse_gemfile_lock(lock_path.read_text(encoding="utf-8"))
    ruby_components = resolve_runtime_closure(specs, runtime_deps)

    cargo_lock = Path(args.cargo_lock)
    if not cargo_lock.exists():
        raise SystemExit(f"missing {cargo_lock}")
    cargo_packages = parse_cargo_lock(cargo_lock.read_text(encoding="utf-8"))

    components = []
    seen: set[str] = set()

    def add_component(name: str, version: str, purl: str, extra: dict | None = None) -> None:
        if purl == root_purl or purl in seen:
            return
        seen.add(purl)
        component = {
            "type": "library",
            "bom-ref": purl,
            "name": name,
            "version": version,
            "purl": purl,
        }
        if extra:
            component.update(extra)
        components.append(component)

    for dep in ruby_components:
        add_component(dep["name"], dep["version"], f"pkg:gem/{dep['name']}@{dep['version']}")

    engine_version = None
    for pkg in sorted(
        cargo_packages, key=lambda p: (p.get("name", ""), p.get("version", ""))
    ):
        name, version = pkg.get("name"), pkg.get("version")
        if not name or not version:
            continue
        if name == "omnizip":
            engine_version = version
        add_component(name, version, f"pkg:cargo/{name}@{version}")

    components.sort(key=lambda component: (component["name"], component["version"], component["purl"]))
    seed = f"{root_name}@{root_version}:" + ",".join(c["bom-ref"] for c in components)
    serial = uuid.uuid5(uuid.NAMESPACE_URL, seed)

    properties = [
        {
            "name": "omnizip:sbom-scope",
            "value": "Ruby gem runtime dependencies from omnizip.gemspec/Gemfile.lock + native Rust extension crates from Cargo.lock",
        }
    ]
    if engine_version:
        properties.append(
            {
                "name": "omnizip:engine-crate",
                "value": f"pkg:cargo/omnizip@{engine_version} (also the source of the omnizip-ffi cdylib vendored into platform gems)",
            }
        )

    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "serialNumber": f"urn:uuid:{serial}",
        "version": 1,
        "metadata": {
            "timestamp": timestamp(),
            "tools": [
                {
                    "vendor": "Omnizip",
                    "name": "scripts/generate_sbom.py",
                    "version": "1",
                }
            ],
            "component": {
                "type": "application",
                "bom-ref": root_purl,
                "name": root_name,
                "version": root_version,
                "purl": root_purl,
            },
            "properties": properties,
        },
        "components": components,
    }


def check_committed(
    path: Path,
    expected: dict,
    runtime_deps: list[str],
    strict: bool,
) -> list[str]:
    errors: list[str] = []
    try:
        committed = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return [f"cannot read committed SBOM {path}: {exc}"]
    for error in validate_sbom(committed):
        errors.append(f"committed SBOM: {error}")
    if not isinstance(committed, dict):
        return errors
    want_root = expected["metadata"]["component"]
    got_root = (committed.get("metadata") or {}).get("component") or {}
    for key in ("name", "version", "purl", "bom-ref"):
        if got_root.get(key) != want_root.get(key):
            errors.append(
                f"committed root component {key} is {got_root.get(key)!r}, "
                f"expected {want_root.get(key)!r} (regenerate the SBOM)"
            )
    got_components = [c for c in committed.get("components", []) if isinstance(c, dict)]
    got_ruby = {c.get("name") for c in got_components if str(c.get("purl", "")).startswith("pkg:gem/")}
    missing_ruby = [name for name in runtime_deps if name not in got_ruby]
    if missing_ruby:
        errors.append(f"committed SBOM is missing Ruby runtime dependencies: {missing_ruby}")
    want_cargo = {c["purl"] for c in expected["components"] if c["purl"].startswith("pkg:cargo/")}
    got_cargo = {c.get("purl") for c in got_components if str(c.get("purl", "")).startswith("pkg:cargo/")}
    if want_cargo != got_cargo:
        missing = sorted(want_cargo - got_cargo)
        extra = sorted(got_cargo - want_cargo)
        if missing:
            errors.append(f"committed SBOM is missing Rust components: {missing[:10]}")
        if extra:
            errors.append(f"committed SBOM has stale Rust components: {extra[:10]}")
    if strict:
        want_purls = {c["purl"] for c in expected["components"]}
        got_purls = {c.get("purl") for c in got_components}
        if want_purls != got_purls:
            errors.append(
                "committed SBOM component set differs from the current lockfiles "
                "(Gemfile.lock resolves fresh in CI; refresh the committed snapshot)"
            )
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gemspec", default="omnizip.gemspec")
    parser.add_argument("--lockfile", default="Gemfile.lock")
    parser.add_argument("--cargo-lock", default="Cargo.lock")
    parser.add_argument("--output", default="sbom/omnizip.cdx.json")
    parser.add_argument("--check", default=None)
    parser.add_argument("--strict-check", action="store_true")
    parser.add_argument("--ruby", default=os.environ.get("RUBY", "ruby"))
    args = parser.parse_args(argv)

    sbom = build_sbom(args)
    errors = validate_sbom(sbom)
    if errors:
        for error in errors:
            print(f"generated SBOM invalid: {error}", file=sys.stderr)
        return 1

    if args.check:
        spec = load_gemspec(Path(args.gemspec), args.ruby)
        runtime_deps = sorted(dep["name"] for dep in spec["runtime_dependencies"])
        failures = check_committed(Path(args.check), sbom, runtime_deps, args.strict_check)
        if failures:
            for failure in failures:
                print(f"check failed: {failure}", file=sys.stderr)
            return 1
        print(f"checked committed SBOM: {args.check}")

    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(sbom, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"wrote {out} ({len(sbom['components'])} components)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
