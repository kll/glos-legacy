#!/usr/bin/env bash
set -euo pipefail

# Stamp the UTC build date onto PRETTY_NAME (used in GRUB BLS boot entries and
# fastfetch) and OSTREE_VERSION in /usr/lib/os-release.
os_release="/usr/lib/os-release"
build_date_iso="$(date -u +%Y-%m-%d)"
build_date_compact="$(date -u +%Y%m%d)"

version_id="$(sed -n 's/^VERSION_ID="\?\([^"]*\)"\?$/\1/p' "${os_release}")"

# Strip any prior YYYY-MM-DD suffix, then append today's UTC build date.
sed -i -E \
  -e "s|^(PRETTY_NAME=\"[^\"]*) [0-9]{4}-[0-9]{2}-[0-9]{2}\"$|\1\"|" \
  -e "s|^(PRETTY_NAME=\"[^\"]*)\"$|\1 ${build_date_iso}\"|" \
  "${os_release}"

# Keep OSTREE_VERSION aligned with this image's build date (<VERSION_ID>.<YYYYMMDD>).
if [[ -n "${version_id}" ]]; then
  if grep -q '^OSTREE_VERSION=' "${os_release}"; then
    sed -i -E "s|^OSTREE_VERSION=.*|OSTREE_VERSION=\"${version_id}.${build_date_compact}\"|" "${os_release}"
  else
    printf '\nOSTREE_VERSION="%s.%s"\n' "${version_id}" "${build_date_compact}" >> "${os_release}"
  fi
fi
