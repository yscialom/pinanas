#!/usr/bin/env python3
"""Set up the administrator and the libraries of Jellyfin, before it is ever exposed.

The first visitor of a Jellyfin instance whose wizard is not completed becomes its administrator. This
script completes the wizard in a temporary container without network ('jellyfin-init'), then writes the
marker which the healthcheck of the 'jellyfin' service requires: without it, Traefik does not route
Jellyfin.

'bootstrap' runs the wizard. 'reset' empties the configuration folder of an unfinished bootstrap, whose
password is lost. Both do nothing once the marker exists.

The password of the administrator only ever lives in the memory of this process: it goes to curl through
its standard input, never to a file, an argument, the environment or the output.

Standard library only: this runs in the installer's container, and can be tested alone.
"""

import argparse
import json
import os
import re
import secrets
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ElementTree

CONTAINER = 'jellyfin-init'
LABEL = 'org.pinanas.init'
MARKER = '.pinanas-initialized'
ADMINISTRATOR = 'pinanas-system'
URL = 'http://localhost:8096'
CLIENT = 'MediaBrowser Client="pinanas-installer", Device="pinanas-installer", DeviceId="pinanas-installer", Version="1"'
LIBRARIES = (('Movies', 'movies', '/data/media/movies'), ('Series', 'tvshows', '/data/media/tvshows'))

# Same as test/pull-images.sh: seconds to wait before each new attempt, and what is worth a new attempt.
PULL_DELAYS = (5, 5, 10, 10, 20, 30, 40)
TRANSIENT_ERRORS = (
    r'toomanyrequests',
    r'429 Too Many Requests',
    r'retry-after: .*allowed: [0-9]',
    r'TLS handshake timeout',
    r'i/o timeout',
    r'context deadline exceeded',
    r'Client\.Timeout exceeded',
    r'connection timed out',
    r'connection reset by peer',
    r'dial tcp.*(connection refused|network is unreachable|no route to host|server misbehaving)',
    r'temporary failure in name resolution',
    r'(failed to copy|failed to do request|error pulling image).*EOF',
)


class Failure(Exception):
    """An expected error: its message is all the user needs."""


def say(message):
    print(message, flush=True)


class Installation:
    """Paths of the installation, as seen by this process (local) and by the Docker daemon (host)."""

    def __init__(self, local, host):
        self.local = os.path.abspath(local)
        self.host = os.path.abspath(host or local)
        self.data = os.path.join(self.local, 'jellyfin', 'data')
        self.config = os.path.join(self.data, 'config')
        self.marker = os.path.join(self.config, MARKER)
        self.database = os.path.join(self.config, 'data', 'data', 'jellyfin.db')

    def host_path(self, *parts):
        return os.path.join(self.host, *parts)

    def config_sources(self):
        """The paths under which the Docker daemon may report a mount of the configuration folder."""
        sources = {self.host_path('jellyfin', 'data', 'config')}
        real = os.path.realpath(self.config)
        local = os.path.realpath(self.local)
        if real.startswith(local + os.sep):
            sources.add(self.host + real[len(local):])
        else:  # a link to a folder elsewhere, mounted in the installer's container at the same path
            sources.add(real)
        return sources


#
## Docker
#

def docker(*arguments, data=None, check=True, timeout=300):
    """Run docker. The error message holds neither the arguments nor the input, which may be secret."""
    result = subprocess.run(['docker', *arguments], input=data, capture_output=True, text=True, timeout=timeout)
    if check and result.returncode != 0:
        raise Failure(f"'docker {arguments[0]}' failed with code {result.returncode}: {result.stderr.strip()}")
    return result


def containers():
    """The running containers, as described by 'docker inspect'."""
    identifiers = docker('ps', '--quiet', '--no-trunc').stdout.split()
    if not identifiers:
        return []
    result = docker('inspect', '--type', 'container', *identifiers, check=False)
    # A container may disappear between 'ps' and 'inspect': the others are still listed. After any other error, what
    # runs is unknown: nothing may be assumed.
    errors = result.stderr.strip().splitlines()
    if result.returncode != 0 and (not errors or any('no such' not in line.lower() for line in errors)):
        raise Failure(f"cannot inspect the running containers: {result.stderr.strip()}")
    return json.loads(result.stdout or '[]')


def is_inside(path, folder):
    return path == folder or path.startswith(folder.rstrip(os.sep) + os.sep)


