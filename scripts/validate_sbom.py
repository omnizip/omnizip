#!/usr/bin/env python3
"""Validate a CycloneDX 1.5 JSON SBOM (standard library only).

Usage:
    python3 scripts/validate_sbom.py sbom/omnizip-rs.cdx.json
    python3 scripts/validate_sbom.py --min-components 1 sbom/*.cdx.json

The validator checks the subset of the CycloneDX 1.5 JSON schema the project
emits: required top-level fields, metadata (timestamp, tools, component),
component type/name/bom-ref/purl/hashes, unique bom-ref and purl values, and
dependency references. It exits nonzero and lists every violation found.
"""
from __future__ import annotations

import argparse
import datetime as _datetime
import json
import re
import sys
from pathlib import Path

COMPONENT_TYPES = {
    "application",
    "framework",
    "library",
    "container",
    "operating-system",
    "device",
    "device-driver",
    "firmware",
    "file",
    "machine-learning-model",
    "data",
    "cryptographic-asset",
}

HASH_ALGORITHMS = {
    "MD5",
    "SHA-1",
    "SHA-256",
    "SHA-384",
    "SHA-512",
    "SHA3-256",
    "SHA3-384",
    "SHA3-512",
    "BLAKE2b-256",
    "BLAKE2b-384",
    "BLAKE2b-512",
    "BLAKE3",
}

SERIAL_RE = re.compile(
    r"^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
)
PURL_RE = re.compile(r"^pkg:[a-z][a-z0-9.+-]*/[^\s]+$")
HEX_RE = re.compile(r"^[0-9a-fA-F]+$")


def _is_rfc3339(value: object) -> bool:
    if not isinstance(value, str) or not value:
        return False
    text = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        _datetime.datetime.fromisoformat(text)
    except ValueError:
        return False
    return True


def validate(sbom: object) -> list[str]:
    """Return a list of CycloneDX 1.5 validation errors (empty when valid)."""
    errors: list[str] = []

    def err(message: str) -> None:
        errors.append(message)

    if not isinstance(sbom, dict):
        return ["SBOM root must be a JSON object"]

    if sbom.get("bomFormat") != "CycloneDX":
        err("bomFormat must be 'CycloneDX'")
    if sbom.get("specVersion") != "1.5":
        err("specVersion must be '1.5'")

    version = sbom.get("version")
    if not isinstance(version, int) or isinstance(version, bool) or version < 1:
        err("version must be a positive integer")

    serial = sbom.get("serialNumber")
    if not isinstance(serial, str) or not SERIAL_RE.match(serial):
        err("serialNumber must be a urn:uuid URN")

    refs: set[str] = set()
    purls: set[str] = set()

    def check_component(label: str, component: object) -> None:
        if not isinstance(component, dict):
            err(f"{label} must be an object")
            return
        ctype = component.get("type")
        if ctype not in COMPONENT_TYPES:
            err(f"{label}.type {ctype!r} is not a CycloneDX 1.5 component type")
        name = component.get("name")
        if not isinstance(name, str) or not name.strip():
            err(f"{label}.name must be a non-empty string")
        if "version" in component:
            comp_version = component["version"]
            if not isinstance(comp_version, str) or not comp_version:
                err(f"{label}.version must be a non-empty string when present")
        ref = component.get("bom-ref")
        if ref is None:
            ref = component.get("purl")
        if not isinstance(ref, str) or not ref:
            err(f"{label}.bom-ref must be a non-empty string")
        elif ref in refs:
            err(f"{label}.bom-ref {ref!r} is duplicated")
        else:
            refs.add(ref)
        purl = component.get("purl")
        if purl is not None:
            if not isinstance(purl, str) or not PURL_RE.match(purl):
                err(f"{label}.purl {purl!r} is not a package URL")
            elif purl in purls:
                err(f"{label}.purl {purl!r} is duplicated")
            else:
                purls.add(purl)
        hashes = component.get("hashes")
        if hashes is not None:
            if not isinstance(hashes, list):
                err(f"{label}.hashes must be a list")
            else:
                for index, entry in enumerate(hashes):
                    if (
                        not isinstance(entry, dict)
                        or entry.get("alg") not in HASH_ALGORITHMS
                        or not isinstance(entry.get("content"), str)
                        or not HEX_RE.match(entry.get("content", ""))
                    ):
                        err(
                            f"{label}.hashes[{index}] must be {{alg, content}} "
                            "with a CycloneDX hash algorithm and hex content"
                        )

    metadata = sbom.get("metadata")
    if not isinstance(metadata, dict):
        err("metadata must be an object")
    else:
        if not _is_rfc3339(metadata.get("timestamp")):
            err("metadata.timestamp must be an RFC 3339 timestamp")
        tools = metadata.get("tools")
        if tools is None:
            err("metadata.tools must be present")
        elif isinstance(tools, list):
            for index, tool in enumerate(tools):
                if not isinstance(tool, dict) or not tool.get("name"):
                    err(f"metadata.tools[{index}] must be an object with a name")
        elif isinstance(tools, dict):
            if not tools.get("components") and not tools.get("services"):
                err("metadata.tools object must contain components or services")
        else:
            err("metadata.tools must be an array or object")
        if "component" not in metadata:
            err("metadata.component must be present")
        else:
            check_component("metadata.component", metadata["component"])

    components = sbom.get("components")
    if not isinstance(components, list):
        err("components must be a list")
        components = []
    for index, component in enumerate(components):
        check_component(f"components[{index}]", component)

    dependencies = sbom.get("dependencies")
    if dependencies is not None:
        if not isinstance(dependencies, list):
            err("dependencies must be a list")
        else:
            for index, dependency in enumerate(dependencies):
                if not isinstance(dependency, dict):
                    err(f"dependencies[{index}] must be an object")
                    continue
                ref = dependency.get("ref")
                if not isinstance(ref, str) or not ref:
                    err(f"dependencies[{index}].ref must be a non-empty string")
                elif ref not in refs:
                    err(f"dependencies[{index}].ref {ref!r} is not a component bom-ref")
                depends_on = dependency.get("dependsOn", [])
                if not isinstance(depends_on, list):
                    err(f"dependencies[{index}].dependsOn must be a list")
                    continue
                for target in depends_on:
                    if target not in refs:
                        err(
                            f"dependencies[{index}].dependsOn references unknown "
                            f"bom-ref {target!r}"
                        )

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="+", help="CycloneDX JSON files to validate")
    parser.add_argument(
        "--min-components",
        type=int,
        default=0,
        help="require at least this many components in each SBOM",
    )
    args = parser.parse_args(argv)

    failed = False
    for filename in args.files:
        path = Path(filename)
        try:
            sbom = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            print(f"INVALID {path}: {exc}", file=sys.stderr)
            failed = True
            continue
        errors = validate(sbom)
        count = len(sbom.get("components", [])) if isinstance(sbom, dict) else 0
        if count < args.min_components:
            errors.append(
                f"components count {count} is below --min-components {args.min_components}"
            )
        if errors:
            print(f"INVALID {path}:", file=sys.stderr)
            for error in errors:
                print(f"  - {error}", file=sys.stderr)
            failed = True
        else:
            print(f"valid CycloneDX 1.5: {path} ({count} components)")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
