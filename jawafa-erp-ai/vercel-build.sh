#!/usr/bin/env bash
set -euo pipefail

flutter_dir=$(mktemp -d)
trap 'rm -rf "$flutter_dir"' EXIT
git -c advice.detachedHead=false clone --quiet --depth 1 --branch 3.47.0 \
  https://github.com/flutter/flutter.git "$flutter_dir"
test "$(git -C "$flutter_dir" rev-parse HEAD)" = '4cf24164269a5ebf0c16a028a00727d0e77bbb05'

"$flutter_dir/bin/flutter" create . --project-name jawafa_erp_ai --org ai.jawafa --platforms=web
"$flutter_dir/bin/flutter" build web --release
