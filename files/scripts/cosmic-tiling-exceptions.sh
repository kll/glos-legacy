#!/usr/bin/env bash
set -euo pipefail

# Append image-wide COSMIC floating-window exceptions to cosmic-comp's shipped
# defaults so they apply to all users without shadowing user-level
# tiling_exception_custom rules or overwriting upstream default updates.
defaults_file="${1:-/usr/share/cosmic/com.system76.CosmicSettings.WindowRules/v1/tiling_exception_defaults}"

if [[ ! -f "${defaults_file}" ]]; then
  echo "Expected COSMIC tiling defaults file not found: ${defaults_file}" >&2
  exit 1
fi

python3 - "${defaults_file}" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8")

# Bitwarden Chromium extension popout window across any browser profile.
extension_id = "nngceckbapebfimnlniiiahkandclblb"
rule = f'\t// Float the Bitwarden browser extension popout window across profiles.\n\t(appid: "^chrome-{extension_id}-.*$", titles: [".*"]),\n'

if extension_id in text:
    sys.exit(0)

stripped = text.rstrip()
if not stripped.endswith("]"):
    sys.exit(f"Unexpected format in {path}: expected file to end with ']'")

before_close = stripped[:-1]
if not before_close.endswith("\n"):
    before_close += "\n"

path.write_text(f"{before_close}{rule}]\n", encoding="utf-8")
PY
