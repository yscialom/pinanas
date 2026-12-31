# shellcheck shell=bash
# Tests of the single sign-on of Jellyfin and of what protects it. Sourced by test-jellyfin.sh, which
# defines check, json, start and the paths used here. The order of the tests matters.

jellyfin_url_public="https://media.${pinanas_domain}${https_port}"
sso_xml=/config/data/plugins/configurations/SSO-Auth.xml

# HTTP status of a request through Traefik, without any normalisation of its path
function http_code () {
    curl_ --silent --path-as-is --output /dev/null --write-out '%{http_code}' "$@"
}

# check_code EXPECTED CURL_ARGS...
function check_code () {
    local expected="${1}" ; shift
    local code="$(http_code "$@")"
    check "HTTP ${expected} for ${*: -1} (got ${code})" test "${code}" = "${expected}"
}

function wait_routed () {
    local attempt
    for attempt in $(seq 60) ; do
        [[ "$(http_code "${jellyfin_url_public}/web/")" == 200 ]] && return
        sleep 2
    done
    return 1
}

function canonical_links () {
    docker exec jellyfin sed -n '/<CanonicalLinks/,/<\/CanonicalLinks>/p' "${sso_xml}"
}

# E2: SSO fails as long as Jellyfin does not trust the certificate of Authelia. The CI uses the staging
# server of Let's Encrypt, unknown to Jellyfin: run this before anything imports its root certificate.
function test_sso_untrusted_certificate () {
    local answer="$(curl_ --silent --output /dev/null --write-out '%{http_code} %{redirect_url}' \
        "${jellyfin_url_public}/sso/OID/start/Authelia")"
    check "SSO is refused without trust (${answer})" grep -qE '^[45][0-9][0-9] ' <<<"${answer}"
    check "no redirection to Authelia" bash -c '! grep -q /api/oidc/authorization <<<"${1}"' - "${answer}"
    check "jellyfin reports a TLS error" bash -c \
        "docker exec jellyfin sh -c 'grep -q \"The SSL connection could not be established\" /config/log/log_*.log'"
}

# E2, the other half: the certificate alone made it fail
function test_sso_trusted_certificate () {
    docker cp /tmp/letsencrypt-stg-root-x1.pem jellyfin:/usr/local/share/ca-certificates/letsencrypt-stg-root-x1.crt
    docker exec jellyfin update-ca-certificates
    ( cd "${DIST_DIR}" && docker compose restart jellyfin )
    check "jellyfin starts again" start
    check "jellyfin is routed" wait_routed

    local headers="$(curl_ --silent --dump-header - --output /dev/null "${jellyfin_url_public}/sso/OID/start/Authelia" | tr -d '\r')"
    local redirect="https://media.${pinanas_domain}${https_port}/sso/OID/redirect/Authelia"
    local encoded="$(python3 -I -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1], safe=""))' "${redirect}")"
    check "SSO redirects to Authelia" grep -qiE "^location: https://auth\.${pinanas_domain}${https_port}/api/oidc/authorization\?" <<<"${headers}"
    check "with the expected redirect_uri" grep -qiF "redirect_uri=${encoded}" <<<"${headers}"
    check "with PKCE" grep -qiF 'code_challenge_method=S256' <<<"${headers}"
    check "bound to the browser" grep -qiE '^set-cookie: __Host-sso-state-' <<<"${headers}"
}

function test_blocked_routes () {
    local path
    for path in /sso/OID/DeviceAuth/Authelia /SSO/oid/deviceauth/authelia /Sso/Oid/DEVICEAUTH/unknown \
            /sso/OID/%44eviceAuth/Authelia /Users/ForgotPassword /users/forgotpassword/pin /emby/Users/ForgotPassword ; do
        check_code 403 -X POST -H 'Content-Type: application/json' -d '{}' "${jellyfin_url_public}${path}"
    done
    for path in /sso/OID/p/Authelia /sso/OID/r/Authelia /SSO/SAML/start/x ; do
        check_code 403 "${jellyfin_url_public}${path}"
    done
    for path in /sso//OID//DeviceAuth/Authelia /emby/sso/OID/DeviceAuth/Authelia ; do
        local code="$(http_code -X POST -H 'Content-Type: application/json' -d '{}' "${jellyfin_url_public}${path}")"
        check "no success for ${path} (HTTP ${code})" bash -c '[[ "${1}" != 2?? ]]' - "${code}"
    done
    for path in /sso/OID/start/Authelia /sso/OID/redirect/Authelia ; do
        local code="$(http_code "${jellyfin_url_public}${path}")"
        check "${path} is not blocked (HTTP ${code})" test "${code}" != 403
    done
    check_code 200 "${jellyfin_url_public}/System/Info/Public"
    check_code 401 "${jellyfin_url_public}/Startup/User"
    check_code 401 -X POST "${jellyfin_url_public}/Startup/Complete"
}

