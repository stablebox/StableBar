#!/bin/zsh
set -eu
cd "${0:A:h:h}"
usage='usage: scripts/publish-appcast.sh <version> [channel]'
(( $# >= 1 )) || { print -u2 -- $usage; exit 1 }
version=$1
feed=$(mktemp -d)

# generate_appcast reads the versions and requirements of the app in the DMG, adds it on the given
# channel with the release's notes, signs it with the EdDSA key from standard input, and keeps the
# newest items of the other channel. Without the key it fails: the app refuses unsigned updates.
add_release() {
    local tag=$1 channel=${2:-}
    gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json body --jq .body > "$feed/StableBar.md"
    print -r -- $SPARKLE_ED_PRIVATE_KEY | "${STABLEBAR_PREBUILT_DIR:-.build/artifacts/sparkle/Sparkle}/bin/generate_appcast" \
        --ed-key-file - ${channel:+--channel=$channel} --embed-release-notes \
        --download-url-prefix "https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/" \
        --full-release-notes-url "https://github.com/$GITHUB_REPOSITORY/releases/tag/$tag" "$feed"
}

# Like the store's index, the appcast is an asset of a release with a fixed tag, so the app reads one
# URL for both channels. It is a prerelease so that GitHub never shows it as the latest release.
if ! gh release view appcast --repo "$GITHUB_REPOSITORY" > /dev/null 2>&1; then
    gh release create appcast --repo "$GITHUB_REPOSITORY" --prerelease --target "$GITHUB_SHA" \
        --title Appcast --notes "The update feed StableBar checks for new versions. Published by CI."
fi
assets=$(gh release view appcast --repo "$GITHUB_REPOSITORY" --json assets --jq '.assets[].name')
if [[ -n ${(M)${(f)assets}:#appcast.xml} ]]; then
    gh release download appcast --repo "$GITHUB_REPOSITORY" --pattern appcast.xml --dir "$feed"
else
    # A new feed starts with the latest stable release, or people on stable would find no update in it.
    stable=$(gh release list --repo "$GITHUB_REPOSITORY" --exclude-drafts --exclude-pre-releases \
        --json tagName,isLatest --jq '.[] | select(.isLatest) | .tagName')
    if [[ -n $stable && $stable != "v$version" ]]; then
        gh release download "$stable" --repo "$GITHUB_REPOSITORY" --pattern StableBar.dmg --dir "$feed"
        # A release's files can be replaced, and the key's signature makes the app trust this one, so
        # sign only a DMG that carries the Developer ID this job signs with.
        team=${${SIGNING_IDENTITY##*\(}%\)}
        codesign --verify --strict -R "=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\"" "$feed/StableBar.dmg"
        add_release "$stable"
    fi
fi
cp dist/StableBar.dmg "$feed/"
add_release "v$version" "${2:-}"

# --clobber deletes the old feed before it uploads the new one, so a failure in between leaves people
# without a feed until an upload succeeds.
for delay in 5 15 30 60 0; do
    gh release upload appcast "$feed/appcast.xml" --repo "$GITHUB_REPOSITORY" --clobber && exit 0
    (( delay )) && { print -u2 "The upload failed. Trying again in $delay seconds."; sleep $delay }
done
print -u2 "::error::The update feed wasn't published, and may be missing. The next beta or release publishes it again."
exit 1
