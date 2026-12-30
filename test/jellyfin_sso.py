#!/usr/bin/env python3
"""Drive the single sign-on of Jellyfin in a real browser (Playwright), from the outside.

Run in the Playwright image; see test/test-jellyfin.sh. Exit status 0 only if every check passed.
The users and passwords are the public test ones of test/settings.yaml.d/ci.yaml.
"""
import argparse
import json
import secrets
import sys
import time
import urllib.error
import urllib.request

from playwright.sync_api import sync_playwright

CLIENT = 'MediaBrowser Client="pinanas-test", Device="test", DeviceId="{}", Version="1"'
# Traefik only lets a few sign-ins through per address: leave the bucket refill between two of them
PAUSE = 20

failures = []


def check(condition, message):
    print(('  ok: ' if condition else 'FAIL: ') + message, flush=True)
    if not condition:
        failures.append(message)


class Jellyfin:
    """HTTP API of Jellyfin. The certificate is the one of Let's Encrypt's staging server: not checked here."""

    def __init__(self, url):
        self.url = url.rstrip('/')

    def call(self, method, path, body=None, token=None, device='api'):
        authorization = CLIENT.format(device) + (', Token="{}"'.format(token) if token else '')
        request = urllib.request.Request(
            self.url + path, method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={'Authorization': authorization, 'Content-Type': 'application/json'})
        import ssl
        context = ssl._create_unverified_context()
        try:
            with urllib.request.urlopen(request, context=context, timeout=30) as response:
                payload = response.read()
                return response.status, json.loads(payload) if payload else None
        except urllib.error.HTTPError as error:
            return error.code, None


class Login:
    """One sign-in through the button of the login page, in a fresh browser context."""

    def __init__(self, browser, url):
        self.context = browser.new_context(ignore_https_errors=True)
        self.page = self.context.new_page()
        self.url = url
        self.refusals = []
        self.context.on('response', self._watch)

    def _watch(self, response):
        if '/sso/' in response.url and response.status >= 400:
            self.refusals.append(response.status)

    def authelia(self, user, password):
        self.page.wait_for_selector('#username-textfield', timeout=60000)
        self.page.fill('#username-textfield', user)
        self.page.fill('#password-textfield', password)
        self.page.click('#sign-in-button')

    def from_button(self, user, password):
        self.page.goto(self.url + '/web/')
        self.page.wait_for_selector('.loginDisclaimer button', timeout=60000)
        self.page.click('.loginDisclaimer button')
        self.authelia(user, password)

    def session(self, timeout=60):
        """The access token stored by jellyfin-web, or None if the sign-in was refused."""
        end = time.time() + timeout
        while time.time() < end and not self.refusals:
            try:
                stored = self.page.evaluate('localStorage.getItem("jellyfin_credentials")')
                server = json.loads(stored or '{}').get('Servers', [{}])[0]
                if server.get('AccessToken'):
                    return server['AccessToken']
            except Exception:  # the page is navigating
                pass
            self.page.wait_for_timeout(500)
        return None

    def close(self):
        self.context.close()


def sign_in(browser, args, user, admin):
    print('sign-in of {} from the web interface'.format(user))
    time.sleep(PAUSE)
    login = Login(browser, args.url)
    login.from_button(user, args.passwords[user])
    token = login.session()
    check(token is not None, '{} is signed in (refusals: {})'.format(user, login.refusals))
    check(len(login.context.pages) == 1, 'no other window was opened')
    me = None
    if token:
        status, me = args.api.call('GET', '/Users/Me', token=token)
        check(status == 200 and me['Name'] == user, 'the session belongs to {}'.format(user))
        check(me['Policy']['IsAdministrator'] is admin, '{} administrator: {}'.format(user, admin))
        status, views = args.api.call('GET', '/UserViews', token=token)
        check(status == 200, '{} can list the libraries'.format(user))
    login.close()
    return token, me


