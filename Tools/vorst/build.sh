#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later

# Runs build.sh --dev on a renamed copy of the repository in build/renamed, then
# brings the results back to build/.
set -euo pipefail
cd "$(dirname "$0")/../.."

STAGE="$PWD/build/renamed"
FRESH="$(mktemp -d)"
trap 'rm -rf "$FRESH"' EXIT
trap 'exit 1' INT TERM HUP

rsync -a --exclude=__pycache__ --exclude=/build --exclude=/dist --exclude=/.build --exclude=/.git ./ "$FRESH/"
python3 "$FRESH/Tools/vorst/rebrand.py" "$FRESH"

# Comparing by content and leaving times alone keeps the build incremental.
mkdir -p "$STAGE"
rsync -rlp --checksum --delete --exclude=/build "$FRESH/" "$STAGE/"

VORST_STAGED=1 "$STAGE/build.sh" "$@"

cp "$STAGE/build/Vorst" build/Vorst
rm -rf build/stage.noindex
if [[ -d "$STAGE/build/stage.noindex" ]]; then
    mv "$STAGE/build/stage.noindex" build/stage.noindex
    echo "✓ Vorst ready: build/stage.noindex/Vorst.app"
fi
