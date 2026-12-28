#!/usr/bin/env bash
#
# Archive and upload Issa Reader to App Store Connect.
#
# One command for all three apps, because the build number lives in one place
# and a release that ships two platforms out of three is how they drift.
#
#   scripts/release.sh                              # bump, then ship all three
#   scripts/release.sh --platforms macos            # just the Mac
#   scripts/release.sh --build 18 --destination export   # local .pkg/.ipa, no upload
#   scripts/release.sh --archive-only               # stop after archiving
#
# Authentication is the App Store Connect API key, never Xcode's session:
# `xcodebuild` cannot read Xcode's signed-in account and prints
# "exportArchive No Accounts" when it tries. See docs/RELEASE.md.

set -euo pipefail

# Taken before the `cd` to the root: from there a relative BASH_SOURCE names
# nothing, and `--help` died on sed's error instead of printing the usage.
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

KEY_PATH="$HOME/.app-store-connect-key.p8"
KEY_META="$HOME/.app-store-connect-key.json"

# The one place this checkout's Apple identity is written down. `Signing.xcconfig`
# holds the defaults and `Signing.local.xcconfig`, if present, overrides them —
# the same precedence Xcode applies through `#include?`, reproduced here because
# `xcodebuild -exportArchive` reads a plist and knows nothing about xcconfigs.
signing_value() {
    local key="$1" value="" line
    local file
    for file in "$ROOT/Signing.xcconfig" "$ROOT/Signing.local.xcconfig"; do
        [ -f "$file" ] || continue
        # Last assignment wins within a file, as it does in xcconfig.
        line=$(sed -n "s/^[[:space:]]*$key[[:space:]]*=[[:space:]]*//p" "$file" | tail -1)
        [ -n "$line" ] && value="$line"
    done
    # Trim the trailing whitespace a hand-edited file collects.
    printf '%s' "${value%"${value##*[![:space:]]}"}"
}

TEAM_ID=$(signing_value ISSA_TEAM_ID)
BUNDLE_ID=$(signing_value ISSA_BUNDLE_ID)
[ -n "$TEAM_ID" ] || { echo "ISSA_TEAM_ID is not set in Signing.xcconfig" >&2; exit 1; }
[ -n "$BUNDLE_ID" ] || { echo "ISSA_BUNDLE_ID is not set in Signing.xcconfig" >&2; exit 1; }

# The App Store profile each platform's app pins to, by name.
profile_for() {
    case "$1" in
        ios)   signing_value ISSA_IOS_PROFILE ;;
        macos) signing_value ISSA_MACOS_PROFILE ;;
        tvos)  signing_value ISSA_TVOS_PROFILE ;;
        *)     printf '' ;;
    esac
}

# The App Store profiles of the extensions a platform's app embeds, one per
# line as "<bundle identifier suffix> <profile name>". A manual export has to
# be told the profile of everything it signs.
extension_profiles_for() {
    case "$1" in
        ios)
            printf 'widgets %s\n' "$(signing_value ISSA_IOS_WIDGETS_PROFILE)"
            printf 'assetdownloader %s\n' "$(signing_value ISSA_IOS_ASSETS_PROFILE)"
            # The Apple Watch app the iPhone app carries in `Watch/`, and the
            # widget extension inside that.
            printf 'watchkitapp %s\n' "$(signing_value ISSA_WATCH_PROFILE)"
            printf 'watchkitapp.widgets %s\n' "$(signing_value ISSA_WATCH_WIDGETS_PROFILE)"
            ;;
        macos)
            printf 'assetdownloader %s\n' "$(signing_value ISSA_MACOS_ASSETS_PROFILE)"
            ;;
    esac
}

# The build-number bump edits two tracked files: project.yml, and the Xcode
# project generated from it. A failure anywhere downstream used to leave it
# bumped on disk, so a failed archive silently consumed a build number and the
# next run started from the wrong one.
PROJECT_YML_BACKUP=""
restore_project_yml() {
    [ -n "$PROJECT_YML_BACKUP" ] || return 0
    [ -f "$PROJECT_YML_BACKUP" ] || return 0
    mv "$PROJECT_YML_BACKUP" "$ROOT/project.yml"
    echo "project.yml: build number restored — this run did not consume one" >&2
    (cd "$ROOT" && xcodegen generate --quiet >/dev/null) \
        || echo "warning: IssaReader.xcodeproj still has the new number; run xcodegen generate" >&2
    PROJECT_YML_BACKUP=""
}
trap restore_project_yml EXIT

PLATFORMS="ios,tvos,macos"
BUILD=""
BUMP=1
DESTINATION="upload"
ARCHIVE_ONLY=0
WORK=""

