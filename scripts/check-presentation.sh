#!/bin/zsh
set -eu
project_dir="${0:A:h:h}"
review_dir="$(mktemp -d /tmp/klip-presentation-checks.XXXXXX)"
trap 'rm -rf "$review_dir"' EXIT
sources=("${project_dir}"/Klip/**/*.swift)
sources=("${sources[@]:#*/KlipApp.swift}")
xcrun swiftc -parse-as-library -module-name KlipPresentationChecks -default-isolation MainActor \
    -o "${review_dir}/checks" "${sources[@]}" "${project_dir}/Tests/ClippingPresentationChecks.swift"
"${review_dir}/checks"
