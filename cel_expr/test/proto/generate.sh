#!/usr/bin/env bash
# Regenerates fixtures.binpb, the FileDescriptorSet of the fixture protos, which the
# cel_expr-fixtures check compares against. Run from this directory, or pass the output path.
set -euo pipefail
cd "$(dirname "$0")"
protoc --include_imports --descriptor_set_out="${1:-fixtures.binpb}" -I . editions.proto proto2.proto proto3.proto