usage() {
    sed -n '3,15p' "$SELF" | sed 's/^# \{0,1\}//'
    exit "${1:-0}"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --platforms) PLATFORMS="$2"; shift 2 ;;
        --build) BUILD="$2"; BUMP=0; shift 2 ;;
        --no-bump) BUMP=0; shift ;;
        --destination) DESTINATION="$2"; shift 2 ;;
        --archive-only) ARCHIVE_ONLY=1; shift ;;
        --work) WORK="$2"; shift 2 ;;
        -h|--help) usage 0 ;;
        *) echo "unknown argument: $1" >&2; usage 1 ;;
    esac
done

case "$DESTINATION" in
    upload|export) ;;
    *) echo "--destination must be upload or export" >&2; exit 1 ;;
esac

for path in "$KEY_PATH" "$KEY_META"; do
    [ -f "$path" ] || { echo "missing $path — see docs/RELEASE.md" >&2; exit 1; }
done
KEY_ID=$(python3 -c 'import json,os;print(json.load(open(os.path.expanduser("~/.app-store-connect-key.json")))["keyID"])')
ISSUER_ID=$(python3 -c 'import json,os;print(json.load(open(os.path.expanduser("~/.app-store-connect-key.json")))["issuerID"])')

# Per platform: the scheme, the archive destination, and the name App Store
# Connect knows the platform by.
scheme_for()      { case "$1" in ios) echo IssaReader-iOS ;; tvos) echo IssaReader-tvOS ;; macos) echo IssaReader-macOS ;; esac; }
destination_for() { case "$1" in ios) echo 'generic/platform=iOS' ;; tvos) echo 'generic/platform=tvOS' ;; macos) echo 'generic/platform=macOS' ;; esac; }
asc_platform_for(){ case "$1" in ios) echo IOS ;; tvos) echo TV_OS ;; macos) echo MAC_OS ;; esac; }

IFS=',' read -r -a REQUESTED <<< "$PLATFORMS"
for platform in "${REQUESTED[@]}"; do
    [ -n "$(scheme_for "$platform")" ] || { echo "unknown platform: $platform" >&2; exit 1; }
done

# Before the dirty-tree warning, which a project that was out of date sets off.
command -v xcodegen >/dev/null || { echo "xcodegen not found" >&2; exit 1; }
xcodegen generate >/dev/null
if [ -n "$(git status --porcelain)" ]; then
    echo "warning: the working tree is dirty; the build will not match any commit" >&2
fi

CURRENT=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *"\{0,1\}\([0-9][0-9]*\)"\{0,1\} *$/\1/p' project.yml | head -1)
[ -n "$CURRENT" ] || { echo "could not read CURRENT_PROJECT_VERSION from project.yml" >&2; exit 1; }
if [ -z "$BUILD" ]; then
    if [ "$BUMP" = 1 ]; then BUILD=$((CURRENT + 1)); else BUILD="$CURRENT"; fi
fi

# A build number is spent permanently on a successful upload, and
# `manageAppVersionAndBuildNumber` is false, so a reused one fails as
# ENTITY_ERROR.ATTRIBUTE.INVALID.DUPLICATE — after a six-minute archive. Ask
# first. Also catches the macOS platform not being enabled on the app record,
# which no API can fix.
if [ "$DESTINATION" = upload ] && [ "$ARCHIVE_ONLY" = 0 ]; then
    RECORD_PLATFORMS=$(python3 scripts/asc-api.py platforms)
    for platform in "${REQUESTED[@]}"; do
        asc=$(asc_platform_for "$platform")
        if ! echo "$RECORD_PLATFORMS" | grep -qx "$asc"; then
            echo "error: the App Store Connect record has no $asc platform." >&2
            echo "       Add it in App Store Connect (Apps → Issa Reader → the platform" >&2
            echo "       list → +) — no endpoint can do it. See docs/RELEASE.md." >&2
            exit 1
        fi
        # Captured first: a command in an `if` condition is exempt from
        # `set -e`, so a failing query read as "the number is free".
        EXISTING=$(python3 scripts/asc-api.py builds --platform "$asc")
        if grep -qx "$BUILD" <<<"$EXISTING"; then
            echo "error: $asc already has build $BUILD. Pick another with --build." >&2
            exit 1
        fi
    done
fi

scripts/archive-guards.sh --self-test || exit 1

if [ "$BUILD" != "$CURRENT" ]; then
    # The build number is one value for every target, on purpose: App Store
    # Connect counts it per platform, so sharing it keeps the three apps
    # legible as one release.
    PROJECT_YML_BACKUP="$(mktemp "${TMPDIR:-/tmp}/issa-project-yml.XXXXXX")"
    cp project.yml "$PROJECT_YML_BACKUP"
    /usr/bin/sed -i '' "s/^\( *CURRENT_PROJECT_VERSION: \).*$/\1\"$BUILD\"/" project.yml
    echo "project.yml: CURRENT_PROJECT_VERSION $CURRENT → $BUILD"
fi

xcodegen generate >/dev/null
echo "xcodegen: IssaReader.xcodeproj regenerated"

[ -n "$WORK" ] || WORK="${TMPDIR:-/tmp}/issa-release-$BUILD"
mkdir -p "$WORK"
echo "work directory: $WORK"
echo

