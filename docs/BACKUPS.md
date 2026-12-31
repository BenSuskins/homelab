# Backups

> Nightly app data backups to TrueNAS, and how to restore them.

Terraform and Ansible can rebuild every VM, but not the data its apps have
saved. So each host backs up its app data every night with
[restic](https://restic.net), which encrypts it and stores only what changed.

| | |
|---|---|
| Runs | Nightly between 02:15 and 03:00, from `homelab-backup.timer` |
| Hosts | `mediaserver`, `docker`, `gateway`, `monitor`, `ai` |
| Saves | Each host's whole `base_dir`, except its `backup_excludes` in `group_vars/` |
| Goes to | `/mnt/vault/backups/<host>` on TrueNAS, mounted only while a backup runs |
| Keeps | 7 daily, 4 weekly and 6 monthly copies |
| Checks | Every Sunday it checks the repository and test restores the database copies |
| Alerts | Discord, when a host has had no successful backup for 26 hours |

New containers are included automatically when they keep their data under
`base_dir`. Running databases can't be copied as plain files, so the script makes
safe copies first. It finds SQLite databases itself. Postgres databases must be
listed in `backup_postgres`.

**Not covered:** TrueNAS runs on the same Proxmox server as the other VMs, so
losing that server loses the backups too. Media, the TrueNAS configuration and
Home Assistant are also left out. Home Assistant makes its own backups.

## One-time setup

1. In TrueNAS, share `/mnt/vault/backups` over SMB as `backups`.
2. Create a TrueNAS user called `homelab-backup` with SMB access, and give it
   Full Control of the `backups` dataset. It needs no access to anything else.
3. Add both passwords to the Ansible vault:
   - `BACKUP_SMB_PASSWORD` is that user's password.
   - `BACKUP_PASSWORD` (20 or more characters) encrypts the backups. **Keep a copy
     in a password manager.** Without it the backups can't be read.

## Run or inspect a backup

Run these on the host:

```sh
sudo systemctl start homelab-backup      # back up now
sudo journalctl -u homelab-backup        # see what happened
sudo homelab-backup restic snapshots     # list the copies
```

`homelab-backup restic` accepts any restic command for that host's backups.

## Restore one app

This restores Family Hub on the `docker` host. For another app, change `APP` to
its folder in `base_dir` and use its container's name.

```sh
sudo -i
BASE=/home/docker/server-docker
APP=family-hub
OUT=/var/tmp/restore

homelab-backup restic restore latest --target $OUT
DATABASES=$OUT/var/lib/homelab-backup/databases

docker stop family-hub
mv $BASE/$APP $BASE/$APP.old
cp -a $OUT$BASE/$APP $BASE/
[ -d $DATABASES/sqlite/$APP ] && cp -a $DATABASES/sqlite/$APP/. $BASE/$APP/
docker start family-hub
```

To use an older copy, replace `latest` with an ID from `restic snapshots`. Once the
app works, delete `$BASE/$APP.old` and `$OUT`.

The wedding database is restored while its container runs:

```sh
docker exec -i wedding-db pg_restore -U postgres -d wedding --clean --if-exists \
  < $DATABASES/postgres/wedding-db.dump
```

## Restore a whole host

1. Rebuild the VM with Terraform, then run `plays/setup.yml` for it.
2. Run the **Update Homelab** workflow. It starts the apps empty and sets up
   `homelab-backup`.
3. On the host, stop the apps and put the saved data in place:

   ```sh
   sudo -i
   BASE=/home/docker/server-docker
   OUT=/var/tmp/restore

   homelab-backup restic restore latest --target $OUT
   docker stop $(docker ps -q)
   mv $BASE $BASE.empty
   cp -a $OUT$BASE $BASE
   cp -a $OUT/var/lib/homelab-backup/databases/sqlite/. $BASE/
   ```

4. Run **Update Homelab** again. It refreshes the configuration and starts the apps.
5. On `docker`, restore the wedding database as shown above.
