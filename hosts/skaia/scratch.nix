# Render scratch on its own ZFS dataset.
#
# Rewriting multi-gigabyte media on fastdisk/user/home/dlk keeps every
# previous copy until the zfs-auto-snapshot that saw it ages out
# (24 hourly, 7 daily). This dataset is left out of those snapshots.
#
# Mount it outside $HOME, same as /fastcache/dlk, and point ~/scratch
# at it. A nested mount under /home/dlk races login.
#
# COLD START: Create the dataset before switching to a generation that
# mounts it, or the mount unit fails. See docs/COLD-START.md.
#
#   zfs create -o mountpoint=legacy \
#     -o com.sun:auto-snapshot=false \
#     -o recordsize=1M \
#     -o compression=off \
#     -o atime=off \
#     fastdisk/user/home/dlk-scratch
#   mkdir -p /fastscratch/dlk && chown dlk:users /fastscratch/dlk
#
# ageSeconds is 7 days. modules/prometheus-rules.nix selects
# scratch_old_bytes{older_than_seconds="604800"}; keep them equal.

{
  config,
  pkgs,
  ...
}:

let
  mountpoint = "/fastscratch/dlk";
  dataset = "fastdisk/user/home/dlk-scratch";
  textfileDir = "/var/lib/node_exporter/textfile";
  ageSeconds = 7 * 24 * 60 * 60;

  ageScan = pkgs.writeText "scratch-age.py" ''
    import ctypes
    import ctypes.util
    import os
    import stat
    import sys
    import time

    # Birth time is how long the file has sat on this dataset. A copy
    # that keeps an old mtime still has a new birth time, so it does
    # not count until it has actually been here a week. mtime is only
    # used when birth time is unavailable.
    STATX_TYPE = 0x1
    STATX_MTIME = 0x40
    STATX_SIZE = 0x200
    STATX_BTIME = 0x800
    AT_FDCWD = -100
    AT_SYMLINK_NOFOLLOW = 0x100
    REQUEST = STATX_TYPE | STATX_MTIME | STATX_SIZE | STATX_BTIME

    class StatxTimestamp(ctypes.Structure):
        _fields_ = [
            ("tv_sec", ctypes.c_int64),
            ("tv_nsec", ctypes.c_uint32),
            ("_reserved", ctypes.c_int32),
        ]

    class Statx(ctypes.Structure):
        _fields_ = [
            ("stx_mask", ctypes.c_uint32),
            ("stx_blksize", ctypes.c_uint32),
            ("stx_attributes", ctypes.c_uint64),
            ("stx_nlink", ctypes.c_uint32),
            ("stx_uid", ctypes.c_uint32),
            ("stx_gid", ctypes.c_uint32),
            ("stx_mode", ctypes.c_uint16),
            ("_spare0", ctypes.c_uint16),
            ("stx_ino", ctypes.c_uint64),
            ("stx_size", ctypes.c_uint64),
            ("stx_blocks", ctypes.c_uint64),
            ("stx_attributes_mask", ctypes.c_uint64),
            ("stx_atime", StatxTimestamp),
            ("stx_btime", StatxTimestamp),
            ("stx_ctime", StatxTimestamp),
            ("stx_mtime", StatxTimestamp),
            ("stx_rdev_major", ctypes.c_uint32),
            ("stx_rdev_minor", ctypes.c_uint32),
            ("stx_dev_major", ctypes.c_uint32),
            ("stx_dev_minor", ctypes.c_uint32),
            ("stx_mnt_id", ctypes.c_uint64),
            ("stx_dio_mem_align", ctypes.c_uint32),
            ("stx_dio_offset_align", ctypes.c_uint32),
            ("_spare3", ctypes.c_uint64 * 12),
        ]

    _libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
    _libc.statx.argtypes = [
        ctypes.c_int,
        ctypes.c_char_p,
        ctypes.c_int,
        ctypes.c_uint,
        ctypes.POINTER(Statx),
    ]
    _libc.statx.restype = ctypes.c_int
    _buf = Statx()

    def birth_mtime_size(path):
        ret = _libc.statx(
            AT_FDCWD,
            os.fsencode(path),
            AT_SYMLINK_NOFOLLOW,
            REQUEST,
            ctypes.byref(_buf),
        )
        if ret != 0:
            return None
        birth = _buf.stx_btime.tv_sec if _buf.stx_mask & STATX_BTIME else 0
        return birth, _buf.stx_mtime.tv_sec, _buf.stx_size, _buf.stx_mode

    def old_bytes(root, cutoff):
        root_dev = os.lstat(root).st_dev
        total = 0
        stack = [root]
        while stack:
            current = stack.pop()
            try:
                entries = list(os.scandir(current))
            except FileNotFoundError:
                continue
            for ent in entries:
                try:
                    st = ent.stat(follow_symlinks=False)
                except FileNotFoundError:
                    continue
                if st.st_dev != root_dev:
                    continue
                if stat.S_ISDIR(st.st_mode):
                    stack.append(ent.path)
                    continue
                if not stat.S_ISREG(st.st_mode):
                    continue
                info = birth_mtime_size(ent.path)
                if info is None:
                    when = int(st.st_mtime)
                    size = st.st_size
                else:
                    birth, mtime, size, mode = info
                    if not stat.S_ISREG(mode):
                        continue
                    when = birth if birth > 0 else mtime
                if when < cutoff:
                    total += size
        return total

    def main():
        mount, age_s, outfile = sys.argv[1:]
        cutoff = int(time.time()) - int(age_s)
        total = old_bytes(mount, cutoff)
        body = (
            "# HELP scratch_old_bytes Bytes in regular files on the scratch dataset"
            " whose birth time is older than older_than_seconds."
            " mtime is used when birth time is unavailable.\n"
            "# TYPE scratch_old_bytes gauge\n"
            'scratch_old_bytes{path="%s",older_than_seconds="%s"} %d\n'
            % (mount, age_s, total)
        )
        os.makedirs(os.path.dirname(outfile), exist_ok=True)
        tmp = outfile + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write(body)
        os.chmod(tmp, 0o644)
        os.replace(tmp, outfile)

    if __name__ == "__main__":
        main()
  '';

  ageScanScript = pkgs.writeShellScript "scratch-age" ''
    set -eu
    mount=${mountpoint}
    dataset=${dataset}
    source=$(findmnt -n -o SOURCE -T "$mount")
    if [ "$source" != "$dataset" ]; then
      printf 'scratch-age: %s is mounted from %s, expected %s\n' \
        "$mount" "$source" "$dataset" >&2
      exit 1
    fi
    exec ${pkgs.python3}/bin/python3 ${ageScan} \
      "$mount" ${toString ageSeconds} ${textfileDir}/scratch-age.prom
  '';