def remove_leftover(installation):
    """Remove the 'jellyfin-init' container which a killed installer left, if it belongs to this installation."""
    result = docker('inspect', '--type', 'container', CONTAINER, check=False)
    if result.returncode != 0:
        if re.search('no such', result.stderr, re.IGNORECASE):
            return
        raise Failure(f"cannot look for a '{CONTAINER}' container: {result.stderr.strip()}")
    container = json.loads(result.stdout)[0]
    label = (container['Config'].get('Labels') or {}).get(LABEL)
    sources = [os.path.normpath(m.get('Source', '')) for m in container.get('Mounts') or []
               if m.get('Destination') == '/config']
    if label != installation.host or len(sources) != 1 or sources[0] not in installation.config_sources():
        raise Failure(f"a container named '{CONTAINER}' exists and does not belong to this installation: "
                      "it is left untouched. Remove it, or finish the installation which it belongs to.")
    say(f"Removing the '{CONTAINER}' container left by an interrupted installation.")
    docker('rm', '--force', CONTAINER)


def refuse_if_running(installation):
    sources = installation.config_sources()
    for container in containers():
        name = container['Name'].lstrip('/')
        mounted = [os.path.normpath(m['Source']) for m in container.get('Mounts') or [] if m.get('Source')]
        if any(is_inside(source, config) for source in mounted for config in sources):
            raise Failure(f"the running container '{name}' mounts {installation.host_path('jellyfin', 'data', 'config')}: "
                          "stop it first.")
        labels = container['Config'].get('Labels') or {}
        if name == 'jellyfin' and (labels.get('com.docker.compose.project.working_dir') == installation.host
                                   or any(is_inside(source, installation.host) for source in mounted)):
            raise Failure("the 'jellyfin' container of this installation is running: "
                          "stop it first ('docker compose stop jellyfin').")


#
## reset
#

def mount_points():
    with open('/proc/self/mountinfo') as mountinfo:
        # the kernel escapes spaces and the like as \ooo
        return [re.sub(r'\\([0-7]{3})', lambda m: chr(int(m.group(1), 8)), line.split()[4]) for line in mountinfo]


def check_location(installation):
    """The folder to empty is the expected one, and holds nothing of the media."""
    config = installation.config
    if os.path.islink(config):
        raise Failure(f"{config} is a symbolic link.")
    real = os.path.realpath(config)
    if real != os.path.join(os.path.realpath(installation.data), 'config'):
        raise Failure(f"{config} is not where it is expected: {real}.")

    media = os.path.join(installation.local, 'media')
    protected = [media] + [os.path.join(media, name) for name in ('movies', 'photos', 'tvshows')]
    for path in protected:
        for candidate in (path, os.path.realpath(path)):
            if is_inside(candidate, real) or is_inside(real, candidate) \
                    or is_inside(candidate, config) or is_inside(config, candidate):
                raise Failure(f"{config} overlaps the media ({candidate}).")

    for point in mount_points():
        if is_inside(point, real):
            raise Failure(f"{point} is a mount point.")


