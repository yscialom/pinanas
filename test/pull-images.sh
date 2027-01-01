#!/bin/bash
# Pull and build the images of the compose project of the current directory, retrying when a registry
# is temporarily unavailable (HTTP 429, timeout, network error). Any other error fails immediately.
# 'docker compose up' is deliberately left out: it must not be retried.

# Seconds to wait before each new attempt of a command. A saturated registry refuses requests at random,
# so the first delays are short; together they are longer than a minute, to outlast a longer refusal.
read -ra delays <<<"${RETRY_DELAYS-5 5 10 10 20 30 40}"

# No new attempt is started later than this number of seconds after the beginning of the script.
budget="${RETRY_BUDGET-1200}"

transient_errors=(
    'toomanyrequests'
    '429 Too Many Requests'
    'retry-after: .*allowed: [0-9]'
    'TLS handshake timeout'
    'i/o timeout'
    'context deadline exceeded'
    'Client\.Timeout exceeded'
    'connection timed out'
    'connection reset by peer'
    'dial tcp.*(connection refused|network is unreachable|no route to host|server misbehaving)'
    'temporary failure in name resolution'
    '(failed to copy|failed to do request|error pulling image).*EOF'
)

log="$(mktemp)"
trap 'rm -f "${log}"' EXIT

# Run a command until it succeeds, fails for another reason, or there is no attempt or time left.
# Return its last exit code.
retry () {
    local attempt=1 attempts=$((${#delays[@]} + 1)) status delay
    while true ; do
        "$@" 2>&1 | tee "${log}"
        status=${PIPESTATUS[0]}
        [[ ${status} -eq 0 ]] && return 0
        grep -qiE "$(IFS='|' ; echo "${transient_errors[*]}")" "${log}" || return "${status}"
        if [[ ${attempt} -ge ${attempts} ]] ; then
            echo "[retry] '$*' still failing after ${attempts} attempts, giving up (exit code ${status})."
            return "${status}"
        fi
        delay=${delays[attempt - 1]}
        if (( SECONDS + delay > budget )) ; then
            echo "[retry] '$*' still failing and the ${budget}s of retries are spent, giving up (exit code ${status})."
            return "${status}"
        fi
        attempt=$((attempt + 1))
        echo "[retry] '$*' failed on a transient registry error (exit code ${status}): attempt ${attempt}/${attempts} in ${delay}s."
        sleep "${delay}"
    done
}

# One image at a time: at the first refused request, 'docker compose pull' cancels all the pulls in
# progress, and only the images completely pulled are kept.
services="$(docker compose config --services)" || exit $?
for service in ${services} ; do
    retry docker compose pull "${service}" || exit $?
done
retry docker compose build
