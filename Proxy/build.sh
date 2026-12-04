#!/bin/bash
set -euo pipefail
[[ "$PLATFORM_NAME" == macosx ]] || exit 0
# Scheme pre-actions can inherit the unresolved SDKROOT=auto.
# Xcode exports deployment targets for every SDK. Clang (including cgo)
# must see only the macOS target; preserve any CI deployment override.
for key in $(compgen -e); do
    case "$key" in
        MACOSX_DEPLOYMENT_TARGET) ;;
        *_DEPLOYMENT_TARGET) unset "$key" ;;
    esac
done
unset SDKROOT
SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export SDKROOT
out="$BUILD_DIR/SmotriProxy"
mkdir -p "$out"
work=$(mktemp -d "$out/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'echo "error: Embedded Xray build failed. See Smotri Build pre-action log." >&2' ERR
cd "$work"
cp "$SRCROOT/Proxy/"{main.go,media.go,media_test.go,go.mod,go.sum} .
export GOENV=off GOWORK=off GOTOOLCHAIN=local GOFLAGS='' GOOS=darwin CGO_ENABLED=1
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
unset GOROOT GOPRIVATE GONOSUMDB GONOPROXY
host=$(uname -m)
[[ "$host" != x86_64 ]] || host=amd64
export GOROOT="$out/go126-$host"
if [[ ! -x "$GOROOT/bin/go" ]]; then
    curl -fsSL --retry 3 'https://go.dev/dl/?mode=json&include=all' -o releases.json
    /usr/bin/perl -MJSON::PP - "$host" <<'PERL' > release
use strict;
use warnings;
my $arch = shift;
open my $in, '<', 'releases.json' or die $!;
local $/;
for my $r (@{decode_json(<$in>)}) {
    next unless $r->{stable} && $r->{version} =~ /\Ago1\.26\.\d+\z/;
    for my $f (@{$r->{files}}) {
        next unless $f->{os} eq 'darwin' && $f->{arch} eq $arch && $f->{kind} eq 'archive';
        my $name = "$r->{version}.darwin-$arch.tar.gz";
        die "Invalid Go archive metadata\n" unless $f->{filename} eq $name && $f->{sha256} =~ /\A[0-9a-f]{64}\z/;
        print "$name $f->{sha256}\n";
        exit 0;
    }
}
die "No matching Go release\n";
PERL
    read -r name digest < release
    curl -fsSL --retry 3 "https://go.dev/dl/$name" -o go.tar.gz
    echo "$digest  go.tar.gz" | shasum -a 256 -c -
    tar xzf go.tar.gz
    /usr/bin/perl -e 'rename("go", $ENV{GOROOT}) or exit 1' || test -x "$GOROOT/bin/go"
fi
export CC=clang
"$GOROOT/bin/go" test -mod=mod media.go media_test.go
for arch in arm64 amd64; do
    GOARCH=$arch "$GOROOT/bin/go" build -trimpath -mod=mod -buildmode=c-archive -o "$arch.a" .
done
xcrun lipo -create arm64.a amd64.a -output universal.a
xcrun clang "$SRCROOT/Proxy/smoke.c" universal.a -lresolv -framework CoreFoundation -framework Security -framework SystemConfiguration -o smoke
./smoke
mv universal.a "$out/libSmotriXray.a"
