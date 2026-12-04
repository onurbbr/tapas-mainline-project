#!/usr/bin/env bash
#
# build.sh — Tapas build pipeline entry point.
#
# Usage:
#   ./build.sh [all|kernel|debs|image|deps|clean] [options]
#
#   all    : deps → kernel → debs → image   (full build)
#   kernel : build the kernel only          (staging/kernel/)
#   debs   : package only                   (staging/ must be ready)
#   image  : image only                     (debs/ must be ready)
#   deps   : install the packages the other stages need
#   clean  : remove the products of an earlier run, build nothing
#
# Options:
#   --kernel-branch NAME   branch to build          (default: sm6225-tapas)
#   --kernel-source URL    repository to build from (default: the project's GitLab)
#   --clean                drop the kernel build directory before compiling
#   --user NAME            account created in the image    (default: user)
#   --password PASS        password for that account       (default: 0000)
#
# Each stage removes the products it is about to write first, so a rebuilt
# kernel cannot be mixed with packages or an image left over from the last one.
# The kernel's own build directory is *not* part of that: it is kept between
# runs so only what changed is recompiled, and dropped only when the branch
# changes or --clean is given.
#
#   staging/{firmware,device} are inputs and are never touched.
#
# Directory layout (relative to this file):
#   staging/
#     kernel/
#       linux/      ← kernel source (clone or a copy), built into linux/out
#       out/        ← Image, both board DTBs, sm6225_defconfig, modules.tar.gz
#     firmware/     ← populated manually, not touched by scripts
#     device/       ← populated manually, not touched by scripts
#   debs/           ← build-debs.sh writes here
#   debian.img      ← build-image.sh writes here
#   debian-sparse.img ← sparse copy produced by build-image.sh
#   scripts/
#     build-kernel.sh
#     build-debs.sh
#     build-image.sh
#
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ROOT_DIR

SCRIPTS="$ROOT_DIR/scripts"

# Account created inside the image. The values are checked here rather than
# deep inside the image build, so a typo fails in a second instead of after a
# full debootstrap run. Both can also come from the environment, which is what
# the image stage picks up when it is run on its own.
TAPAS_USER="${TAPAS_USER:-user}"
TAPAS_PASSWORD="${TAPAS_PASSWORD:-0000}"

# Where the kernel comes from. Both are passed straight to build-kernel.sh, so
# a fork is a change of URL rather than an edit of a script.
KERNEL_BRANCH="${KERNEL_BRANCH:-sm6225-tapas}"
KERNEL_SOURCE="${KERNEL_SOURCE:-https://gitlab.nura.eco/sm6225-mainline/kernels/linux.git}"
KERNEL_CLEAN=0

log()  { echo ""; echo "==> [build.sh] $*"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage:
  ./build.sh [all|kernel|debs|image|deps|clean] [options]

  all    : deps → kernel → debs → image   (full build)
  kernel : build the kernel only          (staging/kernel/)
  debs   : package only                   (staging/ must be ready)
  image  : image only                     (debs/ must be ready)
  deps   : install the packages the other stages need
  clean  : remove the products of an earlier run, build nothing

  --kernel-branch NAME   branch to build          (default: sm6225-tapas)
  --kernel-source URL    repository to build from (default: the project's GitLab)
  --clean                drop the kernel build directory before compiling
  --user NAME            account created in the image    (default: user)
  --password PASS        password for that account       (default: 0000)

The kernel stage keeps staging/kernel/linux/out between runs, so a second build
only recompiles what changed.  The directory is dropped when the branch changes
or when --clean is given; without either, the existing objects are reused as
they are.

The source can be any tree that carries arch/arm64/configs/sm6225_defconfig,
sm6225-xiaomi-tapas.dts and sm6225-xiaomi-topaz.dts; the build refuses to start
without them, which catches a fork that renamed its board files:

  ./build.sh kernel --kernel-source https://github.com/me/linux.git \
                    --kernel-branch my-tapas

The debs stage drops the .deb files and the unpacked package trees an earlier
run left in debs/ and staging/pkg-*, the image stage drops debian.img and
debian-sparse.img. That matters when the kernel version changes, because
build-image.sh installs every .deb it finds in debs/ and an old kernel package
would otherwise be installed next to the new one.

The image stage needs root. sudo filters the environment it is called with, so
pass the credentials as arguments and not in front of it:

  sudo ./build.sh --user onur --password 1234

When only the image is rebuilt, the stage reads the same values from the
environment:

  sudo TAPAS_USER=onur TAPAS_PASSWORD=1234 bash scripts/build-image.sh
EOF
}

# The name goes straight to useradd, and the password to chpasswd, which reads
# user:password pairs and splits on the first ':'; keep both within what those
# tools accept instead of letting them fail halfway through the build.
validate_credentials() {
    printf '%s' "$TAPAS_USER" \
        | LC_ALL=C grep -qxE '[a-z_][a-z0-9_.-]{0,31}' \
        || die "invalid user name '$TAPAS_USER': lowercase letters, digits, '_', '-' or '.', starting with a letter or '_', at most 32 characters"
    [ -n "$TAPAS_PASSWORD" ] || die "the password must not be empty"
    case "$TAPAS_PASSWORD" in
        *:*)     die "the password must not contain ':'" ;;
        *$'\n'*) die "the password must not contain a newline" ;;
    esac
}

