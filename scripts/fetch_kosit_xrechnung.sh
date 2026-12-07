#!/usr/bin/env bash
# Downloads the KoSIT XRechnung schematron release into tools/kosit-xrechnung/
# (gitignored), pinned to the release the vendored schematron in
# test/fixtures/schematron/xrechnung/ was copied from, and checked against its
# SHA-256. Only scripts/refresh_oracle.exs needs it: the reference XSLTs live
# there.
set -euo pipefail

TAG="${KOSIT_XRECHNUNG_TAG:-v2.6.0}"
ASSET="${KOSIT_XRECHNUNG_ASSET:-xrechnung-3.0.2-schematron-2.6.0.zip}"
SHA256="${KOSIT_XRECHNUNG_SHA256:-ca5e07afd04e72cd283d581590ffff3a15f4aac9d2f40c993345d78e67ea22b4}"
DEST="${KOSIT_XRECHNUNG_DEST:-tools/kosit-xrechnung}"
URL="https://github.com/itplr-kosit/xrechnung-schematron/releases/download/$TAG/$ASSET"

zip="$(mktemp -d)/$ASSET"
curl -fsSL -o "$zip" "$URL"

actual="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
if [ "$actual" != "$SHA256" ]; then
  echo "$ASSET: SHA-256 $actual, expected $SHA256" >&2
  exit 1
fi

rm -rf "$DEST"
mkdir -p "$DEST"
unzip -q "$zip" -d "$DEST"
rm -f "$zip"

echo "KoSIT XRechnung schematron $TAG in $DEST"
