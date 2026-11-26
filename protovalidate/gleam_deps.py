"""Keeps protovalidate's Gleam dependencies in step with cel_expr's.

Renovate's Gleam manager updates cel_expr/gleam.toml and its manifest.toml,
but cannot read protovalidate/gleam.toml, whose path dependency on cel_expr it
does not parse. protovalidate's Hex dependencies are cel_expr's, so they are
taken from cel_expr's files:

- protovalidate/gleam.toml requires each of cel_expr's Hex dependencies, in
  the same table, with cel_expr's range;
- protovalidate/manifest.toml locks what cel_expr/manifest.toml locks, with
  cel_expr itself as the local package Gleam records it as.

`sync` rewrites protovalidate's files, without the network. `check` fails when
sync would change anything. Adding or removing a dependency of protovalidate's
own takes `gleam deps update` instead, and this script's rules with it. Run
from the repository's root.
"""

import re
import sys
import tomllib
from pathlib import Path

SOURCE = Path("cel_expr")
TARGET = Path("protovalidate")
TABLES = ("dependencies", "dev-dependencies")


def hex_dependencies(config: dict, table: str) -> dict[str, str]:
    """A table's Hex dependencies, which are strings, and not path ones."""
    return {
        name: requirement
        for name, requirement in config.get(table, {}).items()
        if isinstance(requirement, str)
    }


def synced_config(source: dict, target_text: str) -> str:
    """protovalidate/gleam.toml with cel_expr's ranges for its Hex dependencies."""
    target = tomllib.loads(target_text)
    for table in TABLES:
        wanted = hex_dependencies(source, table)
        have = hex_dependencies(target, table)
        if wanted.keys() != have.keys():
            sys.exit(
                f"{TARGET}/gleam.toml's [{table}] requires {sorted(have)} from Hex, "
                f"but {SOURCE}/gleam.toml's requires {sorted(wanted)}: edit it by hand"
            )
    text = target_text
    for table in TABLES:
        for name, requirement in hex_dependencies(source, table).items():
            text = re.sub(
                rf'^({re.escape(name)}\s*=\s*)"[^"\n]*"',
                lambda match: f'{match.group(1)}"{requirement}"',
                text,
                flags=re.MULTILINE,
            )
    return text


def synced_manifest(source: dict, source_manifest_text: str, target: dict) -> str:
    """protovalidate/manifest.toml: cel_expr's locked packages, and cel_expr."""
    header = "".join(
        line
        for line in source_manifest_text.splitlines(keepends=True)
        if line.startswith("#")
    )
    # cel_expr's packages as Gleam wrote them, one per line.
    lines = {
        match.group(1): match.group(0)
        for match in re.finditer(
            r'^  \{ name = "([^"]+)".*\},$', source_manifest_text, flags=re.MULTILINE
        )
    }
    path = Path("..") / SOURCE
    lines[source["name"]] = (
        f'  {{ name = "{source["name"]}", version = "{source["version"]}", '
        f'build_tools = ["gleam"], requirements = {quoted(sorted(source.get("dependencies", {})))}, '
        f'source = "local", path = "{path}" }},'
    )
    requirements = {}
    for table in TABLES:
        for name, requirement in target.get(table, {}).items():
            if isinstance(requirement, str):
                requirements[name] = f'{{ version = "{requirement}" }}'
            else:
                requirements[name] = f'{{ path = "{requirement["path"]}" }}'
    return (
        header
        + "\npackages = [\n"
        + "".join(lines[name] + "\n" for name in sorted(lines))
        + "]\n\n[requirements]\n"
        + "".join(f"{name} = {requirements[name]}\n" for name in sorted(requirements))
    )


def quoted(names: list[str]) -> str:
    return "[" + ", ".join(f'"{name}"' for name in names) + "]"


def synced() -> dict[Path, str]:
    """protovalidate's Gleam files as they should be."""
    source = tomllib.loads((SOURCE / "gleam.toml").read_text())
    source_manifest = (SOURCE / "manifest.toml").read_text()
    config = synced_config(source, (TARGET / "gleam.toml").read_text())
    manifest = synced_manifest(source, source_manifest, tomllib.loads(config))
    return {TARGET / "gleam.toml": config, TARGET / "manifest.toml": manifest}


def main(command: str) -> None:
    files = synced()
    stale = [path for path, text in files.items() if path.read_text() != text]
    if command == "check":
        if stale:
            sys.exit(
                f"{', '.join(map(str, stale))} not in step with {SOURCE}'s: "
                "run nix run .#sync-gleam-deps"
            )
    elif command == "sync":
        for path in stale:
            path.write_text(files[path])
    else:
        sys.exit(f"usage: {sys.argv[0]} sync|check")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) == 2 else "")
