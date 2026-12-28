#!/bin/bash
set -e

TEST_DIR="$(dirname "$(readlink -f "$0")")"
DIST_DIR="$(readlink -f "${1}")"
source "${TEST_DIR}/web-functions.sh"

applications="${DIST_DIR}/heimdall/config/applications.json"

# Heimdall is queried from inside its container: Traefik puts it behind Authelia
function heimdall () {
    local path="${1}" ; shift
    docker exec heimdall curl -s "http://localhost/${path}" "$@"
}

function test_applications () {
    local actual_urls=$(heimdall api/item | jq -r '.[].url' | sort)
    local expected_urls=$(jq -r '.[].url' "${applications}" | sort)
    test_field "applications" "/api/item" "${actual_urls}" "${expected_urls}"
}

function test_dashboard () {
    local dashboard=$(heimdall "")
    local title
    while read -r title ; do
        test_field "tile '${title}'" "/" "$(grep -cF -m1 ">${title}<" <<<"${dashboard}")" 1
    done < <(jq -r '.[].title' "${applications}")
}

function test_icons () {
    local icons=$(heimdall "" | grep -oE 'storage/icons/[^"]+' | sort -u)
    test_field "number of icons" "/" "$(wc -w <<<"${icons}")" "$(jq '[.[].appid | values] | length' "${applications}")"
    local icon
    for icon in ${icons} ; do
        test_field "http_code" "/${icon}" "$(heimdall "${icon}" -o /dev/null -w '%{http_code}')" 200
    done
}

test_applications
test_dashboard
test_icons
