#!/usr/bin/env python3
"""Test src/install/operations/jellyfin/init.py alone, against the pinned Jellyfin image.

Usage: test-jellyfin-init.py [IMAGE]

It runs on installations of its own, in a temporary folder, with containers without network. It uses the
container name 'jellyfin-init': do not run it while the installer is running.
"""

import contextlib
import glob
import importlib.util
import io
import os
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
import types

sys.dont_write_bytecode = True
REPOSITORY = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
INIT = os.path.join(REPOSITORY, 'src/install/operations/jellyfin/init.py')
TEMPLATE = os.path.join(REPOSITORY, 'src/install/modules/docker-compose.jellyfin.yaml.j2')
SUBNET = '172.28.0.0/16'


def load():
    specification = importlib.util.spec_from_file_location('init', INIT)
    module = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(module)
    return module


def bootstrap_arguments(installation, image):
    return ['--install-dir', installation, '--image', image, '--domain', 'example.test', '--subnet', SUBNET]


#
## A process which kills itself in the middle of the bootstrap: test-jellyfin-init.py --kill POINT ARGS...
#

def killed_bootstrap(point, arguments):
    """POINT is 'run' or 'stop' (after this docker command), a number of API requests, or 'run+SECONDS'."""
    init = load()
    docker, call, requests = init.docker, init.Api.call, [0]

    def die():
        os.kill(os.getpid(), signal.SIGKILL)

    def killing_docker(*args, **kwargs):
        result = docker(*args, **kwargs)
        if args[0] == point:
            die()
        if args[0] == 'run' and point.startswith('run+'):
            time.sleep(float(point[4:]))
            die()
        return result

    def killing_call(self, *args, **kwargs):
        result = call(self, *args, **kwargs)
        requests[0] += 1
        if point == 'term':
            os.kill(os.getpid(), signal.SIGTERM)
        if point == str(requests[0]):
            die()
        return result

    init.docker, init.Api.call = killing_docker, killing_call
    sys.argv = [INIT, 'bootstrap', *arguments]
    sys.exit(init.main())


if sys.argv[1:2] == ['--kill']:
    killed_bootstrap(sys.argv[2], sys.argv[3:])


#
## Helpers
#

IMAGE = sys.argv[1] if len(sys.argv) > 1 else re.search(r'image: (\S+)', open(TEMPLATE).read()).group(1)
WORK = tempfile.mkdtemp(prefix='pinanas-test-jellyfin-')
failures = []


def check(condition, message):
    print(f"  {'ok  ' if condition else 'FAIL'} {message}", flush=True)
    if not condition:
        failures.append(message)


def docker(*args):
    return subprocess.run(['docker', *args], capture_output=True, text=True)


def exists(container):
    return docker('inspect', '--type', 'container', container).returncode == 0


def new_installation(name):
    path = os.path.join(WORK, name)
    for folder in ('jellyfin/data/config', 'logs/jellyfin', 'media/movies', 'media/tvshows', 'media/photos'):
        os.makedirs(os.path.join(path, folder), exist_ok=True)
    with open(os.path.join(path, 'jellyfin/data/config/network.xml'), 'w') as network:
        network.write(f'<NetworkConfiguration><KnownProxies><string>{SUBNET}</string></KnownProxies>'
                      '</NetworkConfiguration>')
    return path


def run(command, installation, *extra):
    arguments = bootstrap_arguments(installation, IMAGE) if command == 'bootstrap' else ['--install-dir', installation]
    return subprocess.run([sys.executable, '-I', INIT, command, *arguments, *extra], capture_output=True, text=True)


def database(installation):
    return os.path.join(installation, 'jellyfin/data/config/data/data/jellyfin.db')


def query(installation, statement):
    with tempfile.TemporaryDirectory() as copy:
        for path in glob.glob(database(installation) + '*'):
            shutil.copy(path, copy)
        with contextlib.closing(sqlite3.connect(os.path.join(copy, 'jellyfin.db'))) as connection:
            return connection.execute(statement).fetchall()


def snapshot(installation):
    """Every file of the installation, with its size and date."""
    found = {}
    for folder, folders, files in os.walk(installation):
        for name in folders + files:
            status = os.lstat(os.path.join(folder, name))
            found[os.path.join(folder, name)] = (status.st_size, status.st_mtime_ns)
    return found


def check_set_up(installation):
    check(os.path.isfile(os.path.join(installation, 'jellyfin/data/config/.pinanas-initialized')), 'marker written')
    check(query(installation, 'SELECT Username FROM Users') == [('pinanas-system',)], 'one user, pinanas-system')
    check(query(installation, 'SELECT count(*) FROM UserData') == [(0,)], 'UserData is empty')
    check(not exists('jellyfin-init'), "no 'jellyfin-init' left")


