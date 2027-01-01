Upgrading Immich from v2.1.0 to v4.0.1
======================================

This release upgrades Immich from v2.1.0 to v4.0.1 and its database from PostgreSQL 14 to PostgreSQL 19. The database
cannot be upgraded by a normal restart: follow this procedure once, on each existing installation. New installations
have nothing to do.

All commands are run from your installation directory (`/opt/pinanas` in the examples), as the user who installed
PiNanas, unless they use `sudo`. Replace `/mnt/disk` with a directory on a disk with enough free space.


Prerequisites
-------------

- Update every Immich mobile app to v3 or later. v2 apps do not work with a v4 server.
- Free space for a second copy of the database, on the filesystem holding `immich/data/pgsql`. The upgrade keeps the
  old database next to the new one.
- Free space for the new machine learning models, on the filesystem holding `immich/data/model-cache`. They are
  downloaded again and can take 2 GB or more. The old ones are deleted during the procedure.
- Free space for the new Docker images.

Check them with:
```bash
sudo du -sh immich/data/pgsql immich/data/model-cache
df -h immich/data/pgsql immich/data/model-cache "$(docker info --format '{{.DockerRootDir}}')"
```


Backup
------

Stop Immich, leaving the database running, then dump it:
```bash
docker compose stop immich-server immich-machine-learning
docker compose exec -T immich-database pg_dumpall --clean --if-exists --username=pinanas-immich \
    | gzip >/mnt/disk/immich-v2.sql.gz
zcat /mnt/disk/immich-v2.sql.gz | tail -n 5
```
The last lines must contain `PostgreSQL database cluster dump complete`. Otherwise the dump is truncated: do not go
further.

Note the number of assets, to compare after the upgrade:
```bash
docker compose exec immich-database psql -U pinanas-immich -d pinanas-immich -c 'SELECT count(*) FROM asset;'
```

Then stop the database and the job queue, and copy their files. A rollback relies on these copies:
```bash
docker compose stop immich-database immich-redis
sudo cp -a immich/data/pgsql /mnt/disk/immich-pgsql-v2
sudo cp -a immich/data/redis /mnt/disk/immich-redis-v2
```


Clear the machine learning models
---------------------------------

`immich/data/model-cache` only holds downloaded models. Immich v4 downloads the ones it needs, the old ones can go:
```bash
sudo find immich/data/model-cache/ -mindepth 1 -delete
```

