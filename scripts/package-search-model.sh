#!/usr/bin/env bash
#
# The search model's App Store asset pack: fetch the published files, package
# them, upload the pack, and ask how it stands.
#
#   scripts/package-search-model.sh fetch     the nine files, from the GitHub Release, checked
#   scripts/package-search-model.sh package   .build/search-model/<tag>.aar, with Apple's ba-package
#   scripts/package-search-model.sh upload    to App Store Connect, and wait for processing
#   scripts/package-search-model.sh status    the pack's versions, as App Store Connect has them
#
# The model for Ask on iPhone, iPad and Mac reaches a device one of two ways:
# as an Apple-hosted asset pack, or from this project's GitHub Release. The
# app holds both to the same sizes and SHA-256 digests. So the pack is made
# from the release's own files, fetched from the public address the app uses,
# and checked against Models/embeddinggemma-2-coreml-int8/MANIFEST.tsv, which a
# test holds to the digests compiled into the app. A pack made any other way
# could hold files the app would refuse.
#
# Nothing here submits the pack for review. Internal TestFlight testers get a
# processed pack with no review. For external testers the pack is submitted on
# the App Store Connect website (TestFlight, the pack, Submit for Review), after
# the build; for the App Store it is added to the version's submission. See
# docs/RELEASE.md, "The search model's asset pack".
#
# Credentials are the release script's: ~/.app-store-connect-key.p8 and
# ~/.app-store-connect-key.json.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

RECORD="Models/embeddinggemma-2-coreml-int8"
MANIFEST="$RECORD/MANIFEST.tsv"
PACK_MANIFEST="$RECORD/Manifest.json"
KEY_PATH="$HOME/.app-store-connect-key.p8"
KEY_META="$HOME/.app-store-connect-key.json"

[ -f "$MANIFEST" ] || { echo "missing $MANIFEST" >&2; exit 1; }
[ -f "$PACK_MANIFEST" ] || { echo "missing $PACK_MANIFEST" >&2; exit 1; }

# The pack's ID is the release's tag: one name for one set of bytes.
TAG=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["assetPackID"])' "$PACK_MANIFEST")
FILES=".build/search-model/$TAG"
# Absolute: ba-package does not write to a path relative to where it was run.
ARCHIVE="$PWD/.build/search-model/$TAG.aar"
# Where the app downloads from (CoreMLEmbeddingModel.defaultBaseURL). A fork
# that publishes its own release points this at it.
BASE_URL="${ISSA_SEARCH_MODEL_BASE_URL:-https://github.com/benjamin-issa/issa-reader/releases/download/$TAG}"

sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }

# Whether a file is there at its recorded size and digest.
matches() {
    local file="$1" size="$2" digest="$3"
    [ -f "$file" ] || return 1
    [ "$(stat -f %z "$file")" = "$size" ] || return 1
    [ "$(sha256 "$file")" = "$digest" ]
}

# Runs "$@" once per manifest row, with: relativePath remoteName size sha256.
each_file() {
    local relative remote size digest
    while IFS=$'\t' read -r relative remote size digest; do
        [ "$relative" = relativePath ] && continue
        [ -n "$relative" ] || continue
        "$@" "$relative" "$remote" "$size" "$digest"
    done < "$MANIFEST"
}

fetch_one() {
    local remote="$2" size="$3" digest="$4" target="$FILES/$2"
    if matches "$target" "$size" "$digest"; then
        echo "  have $remote"
        return 0
    fi
    echo "  fetching $remote ($size bytes)"
    # https only, through the redirect to GitHub's file host too.
    curl --fail --location --silent --show-error \
        --proto '=https' --proto-redir '=https' \
        --output "$target.part" "$BASE_URL/$remote"
    mv "$target.part" "$target"
    matches "$target" "$size" "$digest" || {
        echo "error: $remote from $BASE_URL does not match $MANIFEST" >&2
        rm -f "$target"
        exit 1
    }
}

check_one() {
    local remote="$2" size="$3" digest="$4"
    matches "$FILES/$remote" "$size" "$digest" || {
        echo "error: $FILES/$remote is missing or does not match $MANIFEST; run: $0 fetch" >&2
        exit 1
    }
}

fetch() {
    mkdir -p "$FILES"
    echo "▸ the model's files, from $BASE_URL"
    each_file fetch_one
    echo "  all files match $MANIFEST"
}

package() {
    echo "▸ checking $FILES"
    each_file check_one

    # What ba-package will take, against what the manifest lists: the same
    # names, no fewer and no more.
    local expected found
    expected=$(tail -n +2 "$MANIFEST" | cut -f2 | sort)
    found=$(xcrun ba-package evaluate "$PACK_MANIFEST" | sort)
    [ "$expected" = "$found" ] || {
        echo "error: $PACK_MANIFEST selects other files than $MANIFEST lists" >&2
        diff <(echo "$expected") <(echo "$found") >&2 || true
        exit 1
    }

    echo "▸ packaging $TAG"
    rm -f "$ARCHIVE"
    xcrun ba-package package "$PACK_MANIFEST" --output-path "$ARCHIVE" --quiet
    echo "  $ARCHIVE ($(stat -f %z "$ARCHIVE") bytes)"
}

asc_credentials() {
    for path in "$KEY_PATH" "$KEY_META"; do
        [ -f "$path" ] || { echo "missing $path — see docs/RELEASE.md" >&2; exit 1; }
    done
    KEY_ID=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["keyID"])' "$KEY_META")
    ISSUER_ID=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["issuerID"])' "$KEY_META")
    # The app's numeric Apple ID, by its bundle identifier in Signing.xcconfig.
    local bundle_id
    bundle_id=$(sed -n 's/^[[:space:]]*ISSA_BUNDLE_ID[[:space:]]*=[[:space:]]*//p' Signing.xcconfig | tail -1)
    if [ -f Signing.local.xcconfig ]; then
        local override
        override=$(sed -n 's/^[[:space:]]*ISSA_BUNDLE_ID[[:space:]]*=[[:space:]]*//p' Signing.local.xcconfig | tail -1)
        [ -n "$override" ] && bundle_id="$override"
    fi
    APP_ID=$(scripts/asc-api.py get "/v1/apps?filter[bundleId]=$bundle_id&fields[apps]=bundleId" \
        | python3 -c 'import json,sys;d=json.load(sys.stdin)["data"];print(d[0]["id"] if d else "")')
    [ -n "$APP_ID" ] || { echo "error: App Store Connect has no app with bundle identifier $bundle_id" >&2; exit 1; }
}

altool_with_key() {
    xcrun altool "$@" --api-key "$KEY_ID" --api-issuer "$ISSUER_ID" --p8-file-path "$KEY_PATH"
}

upload() {
    [ -f "$ARCHIVE" ] || { echo "error: $ARCHIVE is not there; run: $0 package" >&2; exit 1; }
    asc_credentials
    echo "▸ uploading $TAG to App Store Connect"
    altool_with_key --upload-asset-pack "$ARCHIVE" --apple-id "$APP_ID" --wait --show-progress
}

status() {
    asc_credentials
    altool_with_key --list-asset-pack-versions --apple-id "$APP_ID" --asset-pack-identifier "$TAG"
}

case "${1:-}" in
    fetch) fetch ;;
    package) package ;;
    upload) upload ;;
    status) status ;;
    *) sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
