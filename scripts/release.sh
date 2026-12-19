#!/usr/bin/env bash
# Publishes the GitHub release for a version tag: builds the plugin archive from
# the tagged commit and attaches the archive and its SHA-256 file, as the
# v0.1.0 release has. Run it only through the deploy gate, from the tag:
#
#   git checkout v0.3.0
#   scripts/deploy-gate.sh --tag v0.3.0 -- scripts/release.sh 0.3.0
#
# Users install the plugin from main, so they get a version when its pull
# request merges. This release is the fixed archive for people who download it.
# Needs node, npm, and gh signed in with write access to the repository.
set -euo pipefail

fail() {
  printf 'release: %s\n' "$*" >&2
  exit 1
}

version="${1:-}"
if ! printf '%s' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  printf 'usage: scripts/release.sh <version>   (0.3.0 releases the tag v0.3.0)\n' >&2
  exit 2
fi
tag="v$version"

# The deploy gate exports GIT_SHA once the tag's commit passed CI.
[ -n "${GIT_SHA:-}" ] || fail "run it through the gate: scripts/deploy-gate.sh --tag $tag -- scripts/release.sh $version"
tag_sha="$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}")" || fail "tag $tag does not exist."
[ "$tag_sha" = "$GIT_SHA" ] || fail "tag $tag is $tag_sha, not the commit the gate checked ($GIT_SHA)."
package_version="$(node -p 'require("./package.json").version')"
[ "$package_version" = "$version" ] || fail "package.json has version $package_version, not $version."

npm ci
npm run package
archive="dist/zero-slop-design-$version.tar.gz"
gh release create "$tag" "$archive" "$archive.sha256" \
  --verify-tag --title "zero-slop-design $version" --generate-notes
