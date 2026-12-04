#!/usr/bin/env bash
#
# scripts/build-kernel.sh — Build the SM6225 kernel on this machine.
#
# The tree is cloned into staging/kernel/linux and built out of tree into
# staging/kernel/linux/out.  The artifacts the packaging scripts consume are
# copied into staging/kernel/out, which is what build-debs.sh reads.
#
#   bash scripts/build-kernel.sh
#   bash scripts/build-kernel.sh --kernel-branch my-branch
#   bash scripts/build-kernel.sh --kernel-source https://github.com/me/linux.git
#   bash scripts/build-kernel.sh --clean
#
# Two decisions keep a second run cheap:
#
#   * the clone is full, not shallow.  Fetching from it always works, so a
#     branch that moved upstream is picked up on the next run; the first
#     clone is the expensive part and only happens once.
#   * the build directory is kept between runs, so the same `make` only
#     compiles what changed.  It is thrown away in exactly two cases: the
#     branch changed, or --clean was given.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
STAGING="${STAGING:-$ROOT_DIR/staging}"

KERNEL_SOURCE="${KERNEL_SOURCE:-${KERNEL_REPO:-https://gitlab.nura.eco/sm6225-mainline/kernels/linux.git}}"
KERNEL_BRANCH="${KERNEL_BRANCH:-sm6225-tapas}"
CLEAN=0

KERNEL_SRC="$STAGING/kernel/linux"
OUT_DIR="$STAGING/kernel/out"
BUILD_DIR="$KERNEL_SRC/out"

# State that survives between runs, kept beside the tree rather than inside it
# so a copied source directory stays untouched.
STATE_DIR="$STAGING/kernel"
BRANCH_STATE="$STATE_DIR/.kernel-branch"
DEFCONFIG_STATE="$STATE_DIR/.kernel-defconfig.sum"

ARCH=arm64
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"

#
# A wrong branch name used to surface as a fetch or clone error several lines
# into the run, with the URL and a git message and no hint about which name was
# wrong.  Ask the remote first so the failure says exactly what is missing.
#
ensure_remote_branch() {
	local refs

	if ! refs="$(git ls-remote --heads "$KERNEL_SOURCE" \
			"refs/heads/$KERNEL_BRANCH" 2>&1)"; then
		die "cannot reach $KERNEL_SOURCE: $refs"
	fi

	if [ -z "$refs" ]; then
		echo "==> $KERNEL_SOURCE has no branch '$KERNEL_BRANCH'" >&2
		echo "==> branches it does have:" >&2
		git ls-remote --heads "$KERNEL_SOURCE" 2>/dev/null |
			while read -r _ ref; do
				echo "      ${ref#refs/heads/}" >&2
			done
		die "branch '$KERNEL_BRANCH' not found in $KERNEL_SOURCE"
	fi
}

# What a tree has to provide before a build is worth starting: the defconfig
# the packaging expects and the two board descriptions.  A fork that renamed
# or dropped them would otherwise fail minutes later, deep inside dtbs.
REQUIRED_FILES=(
	arch/arm64/configs/sm6225_defconfig
	arch/arm64/boot/dts/qcom/sm6225-xiaomi-tapas.dts
	arch/arm64/boot/dts/qcom/sm6225-xiaomi-topaz.dts
)

die() { echo "build-kernel: $*" >&2; exit 1; }

usage() {
	cat <<'EOF'
usage: build-kernel.sh [--kernel-branch <branch>] [--kernel-source <url>] [--clean]

  --kernel-branch <branch>  branch to build (default: sm6225-tapas)
  --kernel-source <url>     repository to clone or update
                            (default: https://gitlab.nura.eco/sm6225-mainline/kernels/linux.git)
  --kernel <branch>         older spelling of --kernel-branch
  --clean                   remove the build directory before compiling
  -h, --help                this message

The build directory (staging/kernel/linux/out) is kept between runs so only
what changed is recompiled.  It is removed when the branch changes or when
--clean is given.

environment:
  KERNEL_SOURCE  repository (also accepted: KERNEL_REPO)
  KERNEL_BRANCH  branch
  STAGING        staging directory (default: <repo>/staging)
  CROSS_COMPILE  cross prefix (default: aarch64-linux-gnu-)
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
	--kernel | --kernel-branch)
		[ $# -ge 2 ] || die "$1 needs a branch name"
		KERNEL_BRANCH="$2"
		shift 2
		;;
	--kernel=* | --kernel-branch=*)
		KERNEL_BRANCH="${1#*=}"
		shift
		;;
	--kernel-source)
		[ $# -ge 2 ] || die "--kernel-source needs a URL"
		KERNEL_SOURCE="$2"
		shift 2
		;;
	--kernel-source=*)
		KERNEL_SOURCE="${1#*=}"
		shift
		;;
	--clean)
		CLEAN=1
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "build-kernel: unknown argument: $1" >&2
		usage >&2
		exit 1
		;;
	esac
