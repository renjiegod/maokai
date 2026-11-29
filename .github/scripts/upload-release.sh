#!/usr/bin/env bash
set -euo pipefail

tag="$1"
shift

if [[ "${tag}" != v* ]] || (( $# == 0 )); then
  printf 'A version tag and at least one package are required.\n' >&2
  exit 1
fi
for package in "$@"; do
  if [[ ! -s "$package" ]]; then
    printf 'Missing release package %s\n' "$package" >&2
    exit 1
  fi
done

draft="$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json isDraft,targetCommitish --jq '[.isDraft, .targetCommitish] | @tsv')"
if [[ "$draft" != $'true\t'"$GITHUB_SHA" ]]; then
  printf 'This build requires a release draft targeting %s.\n' "$GITHUB_SHA" >&2
  exit 1
fi

gh release upload "$tag" "$@" --repo "$GITHUB_REPOSITORY"
