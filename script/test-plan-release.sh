#!/usr/bin/env bash
# Credential-free checks for script/plan-release.sh against a throwaway repository.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
command -v jq >/dev/null
command -v git >/dev/null
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
repo="$work/repo"
mkdir -p "$repo/script"
cp "$root/script/plan-release.sh" "$repo/script/"
# Stand-in for `gh release view`: a tag has a release when it is listed in $work/released.
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ngrep -Fqx "$3" "%s/released"\n' "$work" > "$work/gh"
chmod +x "$work/gh"
: > "$work/released"
git -C "$repo" init -q -b main
git -C "$repo" config commit.gpgSign false
git -C "$repo" config tag.gpgSign false
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m one
git -C "$repo" tag v1.0.0
git -C "$repo" tag v1.1.0
git -C "$repo" tag v2.0.0-beta.1
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m two
head=$(git -C "$repo" rev-parse HEAD)
failures=0

plan() {
    : > "$work/out"
    (cd "$repo" && env -u BUMP -u LABELS_JSON -u GITHUB_REPOSITORY \
        MAIN_REF=main GH="$work/gh" GITHUB_OUTPUT="$work/out" \
        TARGET_SHA="$head" "$@" script/plan-release.sh) > "$work/log" 2>&1
}

check() {
    local name=$1 want_status=$2 want_out=$3 status=0
    shift 3
    plan "$@" || status=$?
    local got
    got=$(tr '\n' ' ' < "$work/out")
    if [[ "$status" != "$want_status" || "$got" != "$want_out" ]]; then
        echo "FAIL $name: status $status, outputs '$got'" >&2
        sed 's/^/    /' "$work/log" >&2
        failures=$((failures + 1))
        return
    fi
    if [[ "$name" == *"semver labels"* ]] && ! grep -q 'exactly one' "$work/log"; then
        echo "FAIL $name: expected a clear exactly-one error" >&2
        sed 's/^/    /' "$work/log" >&2
        failures=$((failures + 1))
    fi
}

check "no labels" 0 "publish=false " LABELS_JSON='[]'
check "empty labels" 0 "publish=false " LABELS_JSON=
check "no pull request" 0 "publish=false " LABELS_JSON=null
check "unrelated labels" 0 "publish=false " LABELS_JSON='["docs","semver:huge"]'
check "two semver labels" 1 "" LABELS_JSON='["semver:minor","semver:patch"]'
check "three semver labels" 1 "" LABELS_JSON='["semver:major","semver:minor","semver:patch"]'
check "patch label" 0 "publish=true tag=v1.1.1 version=1.1.1 " LABELS_JSON='["bug","semver:patch"]'
check "patch label as string" 0 "publish=true tag=v1.1.1 version=1.1.1 " LABELS_JSON='"semver:patch"'
check "minor label" 0 "publish=true tag=v1.2.0 version=1.2.0 " LABELS_JSON='["semver:minor"]'
check "major label" 0 "publish=true tag=v2.0.0 version=2.0.0 " LABELS_JSON='["semver:major"]'
check "manual bump" 0 "publish=true tag=v1.1.1 version=1.1.1 " BUMP=patch LABELS_JSON='["semver:major"]'
check "bad manual bump" 1 "" BUMP=huge
check "short sha" 1 "" BUMP=patch TARGET_SHA="${head:0:12}"
check "not HEAD" 1 "" BUMP=patch TARGET_SHA="$(git -C "$repo" rev-parse HEAD~1)"

git -C "$repo" tag v1.2.0
check "resume unreleased tag" 0 "publish=true tag=v1.2.0 version=1.2.0 " BUMP=major
echo v1.2.0 >> "$work/released"
check "already released" 0 "publish=false " LABELS_JSON='["semver:minor"]'
git -C "$repo" tag -d v1.2.0 >/dev/null

git -C "$repo" tag v1.9.4 HEAD~1
check "highest tag, not newest commit" 0 "publish=true tag=v1.10.0 version=1.10.0 " LABELS_JSON='["semver:minor"]'
git -C "$repo" tag v1.999.0 HEAD~1
check "large component" 0 "publish=true tag=v1.1000.0 version=1.1000.0 " BUMP=minor
git -C "$repo" tag -d v1.999.0 >/dev/null

git -C "$repo" checkout -q -b side
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m side
head=$(git -C "$repo" rev-parse HEAD)
check "not on main" 1 "" BUMP=patch

# Reject malformed versions before signing or compiling.
cp "$root/build-app.sh" "$work/"
for version in 1.2 01.2.3 1.2.3-beta; do
    status=0
    TOGGLE_VERSION=$version TOGGLE_CODESIGN_IDENTITY=- "$work/build-app.sh" > "$work/log" 2>&1 || status=$?
    if [[ $status != 1 ]] || ! grep -q '^error: TOGGLE_VERSION must be MAJOR.MINOR.PATCH' "$work/log"; then
        echo "FAIL expected a version error for $version" >&2
        failures=$((failures + 1))
    fi
done

# Two valid certificates can have the same common name after renewal.
# Stop at the compiler boundary without inspecting or signing with a real key.
touch "$work/Toggle.entitlements"
# Source the fixture from a script in the same directory so $0 resolves there.
cat > "$work/check-signing.sh" <<'SH'
security() {
    if [[ "$fixture" == empty ]]; then return 0; fi
    printf '  1) %s "%s extra"\n' "$second" "$DEFAULT_SIGNING_IDENTITY"
    printf '  2) %s "%s"\n' "$first" "$DEFAULT_SIGNING_IDENTITY"
    printf '  3) %s "%s"\n' "$second" "$DEFAULT_SIGNING_IDENTITY"
}
swift() { echo "selected $SIGNING_IDENTITY"; exit 0; }
source ./build-app.sh
SH
first=1111111111111111111111111111111111111111
second=2222222222222222222222222222222222222222
test_signer() {
    local requested=$1 expected=$2 status=0
    (
        cd "$work"
        unset TOGGLE_CODESIGN_IDENTITY TOGGLE_VERSION
        if [[ -n "$requested" ]]; then export TOGGLE_CODESIGN_IDENTITY="$requested"; fi
        fixture=${3:-renewed} first=$first second=$second bash ./check-signing.sh
    ) > "$work/log" 2>&1 || status=$?
    if [[ "$expected" == unavailable ]]; then
        if [[ "$status" == 1 ]] && grep -q '^error: requested signing identity' "$work/log"; then return; fi
    elif [[ "$status" == 0 ]] && grep -Fxq "selected $expected" "$work/log"; then
        return
    fi
    echo "FAIL signing identity selection for ${requested:-default}" >&2
    failures=$((failures + 1))
}
test_signer "" "$first"
test_signer "" "-" empty
test_signer "$second" "$second"
test_signer "$second" unavailable empty
test_signer "missing" unavailable
test_signer "-" "-"

if (( failures > 0 )); then exit 1; fi
echo "PASS release planning"