function fail2ban () {
    docker exec fail2ban fail2ban-client "$@"
}

function test_fail2ban () {
    sleep 30 # let the rate limit refill
    local client="Authorization: ${jellyfin_client}" body='{"Username":"johndoe","Pw":"wrong"}'
    local login=(-X POST -H "${client}" -H 'Content-Type: application/json' -d "${body}")
    local before="$(wc -l <"${DIST_DIR}/logs/traefik/access.log")"
    check_code 401 "${login[@]}" "${jellyfin_url_public}/Users/AuthenticateByName"
    check_code 401 "${login[@]}" "${jellyfin_url_public}/users/authenticatebyname"
    # a double quote in the request line must not hide the failure
    check_code 401 "${login[@]}" --http1.1 --request-target '/Users/AuthenticateByName?"' "${jellyfin_url_public}/"
    # nor a path which starts like the ones of the single sign-on
    check_code 401 "${login[@]}" --path-as-is "${jellyfin_url_public}/sso/%2e%2e/Users/AuthenticateByName"
    # any web page can send this request from the browser of its visitor: it must not count
    check_code 401 -X POST "${jellyfin_url_public}/sso/OID/StartLink/Authelia"
    # nor must another router pass for the login one
    check_code 401 -X POST -H "${client}, Token=\"stale\"" \
        -H 'Referer: x" 401 5 "-" "-" 9 "jellyfin-login@docker' "${jellyfin_url_public}/Sessions/Capabilities/Full"

    tail -n "+$((before + 1))" "${DIST_DIR}/logs/traefik/access.log" \
        | docker exec -i fail2ban sh -c 'cat >/tmp/jellyfin-test.log'
    local matched="$(docker exec fail2ban fail2ban-regex /tmp/jellyfin-test.log /config/fail2ban/filter.d/jellyfin-auth.conf)"
    check "the four failed sign-ins are matched, and nothing else" grep -qE ', 4 matched,' <<<"${matched}"
    local proxy="$(docker inspect traefik --format "{{(index .NetworkSettings.Networks \"$(basename "${DIST_DIR}")_jellyfin\").IPAddress}}")"
    local denied="$(docker exec jellyfin sh -c 'grep -h "has been denied" /config/log/log_*.log | tail -n 1')"
    check "jellyfin sees the address of the client, not the one of traefik (${proxy})" bash -c \
        '[[ "${1}" == *"(IP:"* && "${1}" != *"\"${2}\""* ]]' - "${denied}" "${proxy}"

    check "the jail is active" fail2ban status jellyfin-auth
    local key expected
    for key in maxretry:10 findtime:600 bantime:600 bantime.rndtime:120 ; do
        expected="${key#*:}" ; key="${key%:*}"
        check "jellyfin-auth ${key} ${expected}" test "$(fail2ban get jellyfin-auth "${key}")" = "${expected}"
    done
    check "authelia-auth is unchanged" test "$(fail2ban get authelia-auth bantime)" = 10800

    local date="$(LC_ALL=C date -u '+%d/%b/%Y:%H:%M:%S +0000')" line attempt
    line="203.0.113.7 - - [${date}] \"POST /Users/AuthenticateByName HTTP/2.0\" 401 25 \"-\" \"-\" 1 \"jellyfin-login@docker\" \"http://jellyfin:8096\" 1ms"
    for attempt in $(seq 10) ; do echo "${line}" ; done \
        | docker exec -i traefik sh -c 'cat >>/log/access.log'
    for attempt in $(seq 30) ; do
        fail2ban get jellyfin-auth banip --with-time | grep -q '^203\.0\.113\.7' && break
        sleep 1
    done
    check "10 failures ban for 10 minutes" bash -c \
        "docker exec fail2ban fail2ban-client get jellyfin-auth banip --with-time | grep -E '^203\.0\.113\.7.*\+ 600 '"
    fail2ban unban --all
}

# accounts johndoe (administrator) and janedoe, see test/settings.yaml.d/ci.yaml
function drive () {
    local ip="$(docker inspect jellyfin --format "{{(index .NetworkSettings.Networks \"$(basename "${DIST_DIR}")_pinanas\").IPAddress}}")"
    docker run --rm --network host -v "${TEST_DIR}":/test:ro -e PYTHONDONTWRITEBYTECODE=1 pinanas-ci-playwright \
        python3 /test/jellyfin_sso.py --url "${jellyfin_url_public}" --direct "http://${ip}:8096" \
        --password johndoe=johndoe-password --password janedoe=janedoe-password "$@"
}

function test_sso_browser () {
    printf 'FROM mcr.microsoft.com/playwright/python:v1.55.0-noble\nRUN pip install -q playwright==1.55.0\n' \
        | docker build -q -t pinanas-ci-playwright - || { fail "cannot build the Playwright image" ; return ; }
    check "sign-in, Quick Connect and passwords" drive adoption web quick-connect passwords

    check "E1: Authelia is only reached over verified HTTPS" bash -c "docker exec jellyfin cat '${sso_xml}' | python3 -I -c '
import sys, xml.etree.ElementTree as E
c = E.fromstring(sys.stdin.buffer.read()).find(\"./OidConfigs/item/value/PluginConfiguration\")
assert c.findtext(\"OidEndpoint\").startswith(\"https://\")
assert c.findtext(\"SchemeOverride\") == \"https\"
for name in (\"DisableHttps\", \"DoNotValidateEndpoints\", \"DoNotValidateIssuerName\", \"DoNotLoadProfile\"):
    assert c.findtext(name) == \"false\", name
assert c.findtext(\"DisableUsernameAccountAdoption\") == \"true\"
'"
}

function regenerate_users () {
    rm -- "${DIST_DIR}/authelia/config/users_database.yml"
    ( cd "${DIST_DIR}" && "${INSTALLER}" && docker compose restart authelia ) && start
}

function test_administrators () {
    local settings="${DIST_DIR}/settings.yaml" backup="$(mktemp)"
    cp "${settings}" "${backup}"
    sed -i 's/^\( *\)fullname: "Jane Doe (JD)"$/&\n\1groups:\n\1- admin/' "${settings}"
    check "regenerate the users, janedoe in 'admin'" regenerate_users
    check "janedoe becomes administrator" drive expect-admin --is-admin true
    cp "${backup}" "${settings}"
    check "regenerate the users, janedoe out of 'admin'" regenerate_users
    check "janedoe is not administrator any more" drive expect-admin --is-admin false
    rm -- "${backup}"
}

# last: it empties the bucket of the rate limit
function test_rate_limit () {
    local codes="$(for i in $(seq 20) ; do http_code "${jellyfin_url_public}/sso/ratelimit-probe" ; echo ; done)"
    check "single sign-on routes are rate limited ($(tr '\n' ' ' <<<"${codes}"))" grep -q '^429$' <<<"${codes}"
    if ! grep -q '^429$' <<<"${codes}" ; then
        info "routers used, then the state of the containers and their last events:"
        grep -F /sso/ratelimit-probe "${DIST_DIR}/logs/traefik/access.log" | tail -n 20
        docker ps --format '{{.Names}} {{.Status}}'
        docker events --since 2m --until 0s --filter event=start --filter event=die --filter event=health_status \
            --format '{{.Time}} {{.Actor.Attributes.name}} {{.Action}}' | grep -v ' exec_' | tail -n 100
    fi
    codes="$(for i in $(seq 20) ; do http_code "${jellyfin_url_public}/Users/AuthenticateByName" ; echo ; done)" # GET: no failure
    check "password sign-in routes are rate limited ($(tr '\n' ' ' <<<"${codes}"))" grep -q '^429$' <<<"${codes}"
    codes="$(for i in $(seq 50) ; do http_code "${jellyfin_url_public}/web/" ; echo ; done)"
    check "browsing is not rate limited" bash -c '! grep -q "^429$" <<<"${1}"' - "${codes}"
}

function test_sso () {
    test_sso_untrusted_certificate
    test_sso_trusted_certificate
    test_blocked_routes
    test_sso_browser
    test_administrators
    test_fail2ban
    test_rate_limit
}