done

case "$KERNEL_BRANCH" in
"" | -*) die "invalid branch name: '$KERNEL_BRANCH'" ;;
*[!A-Za-z0-9._/-]*) die "invalid branch name: '$KERNEL_BRANCH'" ;;
esac

case "$KERNEL_SOURCE" in
"" | -*) die "invalid source: '$KERNEL_SOURCE'" ;;
esac

mkdir -p "$STATE_DIR"

#
# Bring the source tree in.  A directory that is not a git clone is a copy
# somebody put here (the host tree is hundreds of megabytes as a tarball and
# several gigabytes as a clone); use it as it stands instead of overwriting it.
#
if [ -d "$KERNEL_SRC/.git" ]; then
	current_url="$(git -C "$KERNEL_SRC" remote get-url origin 2>/dev/null || true)"
	if [ "$current_url" != "$KERNEL_SOURCE" ]; then
		#
		# Another repository is a different history, not a new remote: the
		# objects here would be useless at best and confusing at worst, so the
		# tree is thrown away and cloned again.  Local work still belongs to
		# its owner, so stop instead of deleting it silently.
		#
		if ! git -C "$KERNEL_SRC" diff --quiet ||
			! git -C "$KERNEL_SRC" diff --cached --quiet; then
			die "$KERNEL_SRC is a clone of $current_url with uncommitted changes; commit or discard them first"
		fi
		echo "==> $KERNEL_SRC is a clone of $current_url, removing it to clone $KERNEL_SOURCE"
		rm -rf "$KERNEL_SRC"
	fi
fi

if [ -d "$KERNEL_SRC/.git" ]; then
	#
	# A tree with local changes is somebody's work in progress.  Stop before
	# touching it rather than checking out or resetting over it.
	#
	if ! git -C "$KERNEL_SRC" diff --quiet ||
		! git -C "$KERNEL_SRC" diff --cached --quiet; then
		die "$KERNEL_SRC has uncommitted changes, commit or discard them first"
	fi

	ensure_remote_branch
	echo "==> Fetching $KERNEL_BRANCH from $KERNEL_SOURCE"
	remote_ref="refs/remotes/origin/$KERNEL_BRANCH"
	git -C "$KERNEL_SRC" fetch --prune origin \
		"+refs/heads/$KERNEL_BRANCH:$remote_ref"

	if git -C "$KERNEL_SRC" show-ref --verify --quiet "refs/heads/$KERNEL_BRANCH"; then
		git -C "$KERNEL_SRC" checkout --quiet "$KERNEL_BRANCH"
	else
		# Newer git refuses --track for a ref that is not a local head; point
		# the new branch at the fetched ref and set the upstream explicitly.
		git -C "$KERNEL_SRC" checkout --quiet -b "$KERNEL_BRANCH" "$remote_ref"
		git -C "$KERNEL_SRC" branch --quiet --set-upstream-to="$remote_ref" \
			"$KERNEL_BRANCH" 2>/dev/null || true
	fi

	# Nothing local was modified above, so resetting only costs the commits
	# that are no longer on the remote.  A plain fast-forward covers the
	# normal case; the reset is for a branch that was force-pushed upstream.
	if ! git -C "$KERNEL_SRC" merge --quiet --ff-only "$remote_ref" 2>/dev/null; then
		echo "==> $KERNEL_BRANCH was rewritten upstream, resetting to the fetched tip"
		git -C "$KERNEL_SRC" reset --quiet --hard "$remote_ref"
	fi
elif [ -d "$KERNEL_SRC" ] &&
	[ -n "$(ls -A "$KERNEL_SRC" 2>/dev/null)" ]; then
	echo "==> Using $KERNEL_SRC as it is (not a git clone)"
else
	ensure_remote_branch
	echo "==> Cloning $KERNEL_SOURCE ($KERNEL_BRANCH, full history; this takes a while)"
	git clone --quiet --branch "$KERNEL_BRANCH" \
		"$KERNEL_SOURCE" "$KERNEL_SRC"