declare -a RESULTS=()
FAILED=0

for platform in "${REQUESTED[@]}"; do
    scheme=$(scheme_for "$platform")
    archive="$WORK/$platform.xcarchive"
    log="$WORK/$platform-archive.log"

    echo "▸ $scheme — archiving build $BUILD"
    if xcodebuild -project IssaReader.xcodeproj -scheme "$scheme" \
        -configuration Release -destination "$(destination_for "$platform")" \
        -archivePath "$archive" \
        ISSA_RELEASE_SIGN_STYLE=Manual \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$KEY_ID" \
        -authenticationKeyIssuerID "$ISSUER_ID" \
        -allowProvisioningUpdates archive > "$log" 2>&1; then
        echo "  archived"

        # What must be true of an archive before it can ship. Xcode Cloud runs
        # the same script on its own archives (ci_scripts/ci_post_xcodebuild.sh).
        if guards=$(scripts/archive-guards.sh "$platform" "$archive" 2>&1); then
            echo "$guards"
        else
            echo "$guards"
            problem=$(sed -n 's/^ *ERROR: //p' <<<"$guards" | head -1)
            RESULTS+=("$platform: ${problem:-the archive guards failed}")
            FAILED=1
            continue
        fi
    else
        echo "  ARCHIVE FAILED — $log"
        grep -m 5 "error:" "$log" | sed 's/^/    /' || true
        RESULTS+=("$platform: archive failed")
        FAILED=1
        continue
    fi

    if [ "$ARCHIVE_ONLY" = 1 ]; then
        RESULTS+=("$platform: archived at $archive")
        continue
    fi

    # The committed plist says `upload`; a dry run rewrites the copy, never the
    # original.
    plist="$WORK/$platform-export.plist"
    cp "$ROOT/scripts/export/$platform.plist" "$plist"
    /usr/libexec/PlistBuddy -c "Set :destination $DESTINATION" "$plist" >/dev/null

    # Identity comes from Signing.xcconfig, never from the committed plist, so
    # there is one file to change to build as somebody else. Added rather than
    # set: the key is absent by design.
    /usr/libexec/PlistBuddy -c "Add :teamID string $TEAM_ID" "$plist" >/dev/null
    profile=$(profile_for "$platform")
    if [ -n "$profile" ]; then
        /usr/libexec/PlistBuddy -c "Add :provisioningProfiles dict" "$plist" >/dev/null
        /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:$BUNDLE_ID string $profile" "$plist" >/dev/null
        while read -r suffix extension_profile; do
            [ -n "$suffix" ] || continue
            if [ -z "$extension_profile" ]; then
                echo "  ERROR: no profile is named in Signing.xcconfig for $BUNDLE_ID.$suffix"
                RESULTS+=("$platform: no profile named for $BUNDLE_ID.$suffix")
                FAILED=1
                continue 2
            fi
            /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:$BUNDLE_ID.$suffix string $extension_profile" "$plist" >/dev/null
        done < <(extension_profiles_for "$platform")
    fi

    export_log="$WORK/$platform-export.log"
    echo "▸ $scheme — ${DESTINATION}ing"
    if xcodebuild -exportArchive -archivePath "$archive" \
        -exportOptionsPlist "$plist" -exportPath "$WORK/$platform-export" \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$KEY_ID" \
        -authenticationKeyIssuerID "$ISSUER_ID" \
        -allowProvisioningUpdates > "$export_log" 2>&1 \
        && grep -q "EXPORT SUCCEEDED" "$export_log"; then
        if [ "$DESTINATION" = upload ]; then
            RESULTS+=("$platform: uploaded build $BUILD")
            # Spent, the moment one platform's upload lands: App Store Connect
            # now holds this build number, so reverting project.yml because a
            # *later* platform failed — which the EXIT trap did — made the next
            # release collide with a number the store already has.
            rm -f "$PROJECT_YML_BACKUP"
            PROJECT_YML_BACKUP=""
        else
            RESULTS+=("$platform: exported to $WORK/$platform-export")
        fi
        echo "  done"
    else
        echo "  EXPORT FAILED — $export_log"
        grep -m 5 -E "error:|Error Domain" "$export_log" | sed 's/^/    /' || true
        RESULTS+=("$platform: export failed")
        FAILED=1
    fi
    echo
done

if [ "$FAILED" = 0 ]; then
    # The bump stands only when every requested platform got through. Keeping
    # the backup until here is what makes a partial failure cost nothing.
    rm -f "$PROJECT_YML_BACKUP"
    PROJECT_YML_BACKUP=""
fi

echo "── build $BUILD ──"
# `${arr[@]}` on an empty array is a fatal unbound-variable error under `set -u`
# on bash 3.2, which is what /usr/bin/env bash is on macOS.
for line in ${RESULTS[@]+"${RESULTS[@]}"}; do echo "  $line"; done
exit "$FAILED"
