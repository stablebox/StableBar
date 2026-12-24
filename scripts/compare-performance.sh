#!/bin/zsh
# Says whether this checkout's StableBar costs more than the commit it left main from: it builds both, has both do the
# workloads in performance/ offscreen, and compares the instructions, layouts and memory that took. Nothing shows on
# screen, and the running bar and its configuration aren't touched.
#
#   scripts/compare-performance.sh [--json] [BASE]
#
# BASE is another commit to compare with. --json prints the numbers as JSON. Progress goes to standard error.
# Exit status: 0 no worse, 1 worse, 2 couldn't measure.
#
# Builds are optimized but, unlike a release, compile only the files that changed. BASE's are kept in
# ~/Library/Caches/org.stablebar.compare-performance for every worktree.
set -eu
zmodload zsh/system
cd "${0:A:h:h}"

fail() { print -u2 -r -- "Couldn't measure: $1"; exit 2 }

json=() base=
for argument in "$@"; do
    case $argument in
        --json) json=(--json) ;;
        -*) print -u2 "Usage: scripts/compare-performance.sh [--json] [BASE]"; exit 2 ;;
        *) base=$argument ;;
    esac
done
[[ "$(sysctl -n kern.hv_vmm_present 2> /dev/null)" != 1 ]] ||
    fail "a virtual Mac doesn't count instructions. Run it on a real Mac."
base=$(git rev-parse --verify --quiet "${base:-$(git merge-base origin/main HEAD)}^{commit}") || fail "no such commit."
inputs=(Sources Resources Package.swift Package.resolved)
if git diff --quiet "$base" -- $inputs && [[ -z "$(git ls-files --others --exclude-standard -- $inputs)" ]]; then
    print -u2 "The app is the same as at ${base:0:8}: nothing to compare."
    (( ! $#json )) || print '{"verdict": "same", "rows": []}'
    exit 0
fi
git grep -q -e '"--measure"' "$base" -- Sources/StableBar/App/LaunchCommand.swift ||
    fail "${base:0:8} is from before StableBar could measure itself."
(( $+commands[node] )) || fail "it needs Node.js."

cache=~/Library/Caches/org.stablebar.compare-performance
work=$(mktemp -d) && mkdir -p "$cache/apps" || fail "can't write to $cache."
# A build still running when the other fails finishes first: the next comparison finds the base built.
trap 'wait; rm -rf "$work"' EXIT
toolchain=$({ swift --version; xcrun --show-sdk-version; } 2> /dev/null | shasum | cut -c 1-8)
base_app=$cache/apps/$base-$toolchain.app

# Builds the checkout in the folder $1 into the app $2.
build() {
    cd "$1"
    # -O after the debug configuration's -Onone: optimized like a release, without compiling the whole module each time.
    swift build --disable-keychain --scratch-path .build/performance --product StableBar -Xswiftc -O
    STABLEBAR_PREBUILT_DIR=.build/performance/debug ./scripts/build.sh "$2"
}

# One build at a time, since worktrees share the folder it builds in: a second one finds the first one's app.
build_base() {
    local lock
    : >> "$cache/lock"
    zsystem flock -f lock "$cache/lock"
    if [[ ! -d $base_app ]]; then
        mkdir -p "$work/base" "$cache/source"
        git archive "$base" | tar -x -C "$work/base"
        # Files that didn't change keep their dates, so only the others compile again.
        rsync -rlpc --delete --exclude /.build "$work/base/" "$cache/source/"
        (build "$cache/source" "$work/built.app")
        mv "$work/built.app" "$base_app"
    fi
    touch "$base_app"
    # Measured from a copy, since a comparison in another worktree can delete it: only the five newest apps stay.
    cp -cR "$base_app" "$work/base.app"
    rm -rf -- "$cache"/apps/*.app(N/om[6,-1])
}

print -u2 "Building this checkout and ${base:0:8}…"
(build "$PWD" "$work/head.app") > "$work/head.log" 2>&1 & head=$!
build_base > "$work/base.log" 2>&1 & base_build=$!
for name in head base; do
    pid=$head; [[ $name == head ]] || pid=$base_build
    wait $pid && continue
    # The compiler's errors, or the end of the log when it stopped for another reason.
    log=$(sed $'s/\e\\[[0-9;]*m//g' "$work/$name.log")
    errors=$(grep -E '^[^ ]+:[0-9]+:[0-9]+: error:' <<< "$log" | sort -u | head -20)
    [[ -n $errors ]] || errors=$(tail -20 <<< "$log")
    print -u2 -r -- "$errors"
    [[ $name == head ]] && fail "this checkout doesn't build." || fail "${base:0:8} doesn't build."
done
print -u2 "Measuring…"
node .github/scripts/compare-performance.mjs "$work/base.app" "$work/head.app" performance $json