If the filesystem of your installation directory is still short on space, store the models on another disk:
```bash
rmdir immich/data/model-cache
mkdir /mnt/disk/immich-model-cache
ln -s /mnt/disk/immich-model-cache immich/data/model-cache
```
The target must be owned by the user running the installation, see
[Storing data on other disks](INSTALL.md#storing-data-on-other-disks).

The database must stay where it is during the upgrade: the old and the new cluster have to be on the same volume.


Regenerate the configuration
----------------------------

Get the new version of the PiNanas sources. Then set aside the two files to regenerate:
```bash
mkdir upgrade-backup
chmod 700 upgrade-backup
mv docker-compose.yaml upgrade-backup/docker-compose.yaml
mv immich/config/settings.json upgrade-backup/settings.json
```

Run the installer **without `--force`**, so that it only creates the missing files. PiNanas must not be taken down yet:
the installer reads the subnets of the existing docker networks to keep them.
```bash
/path/to/pinanas/src/install/installer.sh
```

Compare the old and new files:
```bash
diff upgrade-backup/docker-compose.yaml docker-compose.yaml
diff upgrade-backup/settings.json immich/config/settings.json
```
Changes should only concern Immich, the `networks` section (each network now has a fixed subnet) and whatever else
changed in PiNanas since your last installation. Review every other difference before starting anything, and carry over
the changes you had made by hand. In particular, `settings.json` must list the audio codec `opus`, not `libopus`: Immich
v4 would migrate the database, then refuse to start.

Download the new images:
```bash
docker compose pull immich-server immich-machine-learning immich-database immich-redis
```


Recreate the networks
---------------------

Docker cannot change the settings of an existing network: PiNanas networks have to be recreated, which stops every
service, including the DNS server. This fails if a container that is not part of PiNanas is attached to one of them.
List the attached containers:
```bash
docker network inspect pinanas_pinanas pinanas_nextcloud pinanas_immich \
    --format '{{.Name}}: {{range .Containers}}{{.Name}} {{end}}'
```

Up to PiNanas v1.2.0, the applications installed in Nextcloud, including the one which provides _Connect with Authelia_,
are lost with its container. Unless `nextcloud/data/apps` already exists, copy them to the directory where the new
`docker-compose.yaml` expects them:
```bash
mkdir -p nextcloud/data/apps
docker compose cp nextcloud:/config/www/nextcloud/apps/. nextcloud/data/apps/
grep nextcloud/data/apps docker-compose.yaml # must print a line
```
If `grep` prints nothing, add the line given in
[Keeping the applications of Nextcloud](UPGRADE-nextcloud-apps.md#mount-the-directory).

Disconnect each container that is not part of PiNanas (`code` in this example), then remove the containers and networks
of PiNanas. Your files and databases are not affected:
```bash
docker network disconnect pinanas_pinanas code
docker compose down
```
The networks must be gone from `docker network ls` before you go on.


Upgrade the database
--------------------

Start the database once with the upgrade image, through a temporary `docker-compose.override.yaml` (if you already have
one, add the `image` line to it instead):
```bash
cat >docker-compose.override.yaml <<EOF
services:
  immich-database:
    image: ghcr.io/immich-app/postgres:19-vectorchord1.5.0-upgrade
EOF
docker compose up -d immich-database
docker compose logs -f immich-database
```

Wait for `Major upgrade 14 -> 19 complete`, followed by `database system is ready to accept connections`. The new
database is in `immich/data/pgsql/19`, the old one is kept in `immich/data/pgsql/14.bak`.

If the upgrade fails, the log tells why. Do not start Immich: fix the problem and start the database again, or roll back.

Then go back to the normal image and start everything:
```bash
docker compose stop immich-database
rm docker-compose.override.yaml # or remove the line you added
docker compose up -d
```

Reconnect the containers you had disconnected, with the names under which PiNanas reaches them:
```bash
docker network connect --alias code pinanas_pinanas code
```

On this first start, Immich migrates the database and rebuilds its vector indexes. It can take a while on a large
library or on low-end hardware: let it finish.
```bash
docker compose logs -f immich-server
```


Verification
------------

- `docker compose ps` shows the Immich containers as `healthy`.
- The server version is `4.0.1`:
  ```bash
  docker compose exec immich-server node -e \
      'fetch("http://127.0.0.1:2283/api/server/version").then(r => r.text()).then(console.log)'
  ```
- The number of assets is at least the one noted before the upgrade.
- The database schema is sound (`No schema drift detected`):
  ```bash
  docker compose exec immich-server immich-admin schema-check
  ```
- `docker compose logs immich-server` shows no error.
- Log in, browse photos, run a smart search, and upload a photo from the mobile app. Smart search results are only
  complete once the background jobs are done.

The new machine learning models give slightly different results from the old ones. To make smart search consistent
between old and new photos, you can run the _Smart Search_ job on all assets from the administration page. It is
optional, and long on a large library.


Cleanup
-------

After a few days of normal use, remove the old copies:
```bash
sudo rm -rf immich/data/pgsql/14.bak /mnt/disk/immich-pgsql-v2 /mnt/disk/immich-redis-v2 upgrade-backup
rm /mnt/disk/immich-v2.sql.gz
```


Rollback
--------

Photos uploaded after the upgrade stay on disk but are unknown to the old database.

Disconnect the containers that are not part of PiNanas first, as in [Recreate the networks](#recreate-the-networks), and
reconnect them at the end.

```bash
docker compose down
rm -f docker-compose.override.yaml # or remove the line you added
mv upgrade-backup/docker-compose.yaml docker-compose.yaml
mv upgrade-backup/settings.json immich/config/settings.json
```

Restore the copies made before the upgrade. The job queue has to be restored too, the previous version of Valkey cannot
read the files of the new one:
```bash
sudo mv immich/data/pgsql /mnt/disk/immich-pgsql-v4
sudo cp -a /mnt/disk/immich-pgsql-v2 immich/data/pgsql
sudo mv immich/data/redis /mnt/disk/immich-redis-v4
sudo cp -a /mnt/disk/immich-redis-v2 immich/data/redis
docker compose up -d
```
Immich v2 downloads its machine learning models again, which requires an internet access.

If the old `docker-compose.yaml` does not mention `nextcloud/data/apps`, Nextcloud starts without the applications you
installed. Once `docker compose ps` shows `nextcloud` as `healthy`, copy them back:
```bash
docker compose cp nextcloud/data/apps/. nextcloud:/config/www/nextcloud/apps/
docker compose restart nextcloud
```
Then move `nextcloud/data/apps` away, so that it is copied again if you retry the upgrade.

Once everything works, delete `/mnt/disk/immich-pgsql-v4` and `/mnt/disk/immich-redis-v4`.

If you lost the copy of the database, `immich/data/pgsql/14.bak` can replace it, as long as it contains a `PG_VERSION`
file. The upgrade removed the vector indexes from it, Immich v2 rebuilds them when it starts:
```bash
sudo sh -c 'cd immich/data/pgsql && test -s 14.bak/PG_VERSION && rm -rf 19 && mv 14.bak/* . && rmdir 14.bak'
```
If you lost the copy of the job queue, delete `immich/data/redis/dump.rdb`: pending jobs are lost.