fi

for f in "${REQUIRED_FILES[@]}"; do
	[ -f "$KERNEL_SRC/$f" ] ||
		die "$KERNEL_SRC/$f is missing; $KERNEL_SOURCE ($KERNEL_BRANCH) is not an SM6225 kernel tree"
done

#
# Decide whether the previous build directory may be reused.  A branch change
# makes every object suspect, --clean says so outright; otherwise the tree and
# its objects stay and make does the minimum.
#
prev_branch="$(cat "$BRANCH_STATE" 2>/dev/null || true)"
if [ "$CLEAN" = 1 ]; then
	echo "==> --clean: removing $BUILD_DIR"
	rm -rf "$BUILD_DIR"
elif [ "$prev_branch" != "$KERNEL_BRANCH" ]; then
	if [ -d "$BUILD_DIR" ]; then
		echo "==> Branch is '$KERNEL_BRANCH' (was '$prev_branch'): removing $BUILD_DIR"
		rm -rf "$BUILD_DIR"
	fi
fi
printf '%s\n' "$KERNEL_BRANCH" >"$BRANCH_STATE"

echo "==> Building $(git -C "$KERNEL_SRC" rev-parse --short HEAD 2>/dev/null || echo '(unversioned copy)') on $KERNEL_BRANCH"
cd "$KERNEL_SRC"

# LOCALVERSION= (set but empty) keeps scripts/setlocalversion from appending a
# "+": with the variable unset it calls scm_version --short, which marks any
# commit that is not an annotated tag and any dirty tree with a plus.  The
# release has to be CONFIG_LOCALVERSION alone so the package version and the
# running kernel always agree.
#
# The defconfig is only re-read when its content changed.  kbuild's filechk
# already leaves the generated headers alone when the resulting .config is
# identical, but skipping the call keeps the common case to a no-op.
defconfig_sum="$(sha256sum arch/arm64/configs/sm6225_defconfig | cut -d' ' -f1)"
prev_defconfig_sum="$(cat "$DEFCONFIG_STATE" 2>/dev/null || true)"
if [ -f "$BUILD_DIR/.config" ] && [ "$defconfig_sum" = "$prev_defconfig_sum" ]; then
	make ARCH="$ARCH" O=out -j"$(nproc)" CROSS_COMPILE="$CROSS_COMPILE" \
		LOCALVERSION= olddefconfig
else
	make ARCH="$ARCH" O=out -j"$(nproc)" CROSS_COMPILE="$CROSS_COMPILE" \
		LOCALVERSION= sm6225_defconfig
fi
printf '%s\n' "$defconfig_sum" >"$DEFCONFIG_STATE"

make ARCH="$ARCH" O=out -j"$(nproc)" CROSS_COMPILE="$CROSS_COMPILE" \
	LOCALVERSION= Image.gz dtbs modules

#
# Populate staging/kernel/out.  Everything except .gitkeep is replaced, so a
# stale artifact can never be packaged by accident.
#
echo "==> Copying artifacts to $OUT_DIR"
mkdir -p "$OUT_DIR"
find "$OUT_DIR" -mindepth 1 -maxdepth 1 ! -name .gitkeep -exec rm -rf {} +

cp out/arch/arm64/boot/Image "$OUT_DIR/Image"
cp out/arch/arm64/boot/dts/qcom/sm6225-xiaomi-tapas.dtb "$OUT_DIR/sm6225-xiaomi-tapas.dtb"
cp out/arch/arm64/boot/dts/qcom/sm6225-xiaomi-topaz.dtb "$OUT_DIR/sm6225-xiaomi-topaz.dtb"
cp out/.config "$OUT_DIR/sm6225_defconfig"

echo "==> Installing modules"
rm -rf out/tmp_mod
mkdir -p out/tmp_mod
make ARCH="$ARCH" O=out CROSS_COMPILE="$CROSS_COMPILE" LOCALVERSION= \
	INSTALL_MOD_PATH=tmp_mod modules_install >/dev/null

echo "==> Creating modules.tar.gz"
tar -czf "$OUT_DIR/modules.tar.gz" -C out/tmp_mod lib/modules/

echo "Done! Artifacts: $OUT_DIR/{Image,sm6225-xiaomi-tapas.dtb,sm6225-xiaomi-topaz.dtb,sm6225_defconfig,modules.tar.gz}"