in
{
  fileSystems.${mountpoint} = {
    device = dataset;
    fsType = "zfs";
  };

  # textfile is a default node_exporter collector; it reads nothing
  # until this directory is set. The exporter's ProtectSystem=strict
  # still allows reading a world-readable path under /var.
  services.prometheus.exporters.node.extraFlags = [
    "--collector.textfile.directory=${textfileDir}"
  ];

  # L+ replaces a stale symlink and will not clobber a real directory.
  # The property service runs after the mount. tmpfiles can run before
  # the mount exists and chown the directory underneath it, so the
  # dataset root is chowned here instead.
  systemd = {
    tmpfiles.rules = [
      "d ${mountpoint} 0755 dlk users - -"
      "d ${textfileDir} 0755 root root - -"
      "L+ /home/dlk/scratch - - - - ${mountpoint}"
    ];

    services.scratch-dataset-properties = {
      description = "Keep render scratch out of zfs-auto-snapshot";
      after = [ "fastscratch-dlk.mount" ];
      requires = [ "fastscratch-dlk.mount" ];
      wantedBy = [ "multi-user.target" ];
      path = [ config.boot.zfs.package ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -eu
        zfs set com.sun:auto-snapshot=false ${dataset}
        zfs set recordsize=1M ${dataset}
        zfs set compression=off ${dataset}
        zfs set atime=off ${dataset}
        chown dlk:users ${mountpoint}
        chmod 0755 ${mountpoint}
      '';
    };

    services.scratch-age = {
      description = "Measure week-old data on the scratch dataset";
      after = [ "fastscratch-dlk.mount" ];
      wants = [ "fastscratch-dlk.mount" ];
      path = [ pkgs.util-linux ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${ageScanScript}";
        Nice = 10;
        TimeoutStartSec = 300;
      };
    };

    timers.scratch-age = {
      description = "Hourly scratch age scan";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "hourly";
        Persistent = true;
        RandomizedDelaySec = "2min";
      };
    };
  };
}