#
## Tests
#

def test_bootstrap_hides_password():
    """In the test's own process, to know the password and look for it everywhere."""
    print('bootstrap, and no trace of the password')
    installation = new_installation('password')
    init = load()
    passwords, arguments, logs = [], [], []
    original_run, original_docker = subprocess.run, init.docker

    def token_urlsafe(size):
        passwords.append(os.urandom(size).hex())
        return passwords[-1]

    def recording_run(command, *args, **kwargs):
        arguments.append(' '.join(command) + repr(kwargs.get('env')))
        return original_run(command, *args, **kwargs)

    def recording_docker(*args, **kwargs):
        if args[:2] == ('rm', '--force'):
            output = original_docker('logs', 'jellyfin-init', check=False)
            inspect = original_docker('inspect', 'jellyfin-init', check=False)
            logs.append(output.stdout + output.stderr + inspect.stdout)
        return original_docker(*args, **kwargs)

    init.secrets = types.SimpleNamespace(token_urlsafe=token_urlsafe)
    init.subprocess = types.SimpleNamespace(run=recording_run, TimeoutExpired=subprocess.TimeoutExpired)
    init.docker = recording_docker
    output = io.StringIO()
    sys.argv = [INIT, 'bootstrap', *bootstrap_arguments(installation, IMAGE)]
    with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
        status = init.main()
    check(status == 0, f'bootstrap succeeds {output.getvalue() if status else ""}')
    check_set_up(installation)
    check(len(passwords) == 1 and len(logs) == 1 and logs[0], 'password and container logs captured')
    password = passwords[0].encode()
    check(not any(password.decode() in text for text in arguments + logs + [output.getvalue()]),
          'password absent from arguments, environment, output, container logs and inspection')
    leaks = []
    for folder, _, files in os.walk(installation):
        for name in files:
            with open(os.path.join(folder, name), 'rb') as content:
                if password in content.read():
                    leaks.append(name)
    check(not leaks, f'password absent from every file {leaks}')

    before = snapshot(installation)
    check(run('reset', installation).returncode == 0 and run('bootstrap', installation).returncode == 0
          and snapshot(installation) == before, 'with the marker, reset and bootstrap do nothing')
    result = run('bootstrap', installation, '--subnet', '10.9.8.0/24')
    check(result.returncode == 0 and 'WARNING' in result.stdout, 'warning when the subnet changed, despite the marker')
    return installation


def test_interruptions():
    # before Jellyfin is healthy, after each API request, then after its stop
    for point in ['run', 'run+1', 'run+3', 'run+5'] + [str(n) for n in range(1, 15)] + ['stop']:
        print(f'bootstrap killed at: {point}')
        installation = new_installation(f'kill-{point}')
        result = subprocess.run([sys.executable, '-I', __file__, '--kill', point,
                                 *bootstrap_arguments(installation, IMAGE)], capture_output=True, text=True)
        if result.returncode == 0 and point.isdigit():
            print('  (fewer requests than this: nothing left to interrupt)')
            check(int(point) > 8, 'the bootstrap has at least eight requests')
            continue
        check(result.returncode == -signal.SIGKILL, f'killed {result.stderr if result.returncode >= 0 else ""}')
        check(exists('jellyfin-init'), "'jellyfin-init' survives")
        result = run('reset', installation)
        check(result.returncode == 0, f'reset passes {result.stderr}')
        result = run('bootstrap', installation)
        check(result.returncode == 0, f'bootstrap starts again {result.stderr}')
        check_set_up(installation)

    # about half a second long, too short for the 'run+' points above to stop there each time
    print('bootstrap killed while Jellyfin creates its tables')
    for name, tables in (('none', ()), ('migrations', ('__EFMigrationsHistory',)),
                         ('no-users', ('__EFMigrationsHistory', 'ActivityLogs')),
                         ('no-userdata', ('__EFMigrationsHistory', 'ActivityLogs', 'Users'))):
        installation = new_installation(f'tables-{name}')
        os.makedirs(os.path.dirname(database(installation)))
        with contextlib.closing(sqlite3.connect(database(installation))) as connection:
            for table in tables:
                connection.execute(f'CREATE TABLE {table} (Id TEXT)')
            if tables:
                connection.execute("INSERT INTO __EFMigrationsHistory VALUES ('x')")
            connection.commit()
        result = run('reset', installation)
        check(result.returncode == 0 and not os.path.exists(database(installation)),
              f'reset passes: {name} {result.stderr}')

    print('bootstrap terminated (SIGTERM)')
    installation = new_installation('term')
    result = subprocess.run([sys.executable, '-I', __file__, '--kill', 'term',
                             *bootstrap_arguments(installation, IMAGE)], capture_output=True, text=True)
    check(result.returncode == 1 and not exists('jellyfin-init'), f"'jellyfin-init' is removed {result.stderr}")


