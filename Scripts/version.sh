#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    echo "Usage: $0 [patch|minor|major|tag]" >&2
    exit 2
}

[[ $# -le 1 ]] || usage
plist=Resources/Info.plist
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
number='(0|[1-9][0-9]*)'
if [[ ! $version =~ ^$number\.$number\.$number$ || ! $build =~ ^[1-9][0-9]*$ ]]; then
    echo "Expected MAJOR.MINOR.PATCH and a positive integer build number in $plist" >&2
    exit 1
fi

case "${1:-}" in
    "") ;;
    tag)
        changes=$(git status --porcelain --untracked-files=normal)
        if [[ -n $changes ]]; then
            echo "Commit or set aside pending changes before tagging v$version." >&2
            exit 1
        fi
        git tag -a "v$version" -m "MacNetViewer $version (build $build)"
        echo "Tagged v$version"
        exit 0
        ;;
    patch|minor|major)
        IFS=. read -r major minor patch <<< "$version"
        case "$1" in
            patch) version="$major.$minor.$((patch + 1))" ;;
            minor) version="$major.$((minor + 1)).0" ;;
            major) version="$((major + 1)).0.0" ;;
        esac
        build=$((build + 1))

        # Replace the source only after both fields have been updated.
        tmp=$(mktemp "$plist.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        cp -p "$plist" "$tmp"
        plutil -replace CFBundleShortVersionString -string "$version" "$tmp"
        plutil -replace CFBundleVersion -string "$build" "$tmp"
        mv "$tmp" "$plist"
        ;;
    *) usage ;;
esac

echo "$version (build $build)"
