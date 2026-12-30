#!/bin/bash
# Check the secrets shared between Authelia and its OpenID Connect clients: each one must depend on
# pinanas.master_secret, and be the same on both sides.
# The real templates are rendered, by the installer's image, with made-up settings: no actual secret is involved.

TEST_DIR="$(dirname "$(readlink -f "$0")")"
DIST_DIR="$(readlink -f "${1}")"
SRC_DIR="$(readlink -f "${TEST_DIR}/../src")"
source "${TEST_DIR}/web-functions.sh"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf -- "${WORK_DIR}"' EXIT

function prepare () {
    mkdir -p "${WORK_DIR}/filter_plugins" "${WORK_DIR}/one" "${WORK_DIR}/two"
    cp "${SRC_DIR}/install/installer/secrets.j2" "${WORK_DIR}/"

    # Authelia only gets a salted hash of the secrets: keep them in clear, to compare them
    cat >"${WORK_DIR}/filter_plugins/fake_passwords.py" <<EOP
class FilterModule:
    def filters(self):
        return {
            'authelia_password': lambda cleartext: cleartext,
            'authelia_sshkey': lambda opt: 'fake-key',
        }
EOP

    cat >"${WORK_DIR}/playbook.yaml" <<EOP
- hosts: localhost
  gather_facts: no
  vars:
    pinanas:
      master_secret: "fake-master-secret-{{ render }}"
      domain: example.test
      ports: { https: 443 }
      network: { smtp: { host: smtp.example.test, port: 587, username: user, password: password, sender: pinanas@example.test } }
  tasks:
  - template:
      src: "/pinanas/src/install/modules/{{ item }}.j2"
      dest: "/work/{{ render }}/{{ item | basename }}"
    loop:
    - authelia/config/configuration.yml
    - nextcloud/build/custom-cont-init.d/20-install-user_oidc.sh
    - immich/config/settings.json
  - template:
      src: "/pinanas/src/install/operations/jellyfin/templates/SSO-Auth.xml.j2"
      dest: "/work/{{ render }}/SSO-Auth.xml"
EOP
}

function render () {
    docker run --rm --network none --user "$(id -u):$(id -g)" --entrypoint /bin/sh \
        -e HOME=/tmp -e ANSIBLE_LOCALHOST_WARNING=false -e ANSIBLE_INVENTORY_UNPARSED_WARNING=false \
        -v "${WORK_DIR}":/work -v "${SRC_DIR}":/pinanas/src:ro -v "${DIST_DIR}/.venv":/pinanas/venv:ro \
        pinanas-config \
        -c '. /pinanas/venv/bin/activate && ansible-playbook -e "render=${1}" /work/playbook.yaml' sh "${1}"
}

function authelia_secret () {
    sed -n '/client_id: '"${2}"'$/,/client_secret:/ s/^ *client_secret: "\(.*\)"$/\1/p' "${WORK_DIR}/${1}/configuration.yml"
}

function application_secret () {
    case "${2}" in
        nextcloud) sed -n 's/^ *--clientsecret="\([^"]*\)".*/\1/p'        "${WORK_DIR}/${1}/20-install-user_oidc.sh" ;;
        jellyfin)  sed -n 's/^ *<OidSecret>\(.*\)<\/OidSecret>$/\1/p'     "${WORK_DIR}/${1}/SSO-Auth.xml" ;;
        immich)    sed -n 's/^ *"clientSecret": "\([^"]*\)".*/\1/p'       "${WORK_DIR}/${1}/settings.json" ;;
    esac
}

result=0
function check () {
    local client="${1}"
    local one="$(authelia_secret one "${client}")"
    local two="$(authelia_secret two "${client}")"

    if [[ -z "${one}" || -z "${two}" ]] ; then
        error "${client}: client secret not found in the configuration of Authelia."
        result=1
    elif [[ "${one}" == "${two}" ]] ; then
        error "${client}: the client secret does not depend on the master secret: '${one}'."
        result=1
    fi
    local render
    for render in one two ; do
        if [[ "$(authelia_secret ${render} "${client}")" != "$(application_secret ${render} "${client}")" ]] ; then
            error "${client}: Authelia and the application do not have the same client secret (render ${render})."
            result=1
        fi
    done
}

prepare
render one && render two || { error "Unable to render the templates." ; exit 1 ; }
check nextcloud
check jellyfin
check immich
exit ${result}