def check_never_served(installation):
    """No user but the one of an unfinished bootstrap, nothing played, no account linked."""
    with tempfile.TemporaryDirectory() as copy:
        try:
            for suffix in ('', '-wal'):
                if suffix == '' or os.path.exists(installation.database + suffix):
                    shutil.copyfile(installation.database + suffix, os.path.join(copy, 'jellyfin.db' + suffix))
            database = sqlite3.connect(os.path.join(copy, 'jellyfin.db'))
            try:
                tables = {row[0] for row in database.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
                if {'Users', 'UserData'} <= tables:
                    users = [row[0] for row in database.execute('SELECT Username FROM Users')]
                    played = database.execute('SELECT count(*) FROM UserData').fetchone()[0]
                else:
                    # Jellyfin creates its tables one after the other: interrupted, it leaves a part of them, all empty
                    for table in sorted(tables):
                        if not table.startswith(('__EFMigrations', 'sqlite_')) \
                                and database.execute(f'SELECT EXISTS (SELECT 1 FROM "{table}")').fetchone()[0]:
                            raise sqlite3.DatabaseError(f"unexpected schema, but '{table}' holds data")
                    users, played = [], 0
            finally:
                database.close()
        except (OSError, sqlite3.Error) as error:
            raise Failure(f"cannot read the database {installation.database}: {error}.") from None
    if len(users) > 1 or any(user not in (ADMINISTRATOR, 'abc') for user in users):
        raise Failure("the instance has users of its own.")
    if played:
        raise Failure("the instance holds playback data.")

    sso = os.path.join(installation.config, 'data', 'plugins', 'configurations', 'SSO-Auth.xml')
    if os.path.lexists(sso):
        try:
            links = ElementTree.parse(sso).getroot().iter('CanonicalLinks')
            if any(len(element) for element in links):
                raise Failure("accounts are linked to the single sign-on (CanonicalLinks).")
        except (OSError, ElementTree.ParseError) as error:
            raise Failure(f"cannot read {sso}: {error}.") from None


def reset(installation):
    if os.path.lexists(installation.marker):
        return
    remove_leftover(installation)
    refuse_if_running(installation)
    if not os.path.lexists(installation.database):
        return

    try:
        check_location(installation)
        check_never_served(installation)
        refuse_if_running(installation)
    except Failure as failure:
        raise Failure(f"refusing to reset Jellyfin, nothing was deleted: {failure}\n"
                      f"If this instance has been used, keep it: create the empty file "
                      f"{installation.host_path('jellyfin', 'data', 'config', MARKER)} by hand.") from None

    say(f"The bootstrap of Jellyfin was interrupted: emptying {installation.config} to start again.")
    with os.scandir(installation.config) as entries:
        for entry in list(entries):
            if entry.is_dir(follow_symlinks=False):
                shutil.rmtree(entry.path)
            else:
                os.unlink(entry.path)


#
## bootstrap
#

def warn_about_known_proxies(installation, subnet):
    """network.xml is written once: Jellyfin no longer trusts Traefik if the subnet of its network changed."""
    path = os.path.join(installation.config, 'network.xml')
    if not subnet or not os.path.exists(path):
        return
    try:
        proxies = [(element.text or '').strip()
                   for element in ElementTree.parse(path).getroot().findall('./KnownProxies/string')]
    except (OSError, ElementTree.ParseError) as error:
        say(f"WARNING: cannot read {path}: {error}.")
        return
    if subnet not in proxies:
        say(f"WARNING: the subnet of the 'jellyfin' network, {subnet}, is not in the KnownProxies of {path}: "
            "set it in Jellyfin (Dashboard > Networking > Known proxies), then restart Jellyfin.")


def pull(image):
    if docker('image', 'inspect', image, check=False).returncode == 0:
        return
    say(f"Pulling {image}.")
    for delay in (*PULL_DELAYS, None):
        result = docker('pull', '--quiet', image, check=False, timeout=3600)
        if result.returncode == 0:
            return
        if delay is None or not re.search('|'.join(TRANSIENT_ERRORS), result.stderr, re.IGNORECASE):
            raise Failure(f"cannot pull {image}: {result.stderr.strip()}")
        say(f"Transient registry error, new attempt in {delay}s.")
        time.sleep(delay)


def quote(value):
    """A value in a curl configuration file."""
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'


class Api:
    """The API of Jellyfin, through curl in the temporary container."""

    def __init__(self):
        self.token = None

    def call(self, method, path, body=None, expect=(200, 204)):
        """Return (status, body). The whole request goes to curl through its standard input."""
        authorization = CLIENT + (f', Token="{self.token}"' if self.token else '')
        lines = [f'url = {quote(URL + path)}', f'request = {quote(method)}',
                 f'header = {quote("Authorization: " + authorization)}']
        if body is not None:
            lines += ['header = "Content-Type: application/json"', f'data-raw = {quote(json.dumps(body))}']
        elif method == 'POST':
            lines.append('data-raw = ""')
        result = docker('exec', '--interactive', CONTAINER, 'curl', '--silent', '--show-error', '--max-time', '60',
                        '--write-out', r'\n%{http_code}', '--config', '-', data='\n'.join(lines) + '\n', check=False)
        if result.returncode != 0:
            raise Failure(f"Jellyfin: {method} {path.split('?')[0]}: curl failed with code {result.returncode}.")
        text, _, status = result.stdout.rpartition('\n')
        status = int(status)
        if expect and status not in expect:
            raise Failure(f"Jellyfin: {method} {path.split('?')[0]}: unexpected HTTP status {status}.")
        return status, text

    def get(self, path):
        return json.loads(self.call('GET', path)[1])


def wait_until_healthy(timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        state = docker('inspect', '--format', '{{.State.Running}}', CONTAINER).stdout.strip()
        if state != 'true':
            raise Failure(f"the '{CONTAINER}' container stopped:\n"
                          + docker('logs', '--tail', '30', CONTAINER, check=False).stdout)
        result = docker('exec', CONTAINER, 'curl', '--silent', '--fail', '--max-time', '5', URL + '/health',
                        check=False)
        if result.returncode == 0 and result.stdout.strip() == 'Healthy':
            return
        time.sleep(2)
    raise Failure(f"Jellyfin is still not healthy after {timeout}s.")


def configure(domain):
    api = Api()
    password = secrets.token_urlsafe(48)

    api.call('POST', '/Startup/Configuration', {
        'ServerName': f'media.{domain}', 'UICulture': 'en-US',
        'MetadataCountryCode': 'FR', 'PreferredMetadataLanguage': 'en'})
    api.call('GET', '/Startup/User')  # creates the user which the next request renames
    api.call('POST', '/Startup/User', {'Name': ADMINISTRATOR, 'Password': password})
    api.call('POST', '/Startup/RemoteAccess', {'EnableRemoteAccess': True})
    api.call('POST', '/Startup/Complete')

    session = json.loads(api.call('POST', '/Users/AuthenticateByName',
                                  {'Username': ADMINISTRATOR, 'Pw': password})[1])
    del password
    api.token = session['AccessToken']
    user = session['User']['Id']

    existing = {library['Name'] for library in api.get('/Library/VirtualFolders')}
    for name, kind, path in LIBRARIES:
        if name not in existing:
            api.call('POST', f'/Library/VirtualFolders?name={name}&collectionType={kind}&refreshLibrary=false',
                     {'LibraryOptions': {'PathInfos': [{'Path': path}],
                                         'SaveSubtitlesWithMedia': False, 'SaveLocalMetadata': False}})

    policy = api.get(f'/Users/{user}')['Policy']
    policy['IsHidden'] = True
    api.call('POST', f'/Users/{user}/Policy', policy)
    if any(public['Name'] == ADMINISTRATOR for public in api.get('/Users/Public')):
        raise Failure(f"'{ADMINISTRATOR}' is still listed on the login page.")

    api.call('POST', '/Sessions/Logout')
    api.call('GET', '/System/Info', expect=(401,))  # the token no longer works


def bootstrap(installation, options):
    warn_about_known_proxies(installation, options.subnet)
    if os.path.lexists(installation.marker):
        return
    remove_leftover(installation)
    refuse_if_running(installation)
    if os.path.lexists(installation.database):
        raise Failure(f"{installation.database} already exists: run 'reset' first.")
    pull(options.image)

    say("Setting up Jellyfin (administrator and libraries). This may take several minutes.")
    mounts = []
    for source, target, extra in (('jellyfin/data/config', '/config', ''), ('logs/jellyfin', '/config/log', ''),
                                  ('media', '/data/media', ',readonly')):
        mounts += ['--mount', f'type=bind,source={installation.host_path(source)},target={target}{extra}']
    identifier = None  # of the container which this run has created, the only one which it may remove
    try:
        identifier = docker('run', '--detach', '--name', CONTAINER, '--network', 'none', '--label', f'{LABEL}={installation.host}',
               '--env', f'PUID={options.puid}', '--env', f'PGID={options.pgid}', '--env', f'TZ={options.timezone}',
               *mounts, options.image).stdout.strip()
        wait_until_healthy(options.timeout)
        configure(options.domain)
        docker('stop', '--time', '60', CONTAINER)
        code = docker('inspect', '--format', '{{.State.ExitCode}}', CONTAINER).stdout.strip()
        if code != '0':
            raise Failure(f"Jellyfin did not stop cleanly (exit code {code}).")
    finally:
        if identifier:  # otherwise, the next run removes what may be left
            docker('rm', '--force', identifier, check=False)

    with open(installation.marker, 'w') as marker:
        marker.write('Jellyfin is set up. Without this file, the next run of the installer starts again.\n')
    say("Jellyfin is set up.")


def interrupted(number, _frame):
    raise Failure(f"interrupted by signal {number}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('command', choices=('reset', 'bootstrap'))
    parser.add_argument('--install-dir', required=True, help='installation directory, as seen by this script')
    parser.add_argument('--host-dir', help='installation directory on the Docker host, if it differs')
    parser.add_argument('--image', help='Jellyfin image (bootstrap)')
    parser.add_argument('--domain', help='pinanas.domain (bootstrap)')
    parser.add_argument('--subnet', help="subnet of the 'jellyfin' network (bootstrap)")
    parser.add_argument('--puid', default=str(os.getuid()))
    parser.add_argument('--pgid', default=str(os.getgid()))
    parser.add_argument('--timezone', default='Etc/UTC')
    parser.add_argument('--timeout', type=int, default=900, help='seconds to wait for Jellyfin to be healthy')
    options = parser.parse_args()
    if options.command == 'bootstrap' and not (options.image and options.domain):
        parser.error('bootstrap requires --image and --domain')

    for number in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(number, interrupted)

    installation = Installation(options.install_dir, options.host_dir)
    try:
        if options.command == 'reset':
            reset(installation)
        else:
            bootstrap(installation, options)
    except (Failure, OSError, subprocess.TimeoutExpired) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
