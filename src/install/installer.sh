#!/bin/sh
PINANAS_SRC="$(dirname "$(dirname "$(readlink -f "${0}")")")"
PINANAS_DIST="$(readlink -f "${PWD}")"
PINANAS_VENV="${PINANAS_DIST}/.venv"

. ${PINANAS_SRC}/install/installer/configure-logging.sh

# List symlinks in the installation directory, down to the deepest directory created by the playbook.
list_symlinks () {
    find "${PINANAS_DIST}" -maxdepth 5 -path "${PINANAS_DIST}/.venv" -prune -o -type l -print 2>/dev/null
}

# The playbook runs in a container, where symlinks to directories outside of the installation directory are broken.
# List the volumes (source:destination) making their targets available where the symlinks point to.
list_symlink_mounts () {
    list_symlinks | while IFS= read -r link ; do
        if [ ! -e "${link}" ] ; then
            warn "${link} ignored: its target does not exist on this host."
            continue
        fi
        [ -d "${link}" ] || continue
        target="$(readlink "${link}")"
        case "${target}" in
            /*) ;;
            *) target="/pinanas/dist${link#"${PINANAS_DIST}"}/../${target}" ;;
        esac
        target="$(realpath -ms "${target}")"
        case "${target}" in
            /pinanas/dist/*) continue ;; # already available
        esac
        echo "$(readlink -f "${link}"):${target}"
    done | sort -u
}

configure () {
    local tag=pinanas-config
    docker build \
        --rm \
        -t ${tag} \
        --build-arg PUID=$(id -u) \
        --build-arg PGID=$(stat -c %g /var/run/docker.sock) \
        "${PINANAS_SRC}"/install/installer
    mkdir -p "${PINANAS_VENV}"
    trap "docker volume rm pinanas-config" EXIT
    docker volume create pinanas-config >/dev/null # used for inter-container communication
    set -- "${tag}" "$@"
    while IFS= read -r mount ; do
        [ -n "${mount}" ] && set -- -v "${mount}" "$@"
    done <<EOF
$(list_symlink_mounts)
EOF
    docker run \
        --rm \
        --net host `# necessary to detect network properties from default settings` \
        -e PINANAS_SRC="${PINANAS_SRC}" \
        -e PINANAS_DIST="${PINANAS_DIST}" \
        -e PINANAS_VENV="${PINANAS_VENV}" \
        -e PIP_CACHE_DIR="${PINANAS_VENV}"/.pip-cache \
        -v pinanas-config:/pinanas-config \
        -v "${PINANAS_SRC}":/pinanas/src:ro \
        -v "${PINANAS_DIST}":/pinanas/dist \
        -v "${PINANAS_VENV}":/pinanas/venv \
        -v /var/run/docker.sock:/var/run/docker.sock \
        "$@"
}

export_version () {
    if git -C "${PINANAS_SRC}" rev-parse --is-inside-work-tree >/dev/null 2>&1 ; then
        git -C "${PINANAS_SRC}" describe --tags --always >"${PINANAS_DIST}/VERSION"
        echo "" >>"${PINANAS_DIST}/VERSION"
        ( [ -z "$(git -C "${PINANAS_SRC}" status --porcelain)" ] && echo "Clean working directory" || git -C "${PINANAS_SRC}" status ) >>"${PINANAS_DIST}/VERSION"
    else
        echo "unknown" >"${PINANAS_DIST}/VERSION"
    fi
}

report () {
    info "Configuration successful."
    cont "Start your services with 'docker compose up -d'"
    cont "Optionnally, you can:"
    cont "  - clean work files with './distclean.sh'"
    cont "  - uninstall all with './uninstall.sh'"
    cont "Thank you for using PiNanas!"

    command -v netstat >/dev/null || return
    if netstat -lan | grep -qE ':53\W' ; then
        warn "Port 53/udp appears to be already in use. You should free it before starting PiNanas."
        cont "On Ubuntu 18.04+ systems, in order to free 53/udp you can disable your local DNS cache server:"
        cont "    sudo mkdir -p /etc/systemd/resolved.conf.d"
        cont "    echo -e '[Resolve]\nDNSStubListener=no' | sudo tee -a /etc/systemd/resolved.conf.d/disable-for-pinanas.conf"
        cont "    sudo systemctl force-reload systemd-resolved"
        cont "    sudo rm /etc/resolv.conf"
        cont "    sudo ln -s ../run/systemd/resolve/resolv.conf /etc/resolv.conf"
        cont "    sudo resolvectl dns $(route | grep ^default | awk '{print $8}') 8.8.8.8 8.8.4.4"
    fi
}

configure "$@" || exit $?
export_version
report
