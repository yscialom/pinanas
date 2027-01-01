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

# Authenticate to Authelia as Nextcloud, with a dummy authorization code. Print the error answered by Authelia:
# - invalid_grant: the client is authenticated, only the code is refused;
# - invalid_client: the client secret is refused.
# Use the secret registered in Nextcloud, unless one is given. It never leaves the container.
function oidc_token_error () {
    docker exec -i -u "$(id -u)" nextcloud php -- "${authelia}" "$@" <<'EOF'
<?php
require '/app/www/public/lib/base.php';
$secret = $argv[2] ?? \OCP\Server::get(\OCP\Security\ICrypto::class)->decrypt(
    \OCP\Server::get(\OCP\IDBConnection::class)
        ->executeQuery("SELECT client_secret FROM *PREFIX*user_oidc_providers WHERE identifier = 'Authelia'")
        ->fetchOne());
$response = file_get_contents('http://authelia:9091/api/oidc/token', false, stream_context_create(['http' => [
    'method' => 'POST',
    'header' => [
        'Content-Type: application/x-www-form-urlencoded',
        'X-Forwarded-Proto: https',
        "X-Forwarded-Host: {$argv[1]}",
    ],
    'content' => http_build_query([
        'grant_type' => 'authorization_code',
        'client_id' => 'nextcloud',
        'client_secret' => $secret,
        'code' => 'dummy',
        'code_verifier' => str_repeat('0', 43),
        'redirect_uri' => 'https://' . preg_replace('/^auth\./', 'cloud.', $argv[1]) . '/apps/user_oidc/code',
    ]),
    'ignore_errors' => true,
]]));
echo json_decode($response)->error ?? 'no error';
EOF
}

function test_oidc_client_secret () {
    test_field "registered client secret" "authelia token endpoint" "$(oidc_token_error)" "invalid_grant"
    # constant secret of PiNanas v1.0.0 to v1.2.0, see docs/UPGRADE-nextcloud-oidc.md
    test_field "former client secret" "authelia token endpoint" "$(oidc_token_error JDUkcm91bmRzPTUz)" "invalid_client"
}

# Applications must be in the installation directory, or they are lost with the container. user_oidc is not shipped with
# Nextcloud: it stands for any application installed by the user.
function test_apps_persistence () {
    local appinfo="${DIST_DIR}/nextcloud/data/apps/user_oidc/appinfo/info.xml"
    test_field "user_oidc in installation directory" "${appinfo}" "$([[ -f "${appinfo}" ]] && echo present || echo missing)" "present"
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
test_oidc_client_secret
test_apps_persistence
test_cron
test_trusted_proxies
test_cli_url
test_mimetypes
test_nginx_timeout