def refused(installation, reason):
    before = snapshot(installation)
    result = run('reset', installation)
    check(result.returncode == 1 and reason in result.stderr and snapshot(installation) == before,
          f'refused, nothing deleted: {reason} {"" if reason in result.stderr else result.stderr}')


def test_guard(used):
    """Each case starts from a copy of a bootstrapped instance which lost its marker."""
    def copy(name):
        path = os.path.join(WORK, name)
        shutil.copytree(used, path, symlinks=True)
        os.remove(os.path.join(path, 'jellyfin/data/config/.pinanas-initialized'))
        return path

    def alter(installation, *statements):
        with contextlib.closing(sqlite3.connect(database(installation))) as connection:
            for statement in statements:
                connection.execute(*statement) if isinstance(statement, tuple) else connection.execute(statement)
            connection.commit()

    def insert(installation, table, **values):
        """A row holding the given values, and placeholders in the other mandatory columns."""
        for _, column, kind, mandatory, default, _ in query(installation, f'PRAGMA table_info({table})'):
            if mandatory and default is None and column not in values:
                values[column] = 'x' if kind == 'TEXT' else 7
        alter(installation, (f'INSERT INTO {table} ({",".join(values)}) VALUES ({",".join("?" * len(values))})',
                             list(values.values())))

    print('reset refuses any instance which has served')
    case = copy('second-user')
    insert(case, 'Users', Id='00000000-0000-0000-0000-000000000001', Username='johndoe', InternalId=42)
    refused(case, 'users of its own')
    case = copy('renamed-user')
    alter(case, "UPDATE Users SET Username = 'johndoe'")
    refused(case, 'users of its own')
    case = copy('playback')
    insert(case, 'UserData')
    refused(case, 'playback data')
    case = copy('linked')
    configurations = os.path.join(case, 'jellyfin/data/config/data/plugins/configurations')
    os.makedirs(configurations, exist_ok=True)
    with open(os.path.join(configurations, 'SSO-Auth.xml'), 'w') as sso:
        sso.write('<PluginConfiguration><CanonicalLinks><item/></CanonicalLinks></PluginConfiguration>')
    refused(case, 'CanonicalLinks')
    with open(os.path.join(configurations, 'SSO-Auth.xml'), 'w') as sso:
        sso.write('<PluginConfiguration>')
    refused(case, 'cannot read')
    case = copy('garbage')
    for path in glob.glob(database(case) + '*'):
        os.remove(path)
    with open(database(case), 'w') as content:
        content.write('not a database' * 100)
    refused(case, 'cannot read the database')
    case = copy('schema')
    alter(case, 'ALTER TABLE UserData RENAME TO Other')
    refused(case, 'cannot read the database')

    print('reset refuses a folder which is not the expected one')
    case = copy('config-link')
    config = os.path.join(case, 'jellyfin/data/config')
    os.rename(config, config + '.real')
    os.symlink('config.real', config)
    refused(case, 'symbolic link')
    case = copy('media-inside')
    shutil.rmtree(os.path.join(case, 'media'))
    os.symlink('jellyfin/data/config/data', os.path.join(case, 'media'))
    refused(case, 'overlaps the media')
    case = copy('media-around')
    shutil.rmtree(os.path.join(case, 'media'))
    os.symlink('jellyfin', os.path.join(case, 'media'))
    refused(case, 'overlaps the media')
    case = copy('movies-inside')
    os.rmdir(os.path.join(case, 'media/movies'))
    os.symlink('../jellyfin/data/config/data', os.path.join(case, 'media/movies'))
    refused(case, 'overlaps the media')

    # mounting needs privileges, and a container named 'jellyfin' may exist: fake what init.py reads
    def refused_in_process(installation, reason, name, fake):
        init = load()
        setattr(init, name, fake)
        before, output = snapshot(installation), io.StringIO()
        sys.argv = [INIT, 'reset', '--install-dir', installation]
        with contextlib.redirect_stderr(output):
            status = init.main()
        check(status == 1 and reason in output.getvalue() and snapshot(installation) == before,
              f'refused, nothing deleted: {reason}')

    case = copy('mount-point')
    refused_in_process(case, 'is a mount point', 'mount_points',
                       lambda: [os.path.join(case, 'jellyfin/data/config/cache')])
    refused_in_process(case, "the 'jellyfin' container of this installation", 'containers', lambda: [
        {'Name': '/jellyfin', 'Mounts': [], 'Config': {'Labels': {'com.docker.compose.project.working_dir': case}}}])

    print('reset refuses while a container runs')
    case = copy('running')
    docker('run', '--detach', '--name', 'jfl2-test-running', '--network', 'none', '--entrypoint', 'sleep',
           '--volume', f'{case}/jellyfin/data/config:/config', IMAGE, '600')
    try:
        refused(case, "'jfl2-test-running' mounts")
    finally:
        docker('rm', '--force', 'jfl2-test-running')

    print("a 'jellyfin-init' of someone else is left untouched")
    docker('run', '--detach', '--name', 'jellyfin-init', '--network', 'none', '--entrypoint', 'sleep', IMAGE, '600')
    try:
        refused(case, 'does not belong to this installation')
        check(run('bootstrap', case).returncode == 1 and exists('jellyfin-init'), 'by bootstrap too')
    finally:
        docker('rm', '--force', 'jellyfin-init')
    # the right label is not enough: the folder mounted must be the one of the installation
    docker('run', '--detach', '--name', 'jellyfin-init', '--network', 'none', '--label', f'org.pinanas.init={case}',
           '--volume', f'{used}/jellyfin/data/config:/config', '--entrypoint', 'sleep', IMAGE, '600')
    try:
        refused(case, 'does not belong to this installation')
    finally:
        docker('rm', '--force', 'jellyfin-init')

    print("a 'jellyfin-init' which takes the name during the bootstrap is left untouched")
    installation = new_installation('name-taken')
    docker('run', '--detach', '--name', 'jellyfin-init', '--network', 'none', '--entrypoint', 'sleep', IMAGE, '600')
    try:
        init = load()
        init.remove_leftover = lambda _: None  # as if the container appeared just after it
        sys.argv = [INIT, 'bootstrap', *bootstrap_arguments(installation, IMAGE)]
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = init.main()
        check(status == 1 and "'docker run' failed" in output.getvalue() and exists('jellyfin-init'),
              f'docker run fails, the container is still there {output.getvalue()}')
    finally:
        docker('rm', '--force', 'jellyfin-init')

    print("reset refuses when the running containers cannot be inspected")
    init = load()
    original = init.docker

    def failing_docker(*args, **kwargs):
        if args[0] == 'ps':
            return subprocess.CompletedProcess(args, 0, 'abc\n', '')
        if args[0] == 'inspect' and args[-1] == 'abc':
            return subprocess.CompletedProcess(args, 1, '', 'Cannot connect to the Docker daemon\n')
        return original(*args, **kwargs)

    init.docker = failing_docker
    before, output = snapshot(case), io.StringIO()
    sys.argv = [INIT, 'reset', '--install-dir', case]
    with contextlib.redirect_stderr(output):
        status = init.main()
    check(status == 1 and 'cannot inspect' in output.getvalue() and snapshot(case) == before,
          f'refused, nothing deleted {output.getvalue()}')

    print('bootstrap never runs over an existing database')
    result = run('bootstrap', case)
    check(result.returncode == 1 and "run 'reset' first" in result.stderr, 'refused')

    print('reset passes through a linked jellyfin/data, and never follows links')
    case = copy('data-link')
    os.rename(os.path.join(case, 'jellyfin/data'), os.path.join(WORK, 'disk'))
    os.symlink(os.path.join(WORK, 'disk'), os.path.join(case, 'jellyfin/data'))
    with open(os.path.join(case, 'media/movies/film.mp4'), 'w') as film:
        film.write('film')
    os.symlink(os.path.join(case, 'media/movies'), os.path.join(case, 'jellyfin/data/config/link-to-media'))
    result = run('reset', case)
    check(result.returncode == 0 and os.listdir(os.path.join(case, 'jellyfin/data/config')) == [],
          f'the folder is emptied {result.stderr}')
    check(os.path.isfile(os.path.join(case, 'media/movies/film.mp4')), 'the media are untouched')
    result = run('bootstrap', case)
    check(result.returncode == 0, f'bootstrap starts again {result.stderr}')
    check_set_up(case)


if exists('jellyfin-init'):
    sys.exit("A 'jellyfin-init' container exists: not running.")
try:
    used_installation = test_bootstrap_hides_password()
    test_interruptions()
    test_guard(used_installation)
finally:
    # the container which a failed test may have left is ours: none existed before
    docker('rm', '--force', 'jellyfin-init')
    shutil.rmtree(WORK, ignore_errors=True)

print(f'{len(failures)} failure(s)')
sys.exit(1 if failures else 0)
