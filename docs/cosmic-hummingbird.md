# COSMIC on a Utahraptor-style Fedora Hummingbird base

Research notes and a proposed shape for a custom COSMIC bootc image modeled on
Project Bluefin's **Utahraptor** (`projectbluefin/utah` +
`projectbluefin/utah-packages`) on top of **Fedora Hummingbird**. Nothing here
is built yet. This would live in its own repositories rather than using
BlueBuild (see [Why not BlueBuild](#why-not-bluebuild)).

Research date: 2026-11-28. Version pins and status below go stale quickly.

> [!NOTE]
> This replaces [cosmic-buildstream.md](cosmic-buildstream.md) (Dakotaraptor /
> BuildStream) as the preferred direction for a future custom Gelatinous OS.
> Both examples are kept in `docs/` for comparison; see
> [Utahraptor vs Dakotaraptor](#utahraptor-vs-dakotaraptor).

## Goal

- One common COSMIC base, built once, with Homebrew and `ujust` everywhere.
- Three images:
  - **work**: base + standard Fedora/Hummingbird kernel, security-hardened
    (SELinux Enforcing, Secure Boot once upstream signing lands).
  - **gaming**: base + native Steam and a gaming stack + the OGC kernel.
  - **gaming-nvidia**: gaming + NVIDIA open kernel modules and userspace built
    against the OGC kernel.
- No hardware-specific Bazzite extras (handheld, Steam Deck, laptop vendor tools)
  unless they come for free.

## Utahraptor vs Dakotaraptor

Both are next-generation Project Bluefin tracks aiming for the same four
hardware flavors (`main`, `nvidia`, `gaming`, `nvidia-gaming`) and user
experience (Utah explicitly tracks file-level parity against Dakota). The
difference is the entire build architecture:

| Aspect | **Utahraptor** (`utah` + `utah-packages`) | **Dakotaraptor** (`dakota`) |
|---|---|---|
| Base | **Fedora Hummingbird** (`quay.io/hummingbird-community/os-minimal`) | **freedesktop-sdk** + **gnome-build-meta** (GNOME OS) |
| Build system | Standard **`Containerfile` + `bootc` + RPMs** (no BuildStream) | **Apache BuildStream 2** (hermetic source graph, no RPM/DNF) |
| Desktop packaging | Separate OCI RPM factory (`utah-packages`) seeded from Fedora dist-git specs, built from verified upstream sources | Custom BuildStream `.bst` elements (e.g., ~28+ Rust `cargo2` elements for COSMIC) |
| Build cache / infra | **GHCR only**: digest-pinned OCI package repo + `Containerfile.kernel` cache image + BuildKit layer cache | Requires a self-hosted BuildStream artifact/source cache server (like `cache.projectbluefin.io`) |
| Mandatory Access Control | **SELinux Enforcing** out of the box (inherited from Hummingbird/Fedora) | **AppArmor** only (no SELinux in freedesktop-sdk) |
| Secure Boot | Currently **off** in pre-alpha (waiting on upstream Fedora/Hummingbird signing; intentionally avoids MOK) | Working (young) custom chain via Fedora's Microsoft-signed shim + **custom MOK key** |
| Kernel & NVIDIA caching | `Containerfile.kernel` builds patched base kernel + OGC kernel + NVIDIA open modules once into a hashed OCI cache image | BuildStream element graph + `oci_append_layer.py` boot layers |
| Current maturity | **Experimental pre-alpha** (builds, boots, installs in QEMU E2E; hardware testing & signing still in progress) | **Alpha** (dated `:stable` builds every couple of weeks; more mature Secure Boot/chunking) |
| Switching from bootc | Supports `bootc switch` (with caveats) or fresh install via `dakota-iso` (`gnome-setup`) | Fresh install only (`dakota-iso`) |

### Why Utahraptor is the better fit for Gelatinous OS

1. **No BuildStream tax:** Standard `Containerfile`s and RPMs are much closer to
   existing Fedora/bootc workflows, and GHCR acts as the entire cache (no
   self-hosted BuildStream artifact server).
2. **Far cheaper COSMIC maintenance:** Fedora already maintains RPM specs for
   `cosmic-desktop` and `cosmic-desktop-apps` in Fedora dist-git. Following
   `utah-packages`, those specs can seed our own OCI RPM factory instead of
   writing and tracking ~28+ `cargo2` BuildStream elements from scratch.
3. **SELinux Enforcing on the work image:** Eliminates the AppArmor compromise
   that Dakota forced.
4. **Path to upstream-signed Secure Boot without MOK:** Once the btrfs fs-verity
   fix lands in Fedora's signed kernel and Hummingbird signing completes, the
   `work` image gets Secure Boot without maintaining a custom MOK chain.
5. **Direct reuse of Universal Blue OCI artifacts:** `COPY --from=` pulls
   `ghcr.io/ublue-os/brew` and `ghcr.io/projectbluefin/common` straight into the
   `Containerfile`.

The main trade-off is maturity: Utah is still pre-alpha and Secure Boot is not
enabled yet. Because this is a plan for a future OS rather than an immediate
daily driver, Utahraptor is the stronger architectural model to follow, with
[cosmic-buildstream.md](cosmic-buildstream.md) kept as the BuildStream fallback.

## Research: how Utahraptor works

### Two-repository split

Utah separates package compilation from OS image assembly, connected by a
digest-pinned OCI image:

| Repository | What it does |
|---|---|
| [`projectbluefin/utah-packages`](https://github.com/projectbluefin/utah-packages) | Compiles the desktop stack (GNOME 51) and missing desktop dependencies from verified upstream sources into a `createrepo_c` OCI image (`ghcr.io/<owner>/utah-packages`). |
| [`projectbluefin/utah`](https://github.com/projectbluefin/utah) | Assembles the bootable OS images (`Containerfile`, `Containerfile.kernel`) and tests them end-to-end in QEMU. |
| [`projectbluefin/dakota-iso`](https://github.com/projectbluefin/dakota-iso) | Shared repo that builds install media (`gnome-setup` raw disk image + ISO) for both Utah and Dakota. |

### How `utah-packages` works

- **Bootstrap from Fedora dist-git, update from upstream:** Fedora dist-git
  seeds the RPM `.spec` files and patches (`Import Rawhide package`), while
  `config/upstream-sources.json` pins verified upstream release archives /
  signed git tags with SHA-512 checksums.
- **Self-caching OCI RPM repo:** The published `utah-packages` OCI image is a
  plain `createrepo_c` repo (signed via GitHub OIDC/Cosign). On rebuilds, CI
  pulls the previous image, skips unchanged packages, and only rebuilds updated
  recipes plus their reverse dependencies.
- **Bind-mounted at image build time:** `Containerfile` mounts the pinned
  package image with `RUN --mount=type=bind,from=packages,...` so the ~4 GB RPM
  repo never enters a committed image layer.

### How `utah` assembles images

1. **Base image:** Starts from
   `quay.io/hummingbird-community/os-minimal:latest@sha256:...` — a minimal,
   hardened, rolling Fedora Hummingbird bootable container base with no desktop
   (and minimal locales/firmware: Utah explicitly adds `glibc-all-langpacks`,
   hardware firmware, and desktop daemons in `packages/utah.toml`).
2. **Kernel cache (`Containerfile.kernel`):** Compiles the patched Fedora kernel
   (currently patched for a btrfs fs-verity fix), the OGC gaming kernel
   (`sched_ext`, `binderfs`), and NVIDIA open kernel modules once into a
   content-hashed OCI image (`ghcr.io/<owner>/utah-kernel-cache:<hash>`). Every
   flavor builds `FROM` that cache image and unpacks prebuilt kernels/modules
   instead of recompiling on every push.
3. **Overlay & Universal Blue reuse:** Pulls `ghcr.io/ublue-os/brew` and
   `ghcr.io/projectbluefin/common` via `COPY --from=`, overlays local
   `system_files/`, and enforces strict layer discipline (folding `RUN` steps,
   declaring per-image `ARG`s late so the expensive package transaction hits the
   layer cache).
4. **Verification & linting:** Enforces package and desktop contracts
   (`verify-rpm-contract.py`, `verify-desktop-contract.py`), cleans build-time
   `/var` and `/boot` residue, and runs `bootc container lint --fatal-warnings`.

## Proposed shape for COSMIC Gelatinous OS

### Repositories

- **`glos-packages` (modeled on `utah-packages`):**
  - Seeds RPM specs from Fedora dist-git for `cosmic-desktop` (session,
    `cosmic-comp`, `cosmic-panel`, `cosmic-applets`, `cosmic-bg`,
    `cosmic-launcher`, `cosmic-app-library`, `cosmic-notifications`,
    `cosmic-osd`, `cosmic-osk`, `cosmic-idle`, `cosmic-workspaces`,
    `cosmic-settings-daemon`, `cosmic-randr`, `cosmic-screenshot`,
    `xdg-desktop-portal-cosmic`, `cosmic-greeter`, `cosmic-settings`,
    `cosmic-files`, `cosmic-icon-theme`, `cosmic-wallpapers`), `greetd`,
    `pop-launcher`, and any missing desktop plumbing not in Hummingbird (e.g.,
    GVFS, Flatpak, UDisks, PipeWire/WirePlumber, hardware firmware).
  - Skips the GNOME 51 stack and GDM entirely.
  - Publishes `ghcr.io/<owner>/glos-packages` as a digest-pinned OCI RPM repo.
  - **Flatpak-first for apps:** Keep `cosmic-edit`, `cosmic-term`,
    `cosmic-player`, and `cosmic-store` as Flatpak candidates if available on
    Flathub / System76's remote, or build them in `glos-packages` if host
    packaging is cleaner.

- **`glos` (modeled on `utah`):**
  - `Containerfile.kernel` builds the kernel cache (standard kernel + OGC kernel
    + NVIDIA open modules for Turing+ / GTX 16xx / RTX 20xx+).
  - One shared COSMIC base stage (Hummingbird `os-minimal` + `glos-packages`
    COSMIC stack + `ublue-os/brew` + `projectbluefin/common` trimmed of
    GNOME-specific recipes + `ujust` + `uupd` + `glibc-all-langpacks` +
    firmware).
  - Three published images layered cleanly with `FROM`:

| Image | Base | Extra layer | Kernel |
|---|---|---|---|
| `glos-work` | common COSMIC base | hardening config | Hummingbird / Fedora standard kernel |
| `glos-gaming` | common COSMIC base | native Steam, 32-bit libs, gamescope, GameMode, MangoHud, controller rules | OGC kernel (from kernel cache) |
| `glos-gaming-nvidia` | `glos-gaming` | NVIDIA userspace, VA-API, container toolkit | OGC kernel + NVIDIA open modules (from kernel cache) |

```mermaid
flowchart LR
  hum[Fedora Hummingbird<br/>os-minimal] --> kcache[Containerfile.kernel<br/>standard + OGC + NVIDIA modules]
  pkgs[glos-packages OCI<br/>COSMIC RPMs bind-mounted] --> base
  kcache --> base[common COSMIC base<br/>COSMIC + brew + ujust]
  base --> work[glos-work<br/>standard kernel + SELinux]
  base --> gaming[glos-gaming<br/>Steam, gamescope + OGC kernel]
  gaming --> gnv[glos-gaming-nvidia<br/>NVIDIA userspace + open modules]
```

## Security hardening (work image)

- **SELinux Enforcing:** Works out of the box on Hummingbird/Utah (installed
  systems run Enforcing). No AppArmor compromise and no custom policy fork.
- **Secure Boot:**
  - In Utah pre-alpha, Secure Boot is currently disabled because Utah rebuilds
    Fedora's kernel with a btrfs fs-verity patch (invalidating Fedora's
    signature) and intentionally avoids custom MOK enrollment while waiting for
    upstream Fedora/Hummingbird signing (`utah` #1225, #1379–#1381).
  - For **`glos-work`**: once that kernel fix lands upstream (or if
    Hummingbird's signed kernel is usable directly), `glos-work` gets
    upstream-signed Secure Boot with **no MOK enrollment**.
  - For **`glos-gaming` / `glos-gaming-nvidia`**: out-of-tree NVIDIA modules and
    the OGC kernel will still require either waiting on upstream signing or
    enrolling a custom MOK key (the same trade-off as Universal Blue today).
- **Other hardening:** Read-only composefs `/usr` via `bootc`, TPM2-bound LUKS2
  disk encryption (installed via `gnome-setup`), `bootc container lint
  --fatal-warnings`, rootless Podman, and Flatpak sandboxing.

## Why not BlueBuild

Even though Hummingbird uses RPMs and `dnf` at build time, Utahraptor's model
relies on patterns BlueBuild is not designed for:

- Digest-pinned multi-stage `Containerfile`s with `RUN --mount=type=bind` for a
  multi-gigabyte OCI RPM factory repo.
- A separate content-hashed `Containerfile.kernel` cache image shared across
  flavors.
- Strict layer discipline and `bootc container lint --fatal-warnings` as part of
  the build itself.

Plain `Containerfile`s (with a `Justfile` and Python contract/validation scripts
like `projectbluefin/utah`) are simpler and more transparent here. The
COSMIC-on-Bazzite setup in this repo remains the low-effort BlueBuild option in
the meantime.

## Unverified and open questions

- **Hummingbird stability & timeline:** Both Fedora Hummingbird and
  `projectbluefin/utah` are still experimental pre-alpha. Re-check readiness
  before starting implementation.
- **Secure Boot timeline:** Track when Utah's btrfs fs-verity fix lands in
  Fedora's signed kernel and when Hummingbird ships signed `systemd-boot` and
  modules (`projectbluefin/utah` #1225, #1379–#1381).
- **COSMIC RPM dependencies on Hummingbird:** Verify which COSMIC runtime deps
  already exist in Hummingbird vs. which must be imported into `glos-packages`
  (especially `greetd`, `pop-launcher`, `accountsservice`, and Xwayland/portal
  pieces).
- **Gaming stack on Hummingbird:** Check how `projectbluefin/utah` packages
  native Steam, 32-bit (`i686`) libraries, and `gamescope` on Hummingbird's
  minimal base.
- **Installer:** `dakota-iso` uses GNOME STF's `gnome-setup` live medium; check
  whether `gnome-setup` works cleanly in a COSMIC live session or if the live
  medium needs a minimal compositor wrapper.

## Sources

- [projectbluefin/utah](https://github.com/projectbluefin/utah): `README.md`,
  `Containerfile`, `Containerfile.kernel`, `config/flavors.json`,
  `packages/utah.toml`, `docs/building.md`
- [projectbluefin/utah-packages](https://github.com/projectbluefin/utah-packages):
  `README.md`
- [Fedora Hummingbird Linux (Fedora Magazine)](https://fedoramagazine.org/fedora-hummingbird-linux-taking-the-hummingbird-model-to-the-full-os/)
- [cosmic-buildstream.md](cosmic-buildstream.md): earlier Dakotaraptor /
  BuildStream research notes