# Both clean-ups refuse to run while the previous image is still in use, so an
# interrupted image build has to be unwound by hand instead of being papered
# over: deleting a mounted image would corrupt the mount.
guard_image_in_use() {
    if [ -e "$ROOT_DIR/debian.img" ] \
        && losetup -j "$ROOT_DIR/debian.img" 2>/dev/null | grep -q .; then
        die "debian.img is attached to a loop device; detach it or reboot first"
    fi
    if mountpoint -q "$ROOT_DIR/mnt"; then
        die "$ROOT_DIR/mnt is still mounted; run: sudo umount -R $ROOT_DIR/mnt"
    fi
}

# Packages of an earlier run. Kept apart from the image products because the
# debs stage must not throw away an image someone is about to boot.
clean_debs() {
    local removed=0 f
    for f in "$ROOT_DIR"/debs/*.deb; do
        [ -e "$f" ] || continue
        log "removing stale package: ${f#$ROOT_DIR/}"
        rm -f "$f"
        removed=$((removed + 1))
    done
    for f in "$ROOT_DIR"/staging/pkg-*; do
        [ -d "$f" ] || continue
        log "removing leftover package tree: ${f#$ROOT_DIR/}"
        rm -rf "$f"
        removed=$((removed + 1))
    done
    log "packages cleaned ($removed item(s) removed)"
}

clean_image() {
    local removed=0 f
    guard_image_in_use
    for f in "$ROOT_DIR/debian.img" "$ROOT_DIR/debian-sparse.img"; do
        [ -e "$f" ] || continue
        log "removing previous image: ${f#$ROOT_DIR/}"
        rm -f "$f"
        removed=$((removed + 1))
    done
    # mnt/ is the mount point and chroot of the image stage; anything in it
    # comes from a run that did not finish.
    if [ -d "$ROOT_DIR/mnt" ] && [ -n "$(ls -A "$ROOT_DIR/mnt" 2>/dev/null)" ]; then
        log "emptying leftover chroot: mnt/"
        rm -rf "${ROOT_DIR:?}/mnt"
        mkdir -p "$ROOT_DIR/mnt"
        removed=$((removed + 1))
    fi
    log "image cleaned ($removed item(s) removed)"
}

# The artifacts the packaging reads. The kernel's own build directory lives in
# staging/kernel/linux/out and is deliberately left alone: it is what makes the
# next kernel build fast.
clean_kernel_artifacts() {
    local out="$ROOT_DIR/staging/kernel/out" f
    [ -d "$out" ] || return 0
    for f in "$out"/*; do
        [ -e "$f" ] || continue
        log "removing kernel artifact: ${f#$ROOT_DIR/}"
        rm -rf "$f"
    done
}

run_kernel() {
    log "Stage 1/3: building the kernel ($KERNEL_BRANCH)"
    local args=(--kernel-branch "$KERNEL_BRANCH" --kernel-source "$KERNEL_SOURCE")
    [ "$KERNEL_CLEAN" = 1 ] && args+=(--clean)
    bash "$SCRIPTS/build-kernel.sh" "${args[@]}"
}

run_debs() {
    log "Stage 2/3: building .deb packages"
    clean_debs
    bash "$SCRIPTS/build-debs.sh" "${DEB_TARGET:-all}"
}

# Packages the three build stages need.  Kept as one list because a missing
# entry only shows up deep inside a build: a kernel without libssl-dev fails
# after the defconfig, an image without qemu-aarch64 fails at the second
# debootstrap stage, and a .deb without dpkg-dev fails at the very end.
#
#   kernel  : build-essential (make, gcc), bison, flex, bc, libssl-dev,
#             libelf-dev, gcc-aarch64-linux-gnu, git (build-kernel.sh clones)
#   debs    : dpkg-dev (dpkg-deb), tar, gzip, xz-utils, zstd, coreutils
#   image   : debootstrap, qemu-user-static (aarch64 binfmt), e2fsprogs
#             (mkfs.ext4, tune2fs), util-linux (losetup, mount), coreutils
#             (chroot), sudo is assumed since the stage requires root
DEPS=(
    build-essential bison flex bc libssl-dev libelf-dev
    gcc-aarch64-linux-gnu git
    dpkg-dev tar gzip xz-utils zstd coreutils
    debootstrap qemu-user-static e2fsprogs util-linux
)

# Command each package is responsible for, so a missing tool is reported by
# name instead of only by package.
deps_missing() {
    local missing=() c
    # debootstrap, mkfs.ext4, tune2fs, losetup and chroot live in /usr/sbin
    # and /sbin, which are not on the PATH of a normal user on Debian.  Look
    # there too, otherwise a freshly installed tool still reads as missing.
    local path="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    for c in make gcc bison flex bc openssl aarch64-linux-gnu-gcc git \
             dpkg-deb tar gzip xz zstd debootstrap \
             mkfs.ext4 tune2fs losetup chroot; do
        PATH="$path" command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done

    # Debian no longer ships qemu-aarch64-static: qemu-user-binfmt registers
    # the system emulator under /usr/bin/qemu-aarch64 and hooks it into the
    # kernel through binfmt_misc.  What the image stage needs is that
    # registration, not a specially named binary.
    if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
        PATH="$path" command -v qemu-aarch64 >/dev/null 2>&1 \
            || missing+=("qemu-aarch64")
    fi

    printf '%s\n' "${missing[@]}"
}

run_deps() {
    log "Installing build dependencies"

    local missing
    missing="$(deps_missing)"
    if [ -z "$missing" ]; then
        log "nothing to do, every required command is already present"
        return 0
    fi

    local sudo=""
    if [ "$(id -u)" -ne 0 ]; then
        command -v sudo >/dev/null 2>&1 \
            || die "not root and sudo is missing; install these by hand: ${DEPS[*]}"
        sudo="sudo"
    fi

    log "missing commands: $(echo "$missing" | tr '\n' ' ')"
    $sudo apt-get update
    DEBIAN_FRONTEND=noninteractive $sudo apt-get install -y --no-install-recommends "${DEPS[@]}"

    # qemu-user-static ships the binfmt handler but the registration can be
    # absent on a container; without it debootstrap's second stage cannot run
    # an aarch64 binary on this x86_64 host.
    if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
        log "registering the aarch64 binfmt handler"
        $sudo update-binfmts --enable qemu-aarch64 2>/dev/null || true
        if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
            log "WARNING: qemu-aarch64 binfmt is still not registered; the image stage will fail at the second debootstrap stage"
        fi
    fi

    missing="$(deps_missing)"
    [ -z "$missing" ] || die "still missing after install: $(echo "$missing" | tr '\n' ' ')"
    log "dependencies installed"
}

run_image() {
    log "Stage 3/3: building debian.img as $TAPAS_USER"
    if [ "$(id -u)" -ne 0 ]; then
        die "The image stage requires root. Run: sudo ./build.sh image (or sudo ./build.sh all)"
    fi
    clean_image
    bash "$SCRIPTS/build-image.sh"
}

target=""
while [ $# -gt 0 ]; do
    case "$1" in
        --user)
            [ $# -ge 2 ] || die "--user needs a value"
            TAPAS_USER="$2"
            shift 2
            ;;
        --user=*)          TAPAS_USER="${1#*=}"; shift ;;
        --password)
            [ $# -ge 2 ] || die "--password needs a value"
            TAPAS_PASSWORD="$2"
            shift 2
            ;;
        --password=*)      TAPAS_PASSWORD="${1#*=}"; shift ;;
        --kernel-branch)
            [ $# -ge 2 ] || die "--kernel-branch needs a value"
            KERNEL_BRANCH="$2"
            shift 2
            ;;
        --kernel-branch=*) KERNEL_BRANCH="${1#*=}"; shift ;;
        --kernel-source)
            [ $# -ge 2 ] || die "--kernel-source needs a value"
            KERNEL_SOURCE="$2"
            shift 2
            ;;
        --kernel-source=*) KERNEL_SOURCE="${1#*=}"; shift ;;
        --clean)           KERNEL_CLEAN=1; shift ;;
        -h|--help|help) usage; exit 0 ;;
        -*) die "unknown option: $1" ;;
        *)
            [ -z "$target" ] || die "more than one target given: '$target' and '$1'"
            target="$1"
            shift
            ;;
    esac
done
target="${target:-all}"

validate_credentials
export TAPAS_USER TAPAS_PASSWORD

case "$target" in
    all)
        run_deps
        run_kernel
        run_debs
        run_image
        ;;
    kernel) run_kernel ;;
    deps)   run_deps   ;;
    debs)   run_debs   ;;
    image)  run_image  ;;
    clean)
        clean_debs
        clean_image
        clean_kernel_artifacts
        ;;
    *) die "unknown target: $target (all|kernel|debs|image|deps|clean)" ;;
esac

log "All done."
