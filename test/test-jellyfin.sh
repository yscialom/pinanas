#!/bin/bash
# Test Jellyfin on a started installation. Usage: test-jellyfin.sh DIST_DIR
#
# It adds test files to the media, runs the installer again (with and without --force), stops and starts
# the whole installation, and LEAVES JELLYFIN NOT INITIALISED: run it last.

TEST_DIR="$(dirname "$(readlink -f "$0")")"
DIST_DIR="$(readlink -f "${1}")"
INSTALLER="${TEST_DIR}/../src/install/installer.sh"
source "${TEST_DIR}/web-functions.sh"
source "${TEST_DIR}/import-settings.sh" "${DIST_DIR}/settings.yaml"
source "${TEST_DIR}/jellyfin-admin.sh"
source "${TEST_DIR}/jellyfin-sso.sh"

config="${DIST_DIR}/jellyfin/data/config"
jellyfin_https="media.${pinanas_domain}${https_port}"
result=0

function fail () {
    error "$*"
    result=1
}

# check DESCRIPTION COMMAND...
function check () {
    local description="${1}" ; shift
    info "check: ${description}"
    "$@" || fail "failed: ${description}"
}

function json () {
    python3 -I -c "import sys,json;d=json.load(sys.stdin);${1}"
}

function system_info () {
    jellyfin_curl "${jellyfin_url}/System/Info/Public" | json "print(d['${1}'])"
}

function start () {
    ( cd "${DIST_DIR}" && timeout 600 docker compose up -d --wait "$@" )
}

# the files which must survive a new run of the installer
function kept_files () {
    ( cd "${config}" && sha256sum system.xml network.xml && stat -c '%Y %n' .pinanas-initialized system.xml network.xml )
}

# the derived secrets of the generated files, hashed: never printed
function derived_secrets () {
    ( cd "${DIST_DIR}" && grep -hE '(jwt_secret|encryption_key|hmac_secret|^  secret):|(MYSQL[A-Z_]*PASSWORD|DB_PASSWORD|POSTGRES_PASSWORD)=' \
        authelia/config/configuration.yml docker-compose.yaml | sha256sum
      grep -hcE '(jwt_secret|encryption_key|hmac_secret|^  secret):|(MYSQL[A-Z_]*PASSWORD|DB_PASSWORD|POSTGRES_PASSWORD)=' \
        authelia/config/configuration.yml docker-compose.yaml )
}

function test_server () {
    check "jellyfin is healthy" test "$(docker inspect jellyfin --format '{{.State.Health.Status}}')" = healthy
    check "version 12.4" test "$(system_info Version | cut -d. -f1,2)" = 12.4
    check "startup wizard completed" test "$(system_info StartupWizardCompleted)" = True
    check "no 'jellyfin-init' left" test -z "$(docker ps --all --quiet --filter name=jellyfin-init)"
    check "'pinanas-system' is hidden" test "$(jellyfin_curl "${jellyfin_url}/Users/Public")" = '[]'
    check "the media are read-only" bash -c '! docker exec jellyfin touch /data/media/test-write 2>/dev/null'
    check "jellyfin/data is not readable by others" test "$(stat -L -c '%a' "${DIST_DIR}/jellyfin/data")" = 750

    check "jellyfin is not behind authelia" web_expect "https://${jellyfin_https}/web/" -c 200
}

