#!/bin/bash
set -e

TEST_DIR="$(dirname "$(readlink -f "$0")")"
DIST_DIR="$(readlink -f "${1}")"
source "${TEST_DIR}/web-functions.sh"

expected_version="$(git -C "${TEST_DIR}/.." describe --tags --always)"
test_field "version" "VERSION file" "$(head -n 1 "${DIST_DIR}/VERSION")" "${expected_version}"
