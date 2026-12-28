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

# The platforms whose app uses Apple-hosted asset packs. tvOS has no Ask.
needs_asset_downloader() {
    case "$1" in ios|macos) return 0 ;; *) return 1 ;; esac
}

# Prints what is wrong with an archive's asset-pack plumbing and fails, or
# prints nothing and succeeds. See the call for why each thing is checked.
asset_downloader_problem() {
    local archive="$1" app="" candidate plist ext extplist key value count=0 point minimum
    for candidate in "$archive"/Products/Applications/*.app; do
        [ -d "$candidate" ] && { app="$candidate"; break; }
    done
    [ -n "$app" ] || { echo "no application in the archive"; return 1; }
    if [ -f "$app/Contents/Info.plist" ]; then plist="$app/Contents/Info.plist"; else plist="$app/Info.plist"; fi
    for key in BAAppGroupID BAHasManagedAssetPacks BAUsesAppleHosting; do
        value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null) || value=""
        [ -n "$value" ] && [ "$value" != false ] || { echo "the app's Info.plist lacks $key"; return 1; }
    done
    for ext in "$app"/Extensions/*.appex "$app"/Contents/Extensions/*.appex; do
        [ -d "$ext" ] || continue
        if [ -f "$ext/Contents/Info.plist" ]; then extplist="$ext/Contents/Info.plist"; else extplist="$ext/Info.plist"; fi
        point=$(/usr/libexec/PlistBuddy -c 'Print :EXAppExtensionAttributes:EXExtensionPointIdentifier' "$extplist" 2>/dev/null) || point=""
        [ "$point" = com.apple.background-asset-downloader-extension ] || continue
        count=$((count + 1))
        minimum=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$extplist" 2>/dev/null \
            || /usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$extplist" 2>/dev/null) || minimum=""
        case "$minimum" in
            26.0|26.0.0) ;;
            *) echo "the asset downloader extension's minimum system is '${minimum:-unset}', not 26.0"; return 1 ;;
        esac
    done
    [ "$count" -eq 1 ] || { echo "found $count asset downloader extensions in the app, expected 1"; return 1; }
    return 0
}

# The string that must never reach a shipping binary. It is the launch
# argument UITestFixture.installIfRequested() checks for, so it exists only
# inside the fixture code.
FIXTURE_MARKER='IssaUITestFixture'

# Whether the marker is in this binary.
#
# The capture into a variable is the whole point, and replaces
# `strings "$binary" | grep -q "$FIXTURE_MARKER"`. That form could never report
# a leak: `grep -q` exits at the first match, `strings` then dies of SIGPIPE,
# and `set -o pipefail` promotes 141 to the pipeline status — so the `if` took
# the false branch precisely when the marker WAS present, and the guard was
# correct only in the case where there was nothing to find. `grep -c` reads to
# the end, so nothing is closed early and there is no signal to mistake.
#
# `-a` scans every section. Swift stores string literals of fifteen UTF-8 bytes
# or fewer in (__TEXT,__text), which plain `strings` skips; the marker survives
# that today only by being eighteen bytes long.
fixture_present() {
    local binary="$1" hits
    hits=$(strings -a "$binary" 2>/dev/null | grep -c "$FIXTURE_MARKER" || true)
    [ "${hits:-0}" -gt 0 ]
}

# The executable inside a bundle, as the bundle itself names it.
#
# Read from `CFBundleExecutable` rather than matched by a glob, because a glob
# on a name is a guard that stops guarding the moment the name changes and says
# nothing about it. That has already happened once: the Mac's product became
# "Issa Reader", the old `Contents/MacOS/IssaReader-*` pattern went from
# matching to matching nothing, and `nullglob` deleted it rather than
# complaining. A bundle always knows what its own binary is called.
#
# Two shapes, because the platforms differ: macOS keeps the plist at
# `Contents/Info.plist` and the binary in `Contents/MacOS/`, while iOS and tvOS
# put both at the top of the bundle. An `.appex` is a bundle too and answers the
# same question the same way, so extensions need no separate case.
bundle_executable() {
    local bundle="$1" plist dir name
    if [ -f "$bundle/Contents/Info.plist" ]; then
        plist="$bundle/Contents/Info.plist"
        dir="$bundle/Contents/MacOS"
    else
        plist="$bundle/Info.plist"
        dir="$bundle"
    fi
    [ -f "$plist" ] || return 1
    name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist" 2>/dev/null) || return 1
    [ -n "$name" ] || return 1
    printf '%s' "$dir/$name"
}

# Prove the guard can fire before trusting it to stay silent.
#
# This is the lesson of the bug above: for a whole release cycle the check
# reported "clean" on every build, and that was indistinguishable from working.
# A guard nobody has seen fail is not evidence.
fixture_guard_selftest() {
    local probe status=0
    probe="$(mktemp "${TMPDIR:-/tmp}/issa-fixture-probe.XXXXXX")"
    printf 'padding %s padding\n' "$FIXTURE_MARKER" > "$probe"
    # Push the marker well back from the end so a truncated read cannot pass by
    # luck, and keep it printable so `strings` emits it.
    head -c 200000 /dev/zero | tr '\0' 'a' >> "$probe"
    fixture_present "$probe" || status=1
    rm -f "$probe"
    if [ "$status" -ne 0 ]; then
        echo "error: the fixture-leak guard failed its own self-test." >&2
        echo "       It cannot find $FIXTURE_MARKER in a file that contains it," >&2
        echo "       so it cannot be trusted to find it in a shipping binary." >&2
        return 1
    fi
    return 0
}

# Private UIKit names a shipping binary must never carry. App Store Review
# Guideline 2.5.1 allows public APIs only. These are the ones a contributed
# page curl reached for in Debug builds (1.12.0): its swizzle of UIKit's own
# curl was removed before it shipped, and this keeps it from coming back
# quietly. Add a name here if another private API is ever found and removed.
PRIVATE_API_MARKERS=(
    '_UIPageCurl'
    '_newCurlFilter'
    '_newAnimationForState:withKeyPath:duration:fromValue:'
)

# The first private name found in this binary, printed; none, and it fails.
# Read whole with `grep -c`, for the reason `fixture_present` gives.
private_api_in() {
    local binary="$1" marker hits
    for marker in "${PRIVATE_API_MARKERS[@]}"; do
        hits=$(strings -a "$binary" 2>/dev/null | grep -cF -- "$marker" || true)
        if [ "${hits:-0}" -gt 0 ]; then
            echo "$marker"
            return 0
        fi
    done
    return 1
}

# The same proof as the fixture guard's: it finds every name in a file that
# holds it, before it is trusted to find none in a shipping binary.
private_api_guard_selftest() {
    local probe marker found
    for marker in "${PRIVATE_API_MARKERS[@]}"; do
        probe="$(mktemp "${TMPDIR:-/tmp}/issa-private-api-probe.XXXXXX")"
        printf 'padding %s padding\n' "$marker" > "$probe"
        head -c 200000 /dev/zero | tr '\0' 'a' >> "$probe"
        found=$(private_api_in "$probe" || true)
        rm -f "$probe"
        if [ "$found" != "$marker" ]; then
            echo "error: the private-API guard failed its own self-test: it cannot find $marker" >&2
            echo "       in a file that contains it, so it cannot be trusted with a shipping binary." >&2
            return 1
        fi
    done
    return 0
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

fixture_guard_selftest || exit 1
private_api_guard_selftest || exit 1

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
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$KEY_ID" \
        -authenticationKeyIssuerID "$ISSUER_ID" \
        -allowProvisioningUpdates archive > "$log" 2>&1; then
        echo "  archived"

        # The layout-sweep fixture is compiled out of Release by
        # EXCLUDED_SOURCE_FILE_NAMES, and ISSA_UITEST_FIXTURE on top of that.
        # This is the check that neither has quietly drifted: the marker exists
        # only inside the guarded code, so finding it in a shipping binary means
        # a stub server and an in-memory token store went with it. Fails the
        # release rather than the review.
        #
        # The globs find *bundles*, and each bundle names its own binary — see
        # `bundle_executable`. Nothing here is matched on a product name, so a
        # rename cannot quietly empty the scan.
        #
        # `shopt -s nullglob` still matters, for the enclosing directories: a
        # platform with no extensions must contribute no `.appex` rather than a
        # literal pattern, and without it the unmatched one would arrive as a
        # bundle that cannot be read.
        shopt -s nullglob
        scanned=0
        # `Extensions/` as well as `PlugIns/`: an ExtensionKit extension, which
        # the asset downloader is, is embedded there, and a scan that only knew
        # the older folder would pass it by unread.
        #
        # And `Watch/`: the iPhone app carries the Apple Watch app there, a
        # whole app with a fixture of its own and an extension inside it.
        # Neither is an extension of the iPhone app, so without these two
        # lines the Watch's binaries would ship unread.
        for bundle in "$archive"/Products/Applications/*.app \
                      "$archive"/Products/Applications/*.app/PlugIns/*.appex \
                      "$archive"/Products/Applications/*.app/Contents/PlugIns/*.appex \
                      "$archive"/Products/Applications/*.app/Extensions/*.appex \
                      "$archive"/Products/Applications/*.app/Contents/Extensions/*.appex \
                      "$archive"/Products/Applications/*.app/Watch/*.app \
                      "$archive"/Products/Applications/*.app/Watch/*.app/PlugIns/*.appex; do
            # A bundle that will not say what its binary is, or that names one
            # that is not there, fails the release. Skipping it is what the old
            # glob did, and doing nothing quietly is the failure being fixed.
            binary=$(bundle_executable "$bundle") || binary=""
            if [ -z "$binary" ] || [ ! -f "$binary" ]; then
                echo "  ERROR: $bundle names no executable this script can find"
                RESULTS+=("$platform: fixture guard could not read the executable in $bundle")
                FAILED=1
                shopt -u nullglob
                continue 2
            fi
            scanned=$((scanned + 1))
            if fixture_present "$binary"; then
                echo "  ERROR: the UI-test fixture is present in $binary"
                RESULTS+=("$platform: fixture leaked into the Release binary")
                FAILED=1
                shopt -u nullglob
                continue 2
            fi
            if private_name=$(private_api_in "$binary"); then
                echo "  ERROR: $binary names the private API $private_name"
                RESULTS+=("$platform: private API $private_name in the Release binary")
                FAILED=1
                shopt -u nullglob
                continue 2
            fi
        done
        shopt -u nullglob

        # A guard that inspected nothing is not a guard, and this is the check
        # that says so out loud. It is the outer backstop rather than the whole
        # defence: it fires when an archive holds no application bundle at all,
        # while a bundle whose binary cannot be resolved has already failed
        # above, by name, inside the loop. Leaning on this count alone could not
        # have worked — an iOS archive also scanned the widget, so a renamed app
        # binary left the count at 1 and the release passed having never opened
        # the app itself.
        if [ "$scanned" -eq 0 ]; then
            echo "  ERROR: found no binary to scan for the fixture marker in $archive"
            RESULTS+=("$platform: fixture guard inspected no binaries")
            FAILED=1
            continue
        fi

        # The Watch app has no upload of its own: it ships only as a folder
        # inside the iPhone app. The loop above reads it by glob, and a glob
        # that matches nothing says nothing, so an archive that lost the
        # Watch app (a merge dropping `project.watch.yml`'s include, or its
        # embed) would pass every check here and upload an iPhone app with no
        # Watch app in it.
        if [ "$platform" = ios ]; then
            shopt -s nullglob
            watch_apps=("$archive"/Products/Applications/*.app/Watch/*.app)
            watch_extensions=("$archive"/Products/Applications/*.app/Watch/*.app/PlugIns/*.appex)
            shopt -u nullglob
            if [ "${#watch_apps[@]}" -ne 1 ] || [ "${#watch_extensions[@]}" -lt 1 ]; then
                echo "  ERROR: the iPhone app carries ${#watch_apps[@]} Watch app(s) and ${#watch_extensions[@]} Watch extension(s); expected 1 and at least 1"
                RESULTS+=("$platform: the Apple Watch app is not inside the iPhone app")
                FAILED=1
                continue
            fi
            echo "  Watch app: present, with ${#watch_extensions[@]} extension$([ "${#watch_extensions[@]}" = 1 ] || echo s)"
        fi
        echo "  fixture and private-API guards: $scanned binar$([ "$scanned" = 1 ] && echo y || echo ies) clean"

        # Apple-hosted asset packs deliver Ask's search model on iPhone, iPad
        # and Mac, and they need three things in the archive that nothing else
        # would notice missing: the downloader extension, the app's three
        # Background Assets keys, and an extension that loads on the oldest
        # system the app supports. Without any one of them the store route
        # fails on the device and the app quietly falls back to its own
        # download, so a release that lost one would look healthy.
        if needs_asset_downloader "$platform"; then
            if problem=$(asset_downloader_problem "$archive"); then
                echo "  asset pack guard: extension and keys present"
            else
                echo "  ERROR: $problem"
                RESULTS+=("$platform: asset pack guard: $problem")
                FAILED=1
                continue
            fi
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
