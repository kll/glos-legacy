#!/usr/bin/env bash
set -euo pipefail

PATCH_FILE="/tmp/files/patches/nvidia-modeset-dp-group-uaf.patch"
BUILD_ROOT="$(mktemp -d)"
BUILD_DEPS=(
  binutils
  elfutils-libelf-devel
  gcc
  gcc-c++
  make
  patch
  xz
)

cleanup() {
  rm -rf "${BUILD_ROOT}"
}

trap cleanup EXIT

if [[ ! -f "${PATCH_FILE}" ]]; then
  echo "Missing patch file: ${PATCH_FILE}" >&2
  exit 1
fi

KERNEL_VERSION="$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | head -n1)"
NVIDIA_VERSION="$(rpm -q kmod-nvidia --qf '%{VERSION}\n' | head -n1)"
KERNEL_BUILD_DIR="/usr/src/kernels/${KERNEL_VERSION}"

if [[ -z "${KERNEL_VERSION}" || -z "${NVIDIA_VERSION}" ]]; then
  echo "Failed to detect kernel-core (${KERNEL_VERSION}) or kmod-nvidia (${NVIDIA_VERSION})" >&2
  exit 1
fi

if [[ ! -d "${KERNEL_BUILD_DIR}" ]]; then
  echo "Missing kernel build tree: ${KERNEL_BUILD_DIR}" >&2
  exit 1
fi

if grep -q '^CONFIG_MODVERSIONS=y$' "${KERNEL_BUILD_DIR}/.config"; then
  echo "Kernel ${KERNEL_VERSION} enables CONFIG_MODVERSIONS; rebuilding nvidia-modeset alone is unsafe" >&2
  exit 1
fi

MOD_DEST="$(modinfo -k "${KERNEL_VERSION}" -n nvidia_modeset)"
if [[ -z "${MOD_DEST}" || ! -f "${MOD_DEST}" ]]; then
  echo "Failed to locate installed nvidia_modeset module for kernel ${KERNEL_VERSION}" >&2
  exit 1
fi

missing_build_deps=()
for pkg in "${BUILD_DEPS[@]}"; do
  if ! rpm -q "${pkg}" >/dev/null 2>&1; then
    missing_build_deps+=("${pkg}")
  fi
done

if (( ${#missing_build_deps[@]} > 0 )); then
  dnf -y install "${missing_build_deps[@]}"
fi

mkdir -p "${BUILD_ROOT}/source"
TARBALL_URL="https://codeload.github.com/NVIDIA/open-gpu-kernel-modules/tar.gz/refs/tags/${NVIDIA_VERSION}"
echo "Fetching NVIDIA open-gpu-kernel-modules ${NVIDIA_VERSION}..."
curl -fsSL "${TARBALL_URL}" -o "${BUILD_ROOT}/open-gpu-kernel-modules.tar.gz"
tar -C "${BUILD_ROOT}/source" -xzf "${BUILD_ROOT}/open-gpu-kernel-modules.tar.gz"

SRC_DIR="${BUILD_ROOT}/source/open-gpu-kernel-modules-${NVIDIA_VERSION}"
if [[ ! -d "${SRC_DIR}" ]]; then
  echo "Expected extracted source dir not found: ${SRC_DIR}" >&2
  exit 1
fi

echo "Applying ${PATCH_FILE}..."
patch -d "${SRC_DIR}" -p1 --batch --forward < "${PATCH_FILE}"

# Provide nvidia.ko's exported symbol so modpost records `depends: video,nvidia`
# cleanly without having to recompile nvidia.ko itself.
printf '0x00000000\tnvidia_get_rm_ops\tnvidia\tEXPORT_SYMBOL\t\n' > "${BUILD_ROOT}/nvidia-rm.symvers"

echo "Building patched nvidia-modeset.ko for kernel ${KERNEL_VERSION} (driver ${NVIDIA_VERSION})..."
make -C "${SRC_DIR}" -j"$(nproc)" kernel-open/nvidia-modeset/nv-modeset-kernel.o_binary
make -C "${SRC_DIR}/kernel-open" -j"$(nproc)" \
  NV_KERNEL_MODULES="nvidia-modeset" \
  SYSSRC="${KERNEL_BUILD_DIR}" \
  KBUILD_EXTRA_SYMBOLS="${BUILD_ROOT}/nvidia-rm.symvers" \
  modules

BUILT_KO="${SRC_DIR}/kernel-open/nvidia-modeset.ko"
if [[ ! -f "${BUILT_KO}" ]]; then
  echo "Build succeeded without producing ${BUILT_KO}" >&2
  exit 1
fi

nm "${BUILT_KO}" > "${BUILD_ROOT}/symbols.txt"
if ! grep -Fq 'cleanupDeviceBeforeDelete' "${BUILD_ROOT}/symbols.txt"; then
  echo "Built nvidia-modeset.ko does not contain expected patch symbol cleanupDeviceBeforeDelete" >&2
  exit 1
fi

strings "${BUILT_KO}" > "${BUILD_ROOT}/strings.txt"
if ! grep -Fq 'still in group %p before deletion' "${BUILD_ROOT}/strings.txt"; then
  echo "Built nvidia-modeset.ko does not contain expected patch diagnostic string" >&2
  exit 1
fi

strip --strip-debug "${BUILT_KO}"

case "${MOD_DEST}" in
  *.ko.xz)
    xz -f --check=crc32 "${BUILT_KO}"
    install -m 0644 "${BUILT_KO}.xz" "${MOD_DEST}"
    ;;
  *.ko.zst)
    zstd -f -q --rm "${BUILT_KO}"
    install -m 0644 "${BUILT_KO}.zst" "${MOD_DEST}"
    ;;
  *.ko)
    install -m 0644 "${BUILT_KO}" "${MOD_DEST}"
    ;;
  *)
    echo "Unsupported module extension for ${MOD_DEST}" >&2
    exit 1
    ;;
esac

depmod -a "${KERNEL_VERSION}"

if (( ${#missing_build_deps[@]} > 0 )); then
  dnf -y remove "${missing_build_deps[@]}"
fi

# Keep zstd in sync with libzstd if elfutils-libelf-devel pulled a newer libzstd.
if rpm -q zstd libzstd >/dev/null 2>&1; then
  if [[ "$(rpm -q --qf '%{VERSION}' zstd)" != "$(rpm -q --qf '%{VERSION}' libzstd)" ]]; then
    dnf -y upgrade zstd
  fi
fi

installed_version="$(modinfo -k "${KERNEL_VERSION}" -F version nvidia_modeset)"
installed_depends="$(modinfo -k "${KERNEL_VERSION}" -F depends nvidia_modeset)"
if [[ "${installed_version}" != "${NVIDIA_VERSION}" ]]; then
  echo "Version mismatch after install: got ${installed_version}, expected ${NVIDIA_VERSION}" >&2
  exit 1
fi
if [[ ",${installed_depends}," != *",nvidia,"* ]]; then
  echo "Installed nvidia_modeset is missing nvidia dependency: ${installed_depends}" >&2
  exit 1
fi

echo "Successfully installed patched nvidia_modeset ${installed_version} at ${MOD_DEST}"
