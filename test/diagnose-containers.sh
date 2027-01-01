#!/bin/bash
# Explain why PiNanas did not start. Usage: diagnose-containers.sh DIST_DIR [PRIVATE_LOGS_DIR]
#
# The output ends up in public logs: only print the fields listed here. Container logs, healthcheck commands and their
# output may hold secrets: they are only written to PRIVATE_LOGS_DIR, if given, and never printed.
# Always succeeds, to leave the result of the job unchanged.

exec 2>/dev/null # error messages are not under our control
cd "${1}" || exit 0
private_logs_dir="${2}"
kept_logs=5

echo "docker $(docker version --format '{{.Server.Version}}'), docker compose $(docker compose version --short)"
uptime
free -m
df -h --output=size,used,avail,pcent /

mapfile -t containers < <(docker compose ps --all --quiet)
echo "${#containers[@]} container(s)"

for container in "${containers[@]}" ; do
    docker inspect "${container}" --format '
{{- .Name}}: {{.State.Status}}, health={{if .State.Health}}{{.State.Health.Status}} failing_streak={{.State.Health.FailingStreak}}{{else}}none{{end}}
{{- ""}} restarts={{.RestartCount}} exit_code={{.State.ExitCode}} oom_killed={{.State.OOMKilled}}
{{- ""}} started={{.State.StartedAt}} finished={{.State.FinishedAt}}
{{- if .State.Health}}{{range .State.Health.Log}}
    probe at {{.Start.UTC.Format "2006-01-02T15:04:05Z"}}, {{.End.Sub .Start}}: exit_code={{.ExitCode}}{{end}}{{end}}'
done

if [[ -n "${private_logs_dir}" ]] ; then
    umask 077
    logs_dir="${private_logs_dir}/$(date -u +%Y%m%dT%H%M%SZ)"
    mkdir -p "${logs_dir}" && chmod 700 "${private_logs_dir}" || exit 0
    for container in "${containers[@]}" ; do
        name="$(docker inspect "${container}" --format '{{.Name}}')"
        docker inspect "${container}" --format '{{json .State}}' >"${logs_dir}/${name#/}.state.json"
        docker logs --timestamps "${container}" >"${logs_dir}/${name#/}.log" 2>&1
    done
    find "${private_logs_dir}" -mindepth 1 -maxdepth 1 -type d -name '20*Z' | sort | head -n "-${kept_logs}" \
        | xargs -r -d '\n' rm -rf --
    echo "Full logs kept on the host: $(basename "${private_logs_dir}")/$(basename "${logs_dir}")"
fi

exit 0
