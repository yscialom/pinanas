# Administrator access to Jellyfin for the tests, without single sign-on: the troubleshooting procedure
# of docs/INSTALL.md, run inside the container, which this tests too. Sourced by test-jellyfin.sh.
#
#   jellyfin_admin_open    reset the password of 'pinanas-system' and sign in: sets JELLYFIN_USER
#   jellyfin_api ARGS...   curl to the API of Jellyfin, signed in
#   jellyfin_admin_close   give 'pinanas-system' a new random password, which is not kept, and sign out
#
# Secrets only go to curl through its standard input.

jellyfin_client='MediaBrowser Client="depannage", Device="depannage", DeviceId="depannage", Version="1"'
jellyfin_url='http://localhost:8096'

function jellyfin_curl () {
    docker exec -i "${JELLYFIN_CONTAINER:-jellyfin}" curl --silent --show-error --max-time 60 "$@"
}

# curl options holding the token, in a curl configuration file
function jellyfin_auth () {
    printf 'header = "Authorization: %s, Token=\\"%s\\""\n' "${jellyfin_client//\"/\\\"}" "${JELLYFIN_TOKEN}"
}

function jellyfin_api () {
    jellyfin_auth | jellyfin_curl --config - "$@"
}

function jellyfin_admin_open () {
    local response
    jellyfin_curl -H 'Content-Type: application/json' -d '{"EnteredUsername":"pinanas-system"}' \
        "${jellyfin_url}/Users/ForgotPassword" >/dev/null || return
    JELLYFIN_PIN="$(docker exec "${JELLYFIN_CONTAINER:-jellyfin}" sh -c 'cat /config/data/passwordreset*.json' \
        | python3 -I -c 'import sys,json;print(json.load(sys.stdin)["Pin"])')" || return
    printf '{"Pin":"%s"}' "${JELLYFIN_PIN}" \
        | jellyfin_curl -H 'Content-Type: application/json' --data-binary @- "${jellyfin_url}/Users/ForgotPassword/Pin" >/dev/null || return
    response="$(printf '{"Username":"pinanas-system","Pw":"%s"}' "${JELLYFIN_PIN}" \
        | jellyfin_curl -H "Authorization: ${jellyfin_client}" -H 'Content-Type: application/json' \
            --data-binary @- "${jellyfin_url}/Users/AuthenticateByName")" || return
    JELLYFIN_TOKEN="$(python3 -I -c 'import sys,json;print(json.load(sys.stdin)["AccessToken"])' <<<"${response}")" || return
    JELLYFIN_USER="$(python3 -I -c 'import sys,json;print(json.load(sys.stdin)["User"]["Id"])' <<<"${response}")"
}

function jellyfin_admin_close () {
    local status
    status="$({
        jellyfin_auth
        printf 'header = "Content-Type: application/json"\n'
        printf 'data-binary = "{\\"CurrentPw\\":\\"%s\\",\\"NewPw\\":\\"%s\\"}"\n' "${JELLYFIN_PIN}" "$(openssl rand -hex 32)"
    } | jellyfin_curl --config - -o /dev/null -w '%{http_code}' "${jellyfin_url}/Users/Password?userId=${JELLYFIN_USER}")"
    [[ "${status}" == 204 ]] || return 1
    status="$(jellyfin_api -X POST -o /dev/null -w '%{http_code}' "${jellyfin_url}/Sessions/Logout")"
    [[ "${status}" == 204 ]] || return 1
    # the code of the reset must not be left as the password
    status="$(printf '{"Username":"pinanas-system","Pw":"%s"}' "${JELLYFIN_PIN}" \
        | jellyfin_curl -H "Authorization: ${jellyfin_client}" -H 'Content-Type: application/json' --data-binary @- \
            -o /dev/null -w '%{http_code}' "${jellyfin_url}/Users/AuthenticateByName")"
    [[ "${status}" == 401 ]] || return 1
    unset JELLYFIN_PIN JELLYFIN_TOKEN
}
