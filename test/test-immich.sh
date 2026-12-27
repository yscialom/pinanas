#!/bin/bash
set -e

TEST_DIR="$(dirname "$(readlink -f "$0")")"
DIST_DIR="$(readlink -f "${1}")"
source "${TEST_DIR}/web-functions.sh"

function test_version () {
    local expected_immich_version=$(sed -n 's/^ *image: .*immich-server:v\([0-9.]\+\)$/\1/p' "${DIST_DIR}/docker-compose.yaml")
    # the server is queried from inside its container: Traefik puts it behind Authelia
    local actual_immich_version=$(docker exec immich_server node -e \
        'fetch("http://127.0.0.1:2283/api/server/version").then(r => r.text()).then(console.log)' \
        | jq -r '"\(.major).\(.minor).\(.patch)"')
    test_field "version" "/api/server/version" "${actual_immich_version}" "${expected_immich_version}"
}

function test_config () {
    local logs
    logs=$(docker logs immich_server 2>&1)
    local errors=$(grep -E "Invalid config|Unable to load configuration|Unknown keys found|Unknown configuration" <<<"${logs}" || true)
    test_field "config errors" "docker logs immich_server" "${errors}" ""
}

function test_database () {
    local extension=$(docker exec immich_database psql -U pinanas-immich -d pinanas-immich -tAc \
        "SELECT extname FROM pg_extension WHERE extname = 'vchord'")
    test_field "extension" "pg_extension" "${extension}" "vchord"
}

test_version
test_config
test_database
