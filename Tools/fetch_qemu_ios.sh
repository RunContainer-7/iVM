#!/bin/sh
# Stages the QEMU engine that iVM's x86 spike loads, from UTM SE's public IPA.
#
# QEMU is not compiled here. UTM SE ships the same fork built for iOS as a
# framework, and the spike needs exactly that binary. Pinning the release and
# its SHA-256 means a changed upstream build cannot silently enter an IPA.
#
# QEMU is GPLv2. The staged directory is a combined GPLv2 work: the notice
# written below travels inside the app. Vendor/QEMU is ignored by git; this
# script is how a build recreates it.
set -eu

VERSION="5.0.9-2"
IPA_URL="https://github.com/utmapp/UTM/releases/download/v${VERSION}/UTM-SE.ipa"
IPA_SHA256="cb640d26b6edf710ef2469c05d88b3a19225ff3a3169fa7a966bd2031fe10330"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/QEMU"
CACHE="${IVM_QEMU_CACHE:-$ROOT/Vendor/.cache}"
IPA="$CACHE/UTM-SE-${VERSION}.ipa"
APP="Payload/UTM SE.app"

# The transitive Mach-O closure of qemu-x86_64-softmmu.framework in this
# release, computed from the LC_LOAD_DYLIB commands. Copying the whole UTM
# Frameworks folder would drag in every guest architecture.
FRAMEWORKS="
qemu-x86_64-softmmu
pixman-1.0
jpeg.62
epoxy.0
gio-2.0.0
gobject-2.0.0
glib-2.0.0
gmodule-2.0.0
intl.8
iconv.2
ffi.8
zstd.1
slirp.0
spice-server.1
ssl.1.1
crypto.1.1
opus.0
gstreamer-1.0.0
gstapp-1.0.0
gstbase-1.0.0
virglrenderer.1
vulkan.1
"

# Firmware and data qemu-system-x86_64 needs for a q35 PC. The edk2 files are
# the UEFI firmware the test screen loads through pflash.
QEMU_FILES="
bios-256k.bin
bios.bin
vgabios-stdvga.bin
vgabios-vmware.bin
kvmvapic.bin
pxe-e1000.rom
efi-e1000.rom
edk2-x86_64-code.fd
edk2-i386-vars.fd
"

if [ -f "$DEST/.ready" ]; then
    echo "QEMU engine already staged in $DEST"
    exit 0
fi

mkdir -p "$CACHE"
if [ ! -f "$IPA" ]; then
    echo "Downloading UTM SE $VERSION for its QEMU engine..."
    curl -fL --retry 3 --retry-delay 5 -o "$IPA.part" "$IPA_URL"
    mv "$IPA.part" "$IPA"
fi

if command -v shasum >/dev/null 2>&1; then
    ACTUAL="$(shasum -a 256 "$IPA" | awk '{print $1}')"
else
    ACTUAL="$(sha256sum "$IPA" | awk '{print $1}')"
fi
if [ "$ACTUAL" != "$IPA_SHA256" ]; then
    echo "checksum mismatch for $IPA" >&2
    echo "expected $IPA_SHA256" >&2
    echo "actual   $ACTUAL" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$DEST/Frameworks" "$DEST/qemu"

for framework in $FRAMEWORKS; do
    unzip -q -o "$IPA" "$APP/Frameworks/$framework.framework/*" -d "$TMP"
    if [ ! -d "$TMP/$APP/Frameworks/$framework.framework" ]; then
        echo "missing $framework.framework in UTM-SE.ipa" >&2
        exit 1
    fi
    cp -R "$TMP/$APP/Frameworks/$framework.framework" "$DEST/Frameworks/"
done

for framework in $FRAMEWORKS; do
    if [ ! -f "$DEST/Frameworks/$framework.framework/$framework" ]; then
        echo "missing binary for $framework.framework" >&2
        exit 1
    fi
done

for file in $QEMU_FILES; do
    if unzip -q -o "$IPA" "$APP/qemu/$file" -d "$TMP" 2>/dev/null; then
        cp "$TMP/$APP/qemu/$file" "$DEST/qemu/"
    else
        echo "warning: $file is not in this UTM release" >&2
    fi
done

unzip -q -o "$IPA" "$APP/qemu/keymaps/*" -d "$TMP"
cp -R "$TMP/$APP/qemu/keymaps" "$DEST/qemu/"

for file in bios-256k.bin vgabios-stdvga.bin edk2-x86_64-code.fd edk2-i386-vars.fd; do
    if [ ! -f "$DEST/qemu/$file" ]; then
        echo "missing q35 firmware $file" >&2
        exit 1
    fi
done

# The staged binaries are re-signed by the sideloading tool; UTM's signatures
# no longer match once the framework sits in another bundle.
find "$DEST/Frameworks" -name "_CodeSignature" -type d -exec rm -rf {} +

cat > "$DEST/QEMU-NOTICE.txt" <<'NOTICE'
iVM x86 engine spike
====================

This build embeds QEMU, the emulator UTM uses, taken unmodified from the
UTM SE iOS build.

  QEMU source:  https://github.com/utmapp/qemu (qemu-10.0.12-utm)
  UTM source:   https://github.com/utmapp/UTM
  UTM release:  https://github.com/utmapp/UTM/releases/tag/v5.0.9-2

QEMU is free software under the GNU General Public License, version 2.
The combined binary that includes QEMU is distributed under GPLv2. The
full license text is in COPYING-QEMU next to this notice.

Firmware shipped with QEMU comes from the same source trees: SeaBIOS and
the standard VGA BIOS (LGPLv3), and edk2 (BSD-2-Clause). Their licenses,
and the licenses of the other embedded frameworks, are listed in
THIRD-PARTY-NOTICES.txt; COPYING.LESSER and COPYING-GPL-3.0 carry the
LGPLv3 and GPLv3 texts.

The 22 frameworks are UTM's builds. Their original signatures are removed
so the installing signer can re-sign every Mach-O; a signer that only
signs the main app will fail to load QEMU.

iVM's own source remains under the MIT license. This spike is a test build,
not a release.
NOTICE

for legal in GPL-2.0.txt GPL-3.0.txt LGPL-3.0.txt THIRD-PARTY-NOTICES.txt; do
    if [ ! -f "$ROOT/Tools/$legal" ]; then
        echo "missing Tools/$legal" >&2
        exit 1
    fi
done
cp "$ROOT/Tools/GPL-2.0.txt" "$DEST/COPYING-QEMU"
cp "$ROOT/Tools/GPL-3.0.txt" "$DEST/COPYING-GPL-3.0"
cp "$ROOT/Tools/LGPL-3.0.txt" "$DEST/COPYING.LESSER"
cp "$ROOT/Tools/THIRD-PARTY-NOTICES.txt" "$DEST/THIRD-PARTY-NOTICES.txt"

touch "$DEST/.ready"
du -sh "$DEST"
