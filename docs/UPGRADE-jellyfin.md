Upgrading Jellyfin from 10.8 to 12.4
====================================

This release installs Jellyfin 12.4 as a **new installation**: the accounts, settings, watch history and metadata of
Jellyfin 10.8 are **not** migrated. Your media files are untouched. Follow this procedure once, on each existing
installation; new installations have nothing to do.

All commands are run from your installation directory (`/opt/pinanas` for instance), as the user who installed PiNanas,
unless they use `sudo`. Replace `/mnt/disk` with a directory on a disk with enough free space.


Before you start
----------------

- Know the version you run: `docker compose exec jellyfin curl -s http://localhost:8096/System/Info/Public`.
- Jellyfin 12.4 requires a 64-bit system: `uname -m` must answer `x86_64` or `aarch64`.
- Keep free space for the new image (about 1 GB) and for `jellyfin/data`, which grows with your library:
  `df -h . "$(docker info --format '{{.DockerRootDir}}')"`.
- Read the release notes: regenerating `docker-compose.yaml` also updates the other services. The upgrades below must be
  done **at the same time**, or before, if they apply to you:
  - running Immich v2: [Upgrading Immich](UPGRADE-immich.md);
  - v1.2.0 or older: [Keeping the applications of Nextcloud](UPGRADE-nextcloud-apps.md) and
    [Changing the OpenID Connect secret of Nextcloud](UPGRADE-nextcloud-oidc.md). This procedure regenerates the
    configuration of Authelia, which holds the new secret: without the second guide, users can no longer log in to
    Nextcloud with Authelia.
- Without `--force`, the installer only creates the missing files: other changes of the release to existing generated
  files (Nextcloud, for instance) are **not** applied by this procedure. Do not rebuild the image of Nextcloud half
  updated.
- Expect a short outage of every web service (Traefik is recreated), and possibly of DNS and DHCP.

Get the new version of the PiNanas sources.


Backup
------

```bash
mkdir upgrade-backup
chmod 700 upgrade-backup
cp -a settings.yaml docker-compose.yaml upgrade-backup/
sudo cp -a authelia/config upgrade-backup/authelia-config       # including db.sqlite3
sudo cp -a heimdall/config upgrade-backup/heimdall-config       # its upgrade is not covered by the rollback
sudo cp -a traefik/data/acme.json fail2ban/config/jail.local upgrade-backup/
```
Back up the data of the other services too, as you usually do.


Upgrade
-------

1. Stop Jellyfin only. Leave the rest of the stack running, so that the installer keeps the subnets of the networks:
   ```bash
   docker compose stop jellyfin
   ```
2. Set aside, **without deleting**, the folders of Jellyfin 10.8 and the files to generate again:
   ```bash
   mv jellyfin/config upgrade-backup/jellyfin-config
   mv jellyfin/data upgrade-backup/jellyfin-data
   mv docker-compose.yaml upgrade-backup/docker-compose.yaml.old
   mv authelia/config/configuration.yml upgrade-backup/
   sudo mv fail2ban/config/jail.local upgrade-backup/jail.local.old
   ```
   **Never delete nor move `traefik/data/acme.json`.**
3. `ls -ld logs/jellyfin` must show your user as owner. Otherwise: `sudo chown "$(id -u)" logs/jellyfin`.
4. Optionally, store the data of Jellyfin on a large disk. The target must be owned by the user running the
   installation, see [Storing data on other disks](INSTALL.md#storing-data-on-other-disks):
   ```bash
   mkdir /mnt/disk/jellyfin-data
   ln -s /mnt/disk/jellyfin-data jellyfin/data
   ```
5. Run the installer **without `--force`** (`--force` overwrites every generated file, your manual changes included). It
   sets up Jellyfin, which takes a few minutes:
   ```bash
   /path/to/pinanas/src/install/installer.sh
   ```
6. Compare the old and new files:
   ```bash
   diff upgrade-backup/docker-compose.yaml docker-compose.yaml
   diff upgrade-backup/configuration.yml authelia/config/configuration.yml
   diff upgrade-backup/jail.local.old fail2ban/config/jail.local
   ```
   The private key (`jwks`) and every `client_secret` of Authelia change at each generation: this is normal. **Stop, and
   [roll back](#rollback), if any of these differs**: `jwt_secret`, `session.secret`, `storage.encryption_key` or
   `hmac_secret` of Authelia; a password of a database (`MYSQL_*`, `DB_PASSWORD`, `POSTGRES_PASSWORD`); the subnet of an
   existing network. Check that `settings.yaml` has the same `master_secret` and `domain` as at your installation. Carry
   over the changes you had made by hand.
7. Start:
   ```bash
   docker compose up -d --dry-run   # what will be recreated
   docker compose up -d
   docker compose restart authelia fail2ban
   ```
8. If you use AdGuard Home, add the name of Jellyfin in its interface (_Filters → DNS rewrites_):
   `media.home.example.com` (your domain) to the IP address of the PiNanas host.


Check
-----

- `docker compose ps`: every service is `healthy`.
- `https://media.home.example.com` shows the login page of Jellyfin, and its button **Sign in with Authelia** signs you
  in. Read [Jellyfin](INSTALL.md#jellyfin): administrators, Android application, Quick Connect, Chromecast.


Rollback
--------

```bash
docker compose stop jellyfin
mv jellyfin/data upgrade-backup/jellyfin-data-12
mv upgrade-backup/jellyfin-data jellyfin/data
mv upgrade-backup/jellyfin-config jellyfin/config
mv upgrade-backup/docker-compose.yaml.old docker-compose.yaml
mv upgrade-backup/configuration.yml authelia/config/configuration.yml
sudo mv upgrade-backup/jail.local.old fail2ban/config/jail.local
docker compose up -d
docker compose restart authelia fail2ban
```
Do not use `docker compose down -v` nor `docker system prune`.

Once everything works, delete `upgrade-backup`: it holds secrets.
