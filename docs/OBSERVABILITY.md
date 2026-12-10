# Observability Stack

This document describes the observability setup for this NixOS system,
including metrics, logs, dashboards, storage, retention, backup, and disaster
recovery (DR).

All components run locally on the host. Metrics and logs are stored on a
ZFS-backed dataset for durability and easy backup.

## Prometheus Storage on ZFS

Prometheus data is stored in `/var/lib/prometheus2` by default. For
durability and easy backup, a dedicated ZFS dataset should be mounted at this
location. The dataset name (e.g., `fastdisk/prometheus`) must be set in the
host configuration for snapshot automation.

### Creating the ZFS Dataset and Mount

1. Create the ZFS dataset (replace `fastdisk` with your pool name):

   ```sh
   zfs create -o mountpoint=/var/lib/prometheus2 fastdisk/prometheus
   ```

1. Verify the dataset is mounted:

   ```sh
   zfs list
   ls -ld /var/lib/prometheus2
   ```

### ZFS Snapshots and Backups

Snapshots are taken automatically via a systemd timer. **Important:** The
dataset name (e.g., `fastdisk/prometheus`) must be set in the host config for
automation, and the dataset should be mounted at `/var/lib/prometheus2`.

```nix
services.prometheusZfsSnapshot.dataset = "fastdisk/prometheus";
```

#### Forcing a Manual Snapshot

To force a snapshot immediately:

```sh
sudo systemctl start prometheus-zfs-snapshot.service
```

#### Offsite Backup

Use ZFS send/receive to back up snapshots to another host or disk:

```sh
zfs send fastdisk/prometheus@snapshot | ssh backup-host zfs receive backupzpool/prometheus
```

## Disk, ZFS, and SMART alerts

Filesystem alerts live in `modules/prometheus-rules.nix`:

- `PrometheusDiskSpaceLow`: `/var/lib/prometheus2` below 15% (the
  dedicated `fastdisk/prometheus` dataset)
- `DiskSpaceLow`: any real filesystem below 15% (ZFS datasets
  included; tmpfs/overlay/fuse excluded)
- `BootDiskSpaceLow`: `/boot` below 20%, so leftover systemd-boot
  generations cannot fill the ESP unnoticed
- `ZfsPoolUnhealthy` / `ZfsPoolOutOfSpace`: pool state and capacity
  from the zfs exporter on skaia (`127.0.0.1:9134`, job `zfs`)
- SMART/NVMe rules (`SmartHealthFailing`, `NvmeCriticalWarning`,
  etc.) from `smartctl_exporter`

skaia also runs `smartd` for scheduled self-tests (journal only;
metrics still come from the exporter).

`~/scratch` (`/fastscratch/dlk`) is excluded from snapshots. An hourly
scan writes `scratch_old_bytes` for files whose birth time is older
than 7 days:

- `ScratchDataStale`: more than 10 GiB has been sitting there for 7
  days
- `ScratchAgeScanFailing` / `ScratchAgeScanStalled`: that scan is
  failing, or has not run for 3 hours

## Metrics Retention

Prometheus is configured to retain metrics for 30 days (customizable).
Adjust with:

```nix
services.prometheus.extraFlags = [ "--storage.tsdb.retention.time=30d" ];
```

## Restore Procedure

To restore from a snapshot:

```sh
zfs rollback fastdisk/prometheus@desired-snapshot
```

Or receive from backup:

```sh
zfs receive -F fastdisk/prometheus < backupfile
```

## ntfy metrics

ntfy exposes Prometheus metrics on localhost only
(`127.0.0.1:8091/metrics`), not on the public vhost. skaia's Prometheus
scrapes job `ntfy`. Alerts in `modules/prometheus-rules.nix`:

- `NtfyDown` (critical): scrape target down for 2 minutes
- `NtfyPublishFailures` (warning): more than 5 failed publishes in
  15 minutes

Alertmanager posts to `/alerts?template=alertmanager`. ntfy renders
the JSON webhook with the template in `modules/ntfy.nix` (title =
annotation summary, body = description). Critical alerts use the
same template plus `priority=urgent`.

## Grafana

Grafana dashboards are provisioned and can be managed as code.

## Loki and Alloy

Loki and Alloy collect and store logs on ZFS. Retention and backup are
managed via ZFS.

## Troubleshooting

For questions or issues, see the main project documentation or contact the
system maintainer.
