PiNanas Installation procedure
=============================

Requirements
------------

### Hardware

PiNanas will need a linux-based host, with:
- 32 GB free disk space
- 4 GB RAM, 8GB suggested
- An access to Internet
- Optionnally: a GPU suited to your needs (video transcoding & playing)

### Software

During installation or operation, PiNanas requires:
- GNU utils
- docker and its compose plugin (`docker compose`)
- a wildcard (sub)domain name (e.g. `*.home.example.com`); read
[How to get a domain name?](get-a-domain-name.md "docs/get-a-domain-name.md") for more information.

### Operating Systems

Have been tested: Debian, Ubuntu, Raspbian. PiNanas is expected to be compatible with a wide range of
linux-based OS. Please do try new ones and [report](https://github.com/yscialom/pinanas/issues) your findings.

### Architectures

Both amd64 and arm are supported; Jellyfin requires a 64-bit system (`x86_64` or `aarch64`). Please [report](https://github.com/yscialom/pinanas/issues) any findings regarding a
specific version of amd64 or arm.


Download
--------

### Download

#### Direct download
Go and download our [latest release](https://github.com/yscialom/pinanas/releases) Source code.
Unzip the content of `pinanas-$version/` anywhere on your PiNanas host. The following will assume you unzipped it in
`/path/to/pinanas`.

#### Via git
From your PiNanas host, anywhere:
```bash
git clone --depth 1 --branch master https://github.com/yscialom/pinanas.git
```
The following will assume you clonned it in `/path/to/pinanas`.


User
----

You are free to run PiNanas with any user with:
- rights on the docker daemon, and
- read rights on the `/path/to/pinanas` directory.
`root` is a possibility, although not recommended.

For instance, create a `pinanas` user:
```bash
sudo useradd --groups docker --system pinanas
```


PiNanas installation directory
------------------------------

Create the installation directory for PiNanas. The following will assume it is `/opt/pinanas`.
```bash
sudo mkdir -p /opt/pinanas
sudo chown pinanas:pinanas /opt/pinanas
```

### Storing data on other disks
Directories in the installation directory can be symbolic links to directories stored elsewhere, for instance on another
disk:
```bash
ln -s /mnt/disk/media /opt/pinanas/media
```
- The target must exist and be owned by the user running the installation.
- Link the whole `media` directory, not its content: links _inside_ a directory used by a service (e.g. `media/movies`)
  are broken from this service's point of view.
- Jellyfin keeps its accounts, its database, the metadata (images) and the transcoded videos under `jellyfin/data`,
  which grows with your library: link `jellyfin/data` to a large disk before the first installation.


Settings
--------

### Define your settings
In the instalation directory, create a file `settings.yaml` from [`src/configure/settings.yaml.sample`](/src/configure/settings.yaml.sample)
and fill in all mandatory values:
```bash
cd /opt/pinanas
cp /path/to/pinanas/src/configure/settings.yaml.sample settings.yaml
chmod 600 settings.yaml # contains passwords
nano settings.yaml
```

Save and exit.

### DNS Provider
PiNanas needs delegation on your domain name. To this end, you must create and fill in the appropriate variables to
PiNanas. Read [DNS Provider Variables](dns-provider-variables.md "docs/dns-provider-variables.md") for a complete
guide.

### Special care needed on `settings.yaml`
This file is both _secret_ and _precious_. It contains passwords to both PiNanas administration and to
external services. As such, it must be kept private, only readable to user having administration rights on the PiNanas
host, and the `pinanas` user itself. If you run PiNanas on a disposable virtual machine, make a copy of `settings.yaml`
and store it properly on a second device.

Ideally, `settings.yaml` is built upon deployment and secrets are kept by a dedicated tool.


Install
-------

From your installation directory, run `src/install/installer.sh`:
```bash
cd /opt/pinanas
/path/to/pinanas/src/install/installer.sh
```
If you made important changes to `settings.yaml` and want to regenerate PiNanas, run with `--force`:
```bash
cd /opt/pinanas
/path/to/pinanas/src/install/installer.sh --force
```

Your installation is now complete.

Upgrading an installation running Immich v2? Read [Upgrading Immich](UPGRADE-immich.md) first.

Upgrading an installation running Jellyfin 10? Read [Upgrading Jellyfin](UPGRADE-jellyfin.md) first.

Upgrading from v1.2.0 or older? Read [Keeping the applications of Nextcloud](UPGRADE-nextcloud-apps.md) first.

Upgrading from v1.0.0 to v1.2.0? Read [Changing the OpenID Connect secret of Nextcloud](UPGRADE-nextcloud-oidc.md)
first.


Start
-----

From your installation directory, run `docker compose up -d`:
```bash
cd /opt/pinanas
docker compose up -d
```

### First Start

The first start of PiNanas can be slow, especially on low-end hardware. To better monitor it, you have:
- `/path/to/pinanas/test/wait-for-containers.sh`: this script gives you information on containers, their status and
  health.
- Traefik dashboard: go to `https://traefik-dashboard.home.example.com` (replace `home.example.com` with your actual
domain). This dashboard will help you troubleshoot missing services, routers, ...
- Netdata: go to `https://resources.home.example.com` (replace `home.example.com` with your actual domain). This
monitoring tool will help you follow hardware and software resources consumption on your PiNanas host.

### Setting up your personnal dashboard

Heimdall has been selected as PiNanas dashboard. It is a simple and great page to access and quicky check the status
of all of PiNanas services. Go to `https://apps.home.example.com` (replace `home.example.com` with your actual domain):
PiNanas applications and your external services are already there. They are added at the first start only, so you can
freely edit, move or remove them.

Traefik and Netdata tiles display statistics. AdGuard Home, Nextcloud, Immich and Jellyfin can too, but they require
credentials: click the ![Heimdall Application List button](res/heimdall-application-list.png) button, edit the
application, enable its configuration and fill in its credentials. Prefer dedicated credentials with limited rights:
every user of PiNanas can access Heimdall.

### Sign in with Authelia

When possible, we have set services to use Authelia as its authentification manager. Some tools, like Nextcloud,
allow authentification by Authelia or internally. If possible, always use Authelia for a fully secured and
centralized authentification system.

Some services require a two-factor authentification
([2FA](https://en.wikipedia.org/wiki/Multi-factor_authentication "Wikipedia — Multi-factor authentication")). To
access to those tool, set up Authelia 2FA. Read
[Authelia — One Time Password](https://www.authelia.com/overview/authentication/one-time-password/) for a complete
guide on how to setup your second-factor authentification.


Jellyfin
--------

The installer sets up Jellyfin before it is ever reachable: an administrator, `pinanas-system`, and two libraries,
`Movies` (`media/movies`) and `Series` (`media/tvshows`). Jellyfin only reads the media. New files are found by the
first scan, one hour after the start; to scan at once, use _Dashboard → Scan all libraries_.

`pinanas-system` exists because Jellyfin needs an administrator. Its password is random and is not kept: nobody knows it,
and the account is hidden from the login page. The login `pinanas-system` is therefore reserved, and must not be used in
`settings.yaml`.

Jellyfin is only reachable (`healthy`) once set up. If the installer was interrupted, run it again: it empties
`jellyfin/data/config` and starts over. It refuses to do so if this folder has been used.

### Signing in

Open `https://media.home.example.com` and click **Sign in with Authelia**: every PiNanas user has access to every
library. Do not type your PiNanas password in the form of Jellyfin: these accounts have no password which Jellyfin
accepts, and repeated attempts get your address banned.

Jellyfin is reachable from the Internet and is not behind the Authelia portal: it asks Authelia to identify users itself
(single sign-on). Two consequences:

- The second factor is not asked: a Jellyfin administrator signs in with one factor (the password of PiNanas).
- Failed sign-ins are limited per address (rate limit), and banned by fail2ban after 10 failures in 10 minutes, for
  10 minutes at first and longer on recurrence. A ban covers every service of PiNanas; the local network is never
  banned. A malicious web page can make its visitor's browser send wrong passwords, and so get that visitor banned: this
  is inherent to banning on failures. To unban: `docker exec fail2ban fail2ban-client set jellyfin-auth unbanip <IP>`.

### Android application, Quick Connect, Chromecast

- **Android**: install the official "Jellyfin" application from the Play Store (the F-Droid variant has no Chromecast),
  add `https://media.home.example.com`, then tap **Sign in with Authelia**.
- **Quick Connect** signs a device (a TV, for instance) in without typing a password on it. The device shows a code;
  on your phone or computer, open `https://media.home.example.com/sso/OID/start/Authelia?qc=CODE`, sign in and click
  **Authorize**.
  **Never approve a code which you did not just see on your own device, in particular one received by message or in a
  link: approving it gives its sender access to your account.**
- **Chromecast**: phone and Chromecast on the same Wi-Fi, then the cast icon of the application. The Chromecast reaches
  PiNanas by its public name, and requires a certificate from Let's Encrypt's production server.

If your HTTPS port is not 443, add it to these addresses (`https://media.home.example.com:8443/...`).

### Administrators

`settings.yaml` decides who administers Jellyfin: the users of the group `admin`, and only them. Do not grant or remove
this right in Jellyfin: it is overwritten at each sign-in. After a change of the groups:

1. The installer does not rewrite the list of users of Authelia: move `authelia/config/users_database.yml` aside, run
   the installer, then `docker compose restart authelia`. Passwords which users changed through Authelia are in this
   file, and are replaced by those of `settings.yaml`.
2. A removal only takes effect at the next sign-in of the account. To force it, revoke its sessions (_Dashboard →
   Devices_).

An account removed from `settings.yaml` stays in Jellyfin: delete it, or revoke its sessions.

### Settings written once

The installer writes the configuration of the single sign-on (`SSO-Auth.xml`), the sign-in button (`branding.xml`) and
the network settings of Jellyfin once. If you change `pinanas.domain`, `pinanas.master_secret` or the HTTPS port, update
them by hand: _Dashboard → Plugins → SSO Authentication_ (address of Authelia and client secret) and _Dashboard →
Branding_ (address of the button).

### After the loss of the Authelia database

Jellyfin links each account to an identifier which Authelia generates and keeps only in `authelia/config/db.sqlite3`.
If this database is lost or recreated (`uninstall.sh` removes it), nobody can sign in to Jellyfin any more (HTTP 409):
the accounts still exist, but Authelia now gives their owners other identifiers. Back up the database, or export the
identifiers:
```bash
docker exec authelia authelia storage user identifiers export --file /config/identifiers.yml --config /config/configuration.yml
```

To recover, start from a database which holds no new identifier for these users, that is, recreate it if somebody already
tried to sign in since the loss (second factors registered in between are lost with it):
```bash
docker compose stop authelia
rm authelia/config/db.sqlite3
docker compose up -d --wait authelia
```
Then either import your export:
```bash
docker exec authelia authelia storage user identifiers import /config/identifiers.yml --config /config/configuration.yml
```
or, without an export, rebuild the identifiers from the links which Jellyfin holds. This prints the commands to run:
```bash
python3 -I - <<'PY'
import sqlite3, xml.etree.ElementTree as E
data = 'jellyfin/data/config/data'
users = {i.replace('-', '').lower(): name for i, name in
         sqlite3.connect('file:%s/data/jellyfin.db?mode=ro' % data, uri=True).execute('SELECT Id, Username FROM Users')}
for links in E.parse(data + '/plugins/configurations/SSO-Auth.xml').iter('CanonicalLinks'):
    for link in links:
        print('docker exec authelia authelia storage user identifiers add', users[link.findtext('value/guid').replace('-', '')],
              '--identifier', link.findtext('key/string'), '--config /config/configuration.yml')
PY
```

### Troubleshooting without single sign-on

This resets the password of `pinanas-system` from the server. Run these commands on the PiNanas host:
```bash
J='Content-Type: application/json'
docker exec jellyfin curl -sS -H "$J" -d '{"EnteredUsername":"pinanas-system"}' http://localhost:8096/Users/ForgotPassword
docker exec jellyfin sh -c 'cat /config/data/passwordreset*.json'
```
Copy the value of the field `Pin` from the output, then redeem it. The password of the account becomes exactly the string
which you type:
```bash
read -rsp 'Pin: ' PIN; echo
printf '{"Pin":"%s"}' "$PIN" | docker exec -i jellyfin curl -sS -H "$J" --data-binary @- http://localhost:8096/Users/ForgotPassword/Pin
```
Open `https://media.home.example.com`, sign in as `pinanas-system` (type the name: the account is hidden) with this
exact string, and repair what has to be.

**Then, mandatory**, give the account a random password which is not kept, and log out:
```bash
A='Authorization: MediaBrowser Client="depannage", Device="depannage", DeviceId="depannage", Version="1"'
R=$(printf '{"Username":"pinanas-system","Pw":"%s"}' "$PIN" | docker exec -i jellyfin curl -sS -H "$A" -H "$J" --data-binary @- http://localhost:8096/Users/AuthenticateByName)
TOKEN=$(printf %s "$R" | python3 -I -c 'import sys,json;print(json.load(sys.stdin)["AccessToken"])')
ID=$(printf %s "$R" | python3 -I -c 'import sys,json;print(json.load(sys.stdin)["User"]["Id"])')
printf '{"CurrentPw":"%s","NewPw":"%s"}' "$PIN" "$(openssl rand -hex 32)" | docker exec -i jellyfin curl -sS -o /dev/null -w '%{http_code}\n' -H "$A, Token=\"$TOKEN\"" -H "$J" --data-binary @- "http://localhost:8096/Users/Password?userId=$ID"
docker exec jellyfin curl -sS -o /dev/null -w '%{http_code}\n' -X POST -H "$A, Token=\"$TOKEN\"" http://localhost:8096/Sessions/Logout
```
Both commands must print `204`. Then check that the code no longer works: this must print `401`.
```bash
printf '{"Username":"pinanas-system","Pw":"%s"}' "$PIN" | docker exec -i jellyfin curl -sS -o /dev/null -w '%{http_code}\n' -H "$A" -H "$J" --data-binary @- http://localhost:8096/Users/AuthenticateByName
```
**Any other answer means that the 8-digit code may still be the password**: start the whole procedure again. Once you
get `401`:
```bash
unset PIN TOKEN R
```

- The code is 8 hexadecimal digits, **case sensitive**, with or without dashes. It expires after 30 minutes.
- The file holding it is readable by anybody who can reach it on the host: keep `jellyfin/data` closed to other users
  (the installer sets its mode to `0750`).
- A request which Jellyfin sees as coming from outside the local network is answered `200`, but no file is written: run
  the commands as above, inside the container.
- This only works for `pinanas-system`, or another account with a password of its own.

