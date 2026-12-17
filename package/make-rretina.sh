#!/bin/sh
# Builds dist/rretina-<version>-<revision>-<arch>.hpkg from dist/<arch>/
# (app_server, libtracker.so, Screen, virtio_gpu, rretina_resize), using
# the Linux-hosted package tool of a Haiku build tree in a container.
#
#   package/make-rretina.sh <arch> <haiku version the binaries were built for>
#   e.g. package/make-rretina.sh arm64 r1~beta6_hrev60071_15_dirty
#
# The files go where the haiku package has its own. packagefs shows, for a
# path more than one package provides, a system package's file over another
# package's, and among system packages the newest one; so rretina is a system
# package and its files are stamped now. Removing it brings the haiku
# package's files back by itself, and a later haiku package (newer files)
# would win over rretina's. The binaries use private interfaces of libbe and
# app_server, so the package requires exactly that haiku version.
#
# The four replaced files keep the attributes of the haiku package's own (app
# signature, type, icon): they are extracted from that package in the
# container and the new contents written into them.
#
#   CONTAINER  default haiku-builder
#   GEN        default /root/renku-arm64-work/generated.arm64 (package tool)
#   BASE       haiku package of <arch> in the container,
#              default /root/rretina-base/haiku-<arch>.hpkg
#   VERSION    default 1.0.0, REVISION default 1
set -e
ARCH="${1:?arch}"
HAIKU_VERSION="${2:?haiku version}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
CONTAINER="${CONTAINER:-haiku-builder}"
GEN="${GEN:-/root/renku-arm64-work/generated.arm64}"
BASE="${BASE:-/root/rretina-base/haiku-$ARCH.hpkg}"
VERSION="${VERSION:-1.0.0}"
REVISION="${REVISION:-1}"
NAME="rretina-$VERSION-$REVISION-$ARCH.hpkg"
# pkgman.rainygirl.com's arm64 repository is "RENKU Apps", and package_repo
# refuses a package from another vendor
case "$ARCH" in
arm64) VENDOR="RENKU"; PACKAGER="RENKU <renku@localhost>" ;;
*) VENDOR="rainygirl"; PACKAGER="rainygirl <rainygirl@localhost>" ;;
esac

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/new" "$STAGE/documentation/packages/rretina"
cp "$HERE/dist/$ARCH/app_server" "$HERE/dist/$ARCH/libtracker.so" \
	"$HERE/dist/$ARCH/Screen" "$HERE/dist/$ARCH/virtio_gpu" \
	"$HERE/dist/$ARCH/rretina_resize" "$STAGE/new/"
cp "$HERE/resize/user_launch" "$STAGE/new/user_launch"
cp "$HERE/README.md" "$STAGE/documentation/packages/rretina/"
cp -R "$HERE/patches" "$STAGE/documentation/packages/rretina/"

cat > "$STAGE/PackageInfo" <<INFO
name			rretina
version			$VERSION-$REVISION
architecture	$ARCH
summary			"R Retina: HiDPI scaling for RenkuOS"
description		"Picks the user interface scale from the display's pixel density (EDID) instead of the resolution alone, keeps desktop icons on their grid when the scale changes, adds a UI scale choice (Automatic, 100%, 150%, 200%) to the Screen preferences, and on QEMU's virtio-gpu follows the size of the host window (resized or full screen, sharp on a Retina Mac at 200%). Replaces app_server, libtracker, Screen and the virtio_gpu driver of $HAIKU_VERSION while installed; reboot after installing or removing it."
packager		"$PACKAGER"
vendor			"$VENDOR"
licenses		{ "MIT" }
copyrights		{ "2001-2026 Haiku, Inc. et al" "2026 rainygirl" }
provides		{ rretina = $VERSION }
requires		{ haiku == $HAIKU_VERSION }
flags			{ system_package }
INFO

( cd "$STAGE" && COPYFILE_DISABLE=1 tar --no-xattrs -cf - . ) \
	| docker exec -i "$CONTAINER" sh -c "
		set -e
		W=/tmp/rretina-\$\$; rm -rf \$W; mkdir -p \$W/in \$W/s && cd \$W/in && tar xf - 2>/dev/null
		# The build tools keep attributes in one store keyed by inode number,
		# so files of other runs leave attributes behind for whatever reuses
		# their inodes. Use a private copy of the tools' libraries, made for
		# this run, whose libroot_build.so names an empty directory of the
		# run instead (a path of the same length).
		mkdir \$W/lib && cp $GEN/objects/linux/lib/*.so \$W/lib/
		old=\$(grep -ao '/[[:alnum:]/._-]*/attributes' \$W/lib/libroot_build.so | head -1)
		new=\$W/a; while [ \${#new} -lt \${#old} ]; do new=\${new}a; done
		[ -n \"\$old\" ] && [ \${#new} -eq \${#old} ] || { echo \"cannot redirect \$old\" >&2; exit 1; }
		OLD_DB=\$old NEW_DB=\$new perl -0777 -pi -e 's/\\Q\$ENV{OLD_DB}\\E\\0/\$ENV{NEW_DB}\\0/' \$W/lib/libroot_build.so
		grep -q \$new \$W/lib/libroot_build.so && mkdir \$new
		export LD_LIBRARY_PATH=\$W/lib
		P=$GEN/objects/linux/arm64/release/tools/package/package
		VG=add-ons/kernel/drivers/graphics/virtio_gpu
		\$P extract -C \$W/s $BASE servers/app_server lib/libtracker.so \
			preferences/Screen \$VG >&2
		cd \$W/s
		cat \$W/in/new/app_server > servers/app_server
		cat \$W/in/new/libtracker.so > lib/libtracker.so
		cat \$W/in/new/Screen > preferences/Screen
		cat \$W/in/new/virtio_gpu > \$VG
		mkdir -p bin data/user_launch
		cp \$W/in/new/rretina_resize bin/rretina_resize
		chmod 755 bin/rretina_resize
		cp \$W/in/new/user_launch data/user_launch/rretina
		touch servers/app_server lib/libtracker.so preferences/Screen \$VG
		cp -R \$W/in/documentation .
		cp \$W/in/PackageInfo .PackageInfo
		\$P create -z zlib -C \$W/s \$W/out.hpkg >&2
		# file attributes only on the four files that keep the haiku
		# package's (signature, type, icon)
		if \$P list -a \$W/out.hpkg | awk '/^ *</ { if (e !~ /^ *(app_server|libtracker\\.so|Screen|virtio_gpu) +[0-9]/) bad = 1; next } { e = \$0 } END { exit !bad }'; then
			echo 'file attributes outside the four replaced files:' >&2
			\$P list -a \$W/out.hpkg | grep -B1 '^ *<' >&2; rm -rf \$W; exit 1
		fi
		cat \$W/out.hpkg; rm -rf \$W" > "$HERE/dist/$NAME"
ls -la "$HERE/dist/$NAME"