function test_libraries () {
    local movie='Test Movie (2020)' episode='Test Show S01E01'
    mkdir -p "${DIST_DIR}/media/tvshows/Test Show/Season 01"
    docker exec jellyfin /usr/lib/jellyfin-ffmpeg/ffmpeg -loglevel error -y -f lavfi -i testsrc=size=320x240:rate=25 \
        -f lavfi -i sine -t 2 -c:v libx264 -pix_fmt yuv420p -c:a aac /tmp/test.mp4
    docker cp jellyfin:/tmp/test.mp4 "${DIST_DIR}/media/movies/${movie}.mp4"
    docker cp jellyfin:/tmp/test.mp4 "${DIST_DIR}/media/tvshows/Test Show/Season 01/${episode}.mp4"

    check "the troubleshooting procedure signs in" jellyfin_admin_open
    local libraries="$(jellyfin_api "${jellyfin_url}/Library/VirtualFolders" \
        | json "print(sorted((l['Name'], l['CollectionType'], l['Locations']) for l in d))")"
    check "libraries: ${libraries}" test "${libraries}" = \
        "[('Movies', 'movies', ['/data/media/movies']), ('Series', 'tvshows', ['/data/media/tvshows'])]"

    jellyfin_api -X POST "${jellyfin_url}/Library/Refresh"
    local paths= attempt
    for attempt in $(seq 60) ; do
        paths="$(jellyfin_api "${jellyfin_url}/Items?userId=${JELLYFIN_USER}&recursive=true&includeItemTypes=Movie,Episode&fields=Path" \
            | json "print(*sorted(i['Path'] for i in d['Items']), sep='\n')")"
        [[ "${paths}" == *"${movie}"* && "${paths}" == *"${episode}"* ]] && break
        sleep 3
    done
    check "the movie appears" grep -qF "/data/media/movies/${movie}.mp4" <<<"${paths}"
    check "the episode appears" grep -qF "${episode}.mp4" <<<"${paths}"

    check "the troubleshooting procedure ends with another password" jellyfin_admin_close
    local status="$(printf '{"Username":"pinanas-system","Pw":""}' | jellyfin_curl -H "Authorization: ${jellyfin_client}" \
        -H 'Content-Type: application/json' --data-binary @- -o /dev/null -w '%{http_code}' "${jellyfin_url}/Users/AuthenticateByName")"
    check "the empty password is refused (HTTP ${status})" test "${status}" = 401
}

function test_persistence () {
    local id="$(system_info Id)"
    local links="$(canonical_links)"
    ( cd "${DIST_DIR}" && docker compose down )
    check "the installation starts again" start
    check "same server identifier" test "$(system_info Id)" = "${id}"

    local files="$(kept_files)" secrets="$(derived_secrets)" force
    for force in "" --force ; do
        info "running the installer again ${force}"
        check "installer ${force}" bash -c "cd '${DIST_DIR}' && '${INSTALLER}' ${force}"
        check "marker and seeded files unchanged ${force}" test "$(kept_files)" = "${files}"
        check "derived secrets unchanged ${force}" test "$(derived_secrets)" = "${secrets}"
        check "no 'jellyfin-init' left" test -z "$(docker ps --all --quiet --filter name=jellyfin-init)"
    done
    # --force renders new keys and hashes of the client secrets
    ( cd "${DIST_DIR}" && docker compose up -d && docker compose restart authelia )
    check "the installation is up after --force" start
    check "the accounts stay linked to Authelia" test -n "${links}" -a "$(canonical_links)" = "${links}"
    check "same server identifier" test "$(system_info Id)" = "${id}"
}

# last: an instance which is not set up is never routed
function test_not_initialised () {
    rm -- "${config}/.pinanas-initialized"
    ( cd "${DIST_DIR}" && docker compose up -d --force-recreate jellyfin )
    local attempt
    for attempt in $(seq 60) ; do
        jellyfin_curl --fail -o /dev/null "${jellyfin_url}/health" 2>/dev/null && break
        sleep 2
    done
    check "jellyfin answers" jellyfin_curl --fail -o /dev/null "${jellyfin_url}/health"
    sleep 45 # longer than the interval of the healthcheck
    local health="$(docker inspect jellyfin --format '{{.State.Health.Status}}')"
    check "without the marker, jellyfin is not healthy (${health})" test "${health}" != healthy
    check "without the marker, jellyfin is not routed" web_expect "https://${jellyfin_https}/web/" -c 404
}

test_server
test_libraries
test_sso
test_persistence
test_not_initialised
exit ${result}
