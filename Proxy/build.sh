#!/bin/bash
set -euo pipefail
[[ "$PLATFORM_NAME" == macosx ]] || exit 0
out="$BUILD_DIR/SmotriProxy"
mkdir -p "$out"
work=$(mktemp -d "$out/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'echo "error: Embedded Xray build failed. See Smotri Build pre-action log." >&2' ERR
cd "$work"
cp "$SRCROOT/Proxy/"{main.go,go.mod,go.sum} .
export GOENV=off GOWORK=off GOTOOLCHAIN=local GOFLAGS='' GOOS=darwin CGO_ENABLED=1
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
unset GOROOT GOPRIVATE GONOSUMDB GONOPROXY
host=$(uname -m)
[[ "$host" != x86_64 ]] || host=amd64
export GOROOT="$out/go126-$host"
if [[ ! -x "$GOROOT/bin/go" ]]; then
    curl -fsSL --retry 3 'https://go.dev/dl/?mode=json&include=all' -o releases.json
    /usr/bin/python3 - "$host" <<'PY' > release
import json, sys
for release in json.load(open("releases.json")):
    if release["stable"] and release["version"].startswith("go1.26."):
        for f in release["files"]:
            if (f["os"], f["arch"], f["kind"]) == ("darwin", sys.argv[1], "archive"):
                print(f["filename"], f["sha256"])
                sys.exit(0)
sys.exit("No matching Go release")
PY
    read -r name digest < release
    curl -fsSL --retry 3 "https://go.dev/dl/$name" -o go.tar.gz
    echo "$digest  go.tar.gz" | shasum -a 256 -c -
    tar xzf go.tar.gz
    /usr/bin/python3 -c 'import os; os.rename("go", os.environ["GOROOT"])' || test -x "$GOROOT/bin/go"
fi
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export CC=clang
for arch in arm64 amd64; do
    GOARCH=$arch "$GOROOT/bin/go" build -trimpath -mod=mod -buildmode=c-archive -o "$arch.a" .
done
xcrun lipo -create arm64.a amd64.a -output universal.a
xcrun clang "$SRCROOT/Proxy/smoke.c" universal.a -lresolv -framework CoreFoundation -framework Security -framework SystemConfiguration -o smoke
./smoke
mv universal.a "$out/libSmotriXray.a"
