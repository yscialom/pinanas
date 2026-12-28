#!/bin/bash
set -e

TEST_DIR="$(dirname "$(readlink -f "$0")")"
DIST_DIR="$(readlink -f "${1}")"
source "${TEST_DIR}/web-functions.sh"
source "${TEST_DIR}/import-settings.sh" "${DIST_DIR}/settings.yaml"

authelia="auth.${pinanas_domain}${https_port}"
nextcloud="cloud.${pinanas_domain}${https_port}"

function cmd () {
    local user="${1}" ; shift
    docker exec -u "${user}" nextcloud "$@"
}

function occ () {
    cmd $(id -u) /app/www/public/occ "$@"
}

function test_install () {
    function command_field () {
        local fieldname="${1}" ; shift
        local command="${@}"
        occ ${command} | sed -n 's/ *- '"${fieldname}"': *\([0-9a-zA-Z._-]\+\)\r\?$/\1/p'
    }

    local expected_nextcloud_version=$(sed -n 's/^FROM .*nextcloud:\([0-9.]\+\)$/\1/p' "${DIST_DIR}/nextcloud/build/Dockerfile")
    test_field "installed"   "occ status" "$(command_field installed     status)" "true"
    test_field "version"     "occ status" "$(command_field versionstring status)" "${expected_nextcloud_version}"
    test_field "maintenance" "occ status" "$(command_field maintenance   status)" "false"
    test_field "admin"       "occ user:info admin" "$(command_field enabled user:info admin)" "true"
}

function test_nextcloud_api () {
    # Generate application password for admin acount
    local admin_username=admin # set in src/templates/nextcloud/build/config/custom-cont-init.d/10-install-nextcloud.sh.j2
    local credentials="${admin_username}:$(docker exec -u $(id -u) -e NC_PASS=ignored nextcloud /app/www/public/occ user:add-app-password --password-from-env ${admin_username} | tail -1)"

    # Check Nextcloud status
    local url="https://${nextcloud}/ocs/v2.php/cloud/users/${admin_username}"
    api_expect "${url}" -u "${credentials}" -h "OCS-APIRequest: true" -q '.ocs.data.backend=="Database"'
}

function test_oidc () {
    local expected_discovery_endpoint="https://${authelia}/.well-known/openid-configuration"
    local actual_discovery_endpoint=$(occ user_oidc:provider --output=json --ansi \
        | jq -r '.[] | select(.identifier=="Authelia") .discoveryEndpoint' \
        || true )
    test_field "url" "openid connect" "${actual_discovery_endpoint}" "${expected_discovery_endpoint}"
    web_expect "${expected_discovery_endpoint}" -c 200
}

function test_cron () {
    function croncount () {
        pattern="${1}"
        cmd 0 crontab -l | grep -Ec "${pattern}"
    }
    test_field "cron:files:scan" "crontab -l" $(croncount "files:scan --all") 1
}

function test_trusted_proxies () {
    local network="$(docker inspect nextcloud --format '{{index .Config.Labels "traefik.docker.network"}}')"
    local subnet="$(docker network inspect "${network}" --format '{{(index .IPAM.Config 0).Subnet}}')"
    test_field "trusted_proxies" "occ config:system:get" "$(occ config:system:get trusted_proxies)" "${subnet}"
}

function test_cli_url () {
    test_field "overwrite.cli.url" "occ config:system:get" "$(occ config:system:get overwrite.cli.url)" "https://${nextcloud%:443}"
}

function test_mimetypes () {
    test_field "mimetype migrations" "occ setupchecks" "$(occ setupchecks | grep -c '✓ Mimetype migrations available')" 1
}

function test_nginx_timeout () {
    test_field "fastcgi_read_timeout" "nginx -T" "$(cmd 0 nginx -T 2>/dev/null | sed -n 's/^ *fastcgi_read_timeout *\(.*\);$/\1/p')" "600s"
}

test_install
test_nextcloud_api
test_oidc
test_cron
test_trusted_proxies
test_cli_url
test_mimetypes
test_nginx_timeout
