#!/bin/bash
set -e

TEST_DIR="$(dirname "$(readlink -f "$0")")"
DIST_DIR="$(readlink -f "${1}")"
source "${TEST_DIR}/web-functions.sh"
source "${TEST_DIR}/import-settings.sh" "${DIST_DIR}/settings.yaml"

traefik_http="traefik-dashboard.${pinanas_domain}${http_port}"
traefik_https="traefik-dashboard.${pinanas_domain}${https_port}"

# setup external services
# a failed cleanup must not replace the exit status of the test
trap 'docker rm --force pinanas-ci-ext-services || warn "Cannot remove pinanas-ci-ext-services."' EXIT
docker run \
  -d --name pinanas-ci-ext-services \
  --network "$(basename ${DIST_DIR})_pinanas" \
  -l "traefik.enable=true" \
  -l "traefik.http.services.ext1.loadbalancer.server.port=80" \
  -l "traefik.http.services.ext2.loadbalancer.server.port=80" \
  -l "traefik.http.services.ext3.loadbalancer.server.port=80" \
  -l "traefik.http.services.ext4.loadbalancer.server.port=80" \
  httpd:2-alpine
sleep 10

# http -> https
web_expect "http://${traefik_http}" -c 301 -r "https://${traefik_https}/"
web_expect "https://${traefik_https}" -c 302 -r "https://${traefik_https}/dashboard/"
web_expect "https://${traefik_https}/dashboard/" -c 200

# api
api_expect "https://${traefik_https}/api/overview" -q '.http.services.total==18'
api_expect "https://${traefik_https}/api/overview" -q '.http.middlewares.total==18'
api_expect "https://${traefik_https}/api/overview" -q '.http.routers.total==27'
api_expect "https://${traefik_https}/api/overview" -q '.udp.routers.total==1'
api_expect "https://${traefik_https}/api/overview" -q '.udp.services.total==1'
# there are no UDP middlewares in Traefik
for entity in .{http,tcp}.{services,middlewares,routers} .udp.{services,routers} ; do
    api_expect "https://${traefik_https}/api/overview" -q "${entity}.warnings==0 and ${entity}.errors==0"
done

# external services
web_expect "http://ext1.${pinanas_domain}${http_port}" -c 301 -r "https://ext1.${pinanas_domain}${https_port}/"
html_expect "https://ext1.${pinanas_domain}${https_port}/" -r '<p>It works!</p>'
# the login page of Authelia sets its title with JavaScript: look for an attribute of its body
for sid in $(seq 2 4) ; do
    web_expect "http://ext${sid}.${pinanas_domain}${http_port}" -c 301 -r "https://ext${sid}.${pinanas_domain}${https_port}/"
    html_expect "https://ext${sid}.${pinanas_domain}${https_port}/" -r 'data-duoselfenrollment='
done