def adoption(browser, args):
    """A local account with the name of an SSO user must be neither taken over nor changed."""
    admin_token, _ = sign_in(browser, args, args.admin, True)
    if not admin_token:
        return
    status, local = args.api.call('POST', '/Users/New', {'Name': args.user, 'Password': secrets.token_urlsafe(24)},
                                  token=admin_token)
    check(status == 200, 'create a local account named {}'.format(args.user))
    if status != 200:
        return
    print('sign-in of {} while a local account has the same name'.format(args.user))
    time.sleep(PAUSE)
    login = Login(browser, args.url)
    login.from_button(args.user, args.passwords[args.user])
    check(login.session() is None and 409 in login.refusals, 'refused with 409 (got {})'.format(login.refusals))
    login.close()
    status, after = args.api.call('GET', '/Users/' + local['Id'], token=admin_token)
    check(status == 200 and after['Policy'] == local['Policy'], 'the local account is unchanged')
    status, _ = args.api.call('DELETE', '/Users/' + local['Id'], token=admin_token)
    check(status == 204, 'delete the local account')


def quick_connect(browser, args):
    print('Quick Connect, approved by {}'.format(args.user))
    time.sleep(PAUSE)
    status, request = args.api.call('POST', '/QuickConnect/Initiate', device='tv')
    check(status == 200, 'an application gets a code (HTTP {})'.format(status))
    if status != 200:
        return
    login = Login(browser, args.url)
    login.page.goto(args.url + '/sso/OID/start/Authelia?qc=' + request['Code'])
    login.authelia(args.user, args.passwords[args.user])
    login.page.get_by_role('button', name='Authorize').click(timeout=60000)
    connected = False
    for _ in range(30):
        _, state = args.api.call('GET', '/QuickConnect/Connect?secret=' + request['Secret'], device='tv')
        connected = bool(state and state.get('Authenticated'))
        if connected:
            break
        time.sleep(1)
    check(connected, 'the code is approved (refusals: {})'.format(login.refusals))
    if connected:
        status, result = args.api.call('POST', '/Users/AuthenticateWithQuickConnect', {'Secret': request['Secret']},
                                       device='tv')
        check(status == 200 and result['User']['Name'] == args.user,
              'the application is signed in as {}'.format(args.user))
    login.close()


def passwords(browser, args):
    """SSO accounts, and the account of the installer, have no usable password."""
    for name in list(args.passwords) + ['pinanas-system']:
        for password in ['', secrets.token_urlsafe(24), args.passwords.get(name, 'pinanas-system')]:
            status, _ = args.direct.call('POST', '/Users/AuthenticateByName', {'Username': name, 'Pw': password})
            check(status == 401, 'password sign-in of {} refused (HTTP {})'.format(name, status))


def refused(browser, args):
    print('sign-in of {} must be refused'.format(args.user))
    time.sleep(PAUSE)
    login = Login(browser, args.url)
    login.from_button(args.user, args.passwords[args.user])
    check(login.session() is None and login.refusals, 'refused (got {})'.format(login.refusals))
    login.close()


def web(browser, args):
    _, admin = sign_in(browser, args, args.admin, True)
    _, user = sign_in(browser, args, args.user, False)
    if admin and user:
        print('USER_IDS {} {}'.format(admin['Id'], user['Id']))


def expect_admin(browser, args):
    sign_in(browser, args, args.user, args.is_admin == 'true')


def main():
    scenarios = {'adoption': adoption, 'web': web, 'quick-connect': quick_connect, 'passwords': passwords,
                 'refused': refused, 'expect-admin': expect_admin}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('scenarios', nargs='+', choices=scenarios)
    parser.add_argument('--url', required=True, help='public URL of Jellyfin')
    parser.add_argument('--direct', required=True,
                        help='URL of Jellyfin itself: wrong passwords sent through Traefik would get us banned')
    parser.add_argument('--admin', default='johndoe')
    parser.add_argument('--user', default='janedoe')
    parser.add_argument('--password', action='append', default=[], metavar='USER=PASSWORD', required=True)
    parser.add_argument('--is-admin', choices=['true', 'false'], default='false')
    args = parser.parse_args()
    args.url = args.url.rstrip('/')
    args.passwords = dict(p.split('=', 1) for p in args.password)
    args.api = Jellyfin(args.url)
    args.direct = Jellyfin(args.direct)
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch()
        for name in args.scenarios:
            try:
                scenarios[name](browser, args)
            except Exception as error:
                check(False, '{}: {}'.format(name, str(error).splitlines()[0]))
        browser.close()
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
