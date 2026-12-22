# Cold Start Manual Steps

Manual steps to bring up a new system from scratch that NixOS and GitOps do
not handle. Each step is annotated in config with `# COLD START:`.

If you add or remove a step, update this file and the matching comment.
Ongoing operations (rotation, recovery, troubleshooting) belong in
[docs/runbooks/](runbooks/).

---

## GPG key setup (prerequisite for secrets)

Server hosts get `gpg` + `pinentry-curses` from `server-common`'s
`programs.gnupg.agent`. This step installs the user-level keyring on the
target so `make reveal-secrets` can find a private key.

On a trusted host that already has the key:

```sh
gpg --export -a othercriteria@gmail.com > ~/gnupg-public.asc
gpg --export-secret-keys -a othercriteria@gmail.com > ~/gnupg-secret.asc
gpg --export-ownertrust > ~/gnupg-ownertrust.txt
scp ~/gnupg-{public,secret}.asc ~/gnupg-ownertrust.txt <target>:~/
```

On the target (interactive ssh — pinentry-curses needs a real TTY):

```sh
gpg --import ~/gnupg-public.asc
gpg --import ~/gnupg-secret.asc           # prompts for passphrase
gpg --import-ownertrust ~/gnupg-ownertrust.txt
gpg --list-secret-keys                    # verify
rm ~/gnupg-{public,secret}.asc ~/gnupg-ownertrust.txt
```

---

## Prometheus ZFS dataset

**Context:** Prometheus stores its data in `/var/lib/prometheus2` by default.
This directory should be a ZFS dataset, created and mounted before Prometheus
will start. The dataset name (e.g., `fastdisk/prometheus`) must be set in the
host configuration for snapshot automation.

**Step-by-step:**

1. Create the ZFS dataset (replace `fastdisk` with your pool name):

   ```sh
   zfs create -o mountpoint=/var/lib/prometheus2 fastdisk/prometheus
   ```

1. Verify the dataset is mounted:

   ```sh
   zfs list
   ls -ld /var/lib/prometheus2
   ```

1. Set the dataset name in your host config for snapshot automation:

   ```nix
   services.prometheusZfsSnapshot.dataset = "fastdisk/prometheus";
   ```

1. If restoring from backup, see the restore section in `OBSERVABILITY.md`.

**In config:**

- `hosts/skaia/observability.nix` — look for
  `services.prometheusZfsSnapshot.dataset = "fastdisk/prometheus";`

---

## Thermal management setup

**Context:** Some systems require manual installation of firmware or
configuration for thermal management (e.g., fan control, sensor modules).

**Step-by-step:**

1. Identify required kernel modules or firmware for your hardware (e.g.,
   `nct6775` for Super I/O sensors).
1. If firmware is not available in NixOS, download and install it manually:

   ```sh
   # Example: copy firmware to /lib/firmware or /run/current-system/firmware
   cp firmware-file /lib/firmware/
   ```

1. Load the kernel module:

   ```sh
   modprobe nct6775
   ```

1. Install and run `lm_sensors` to detect sensors:

   ```sh
   nix-shell -p lm_sensors --run sensors-detect
   # Accept defaults unless you know your hardware
   sudo sensors-detect
   sudo systemctl restart systemd-modules-load.service
   sensors
   ```

1. If you have PWM-controlled fans, run `pwmconfig` to generate a fancontrol
   config:

   ```sh
   sudo pwmconfig
   # This will interactively test your fans and write a config file
   # You may need to copy the config to the correct location or update your Nix config
   ```

1. If additional configuration is needed, document it here.

**In config:**

- Add `# COLD START: Requires manual firmware/module setup for thermal
  management` where relevant.
- See `hosts/skaia/thermal.nix` for example configuration and comments.
  That file keeps the pwmconfig curves. `fancontrol` fills in the hwmon
  index at start. The NCT6798 stays at `devices/platform/nct6775.656`;
  its `hwmonN` number changes when other sensors probe first.

---

## K3s Prometheus client credentials

**Context:** Prometheus scrapes Kubernetes metrics using a client certificate
and key extracted from k3s. This is handled by a systemd service, but requires
k3s to be running and accessible.

**Step-by-step:**

1. Ensure k3s is installed and running on the system.
1. If `/var/lib/prometheus-k3s/client.crt` and
   `/var/lib/prometheus-k3s/client.key` do not exist, run the following systemd
   service:

   ```sh
   sudo systemctl start k3s-token-for-prometheus.service
   ```

   This will extract the credentials from the k3s kubeconfig and place them in
   the correct location for Prometheus.
1. If the service fails, check that k3s is healthy and accessible with
   `kubectl get nodes`.

**In config:**

- See `hosts/skaia/k3s/k3s-token.nix` for the service definition.

---

## Docker registry ZFS dataset

**Context:** The local Docker registry (`registry:2` via NixOS
`services.dockerRegistry`) stores its layers under `/var/lib/registry`. This
 directory must be backed by a ZFS dataset so that images are not kept on the
root filesystem and can benefit from snapshots.

**Step-by-step:**

1. Create the dataset on the slow disk pool:

   ```sh
   zfs create -o mountpoint=/var/lib/registry slowdisk/registry
   ```

1. Verify the dataset is mounted:

   ```sh
   zfs list slowdisk/registry
   ls -ld /var/lib/registry
   ```

1. (Optional) Set a quota or reservation if you want to limit/guarantee
   space, for example 150 GiB:

   ```sh
   zfs set quota=150G slowdisk/registry
   ```

**In config:**

- `hosts/skaia/default.nix` — look for
  `# COLD START: Requires ZFS dataset slowdisk/registry` next to the
  `services.dockerRegistry` block.

---

## Docker local storage ZFS dataset (`skaia`)

**Context:** `skaia` uses Docker both for long-lived OCI containers and for
local image churn from development workflows. Keeping `/var/lib/docker` inside
the parent `/var` dataset causes that churn to bloat `/var` and makes
autosnapshots pin old image layers. A dedicated child dataset allows
autosnapshots to be disabled and quotas to be applied independently.

**Step-by-step (new host):**

1. Create the dataset with a legacy mountpoint:

   ```sh
   zfs create -o mountpoint=legacy fastdisk/system/var/docker
   ```

1. Disable autosnapshots for the Docker dataset:

   ```sh
   zfs set com.sun:auto-snapshot=false fastdisk/system/var/docker
   ```

1. Optionally cap Docker's growth. For example, use a 400 GiB quota:

   ```sh
   zfs set quota=400G fastdisk/system/var/docker
   ```

1. Rebuild/apply the host config so the dataset is mounted at
   `/var/lib/docker`.

1. Verify the mount:

   ```sh
   zfs list fastdisk/system/var/docker
   mount | grep '/var/lib/docker'
   df -h /var/lib/docker
   ```

**Step-by-step (existing host migration):**

1. Stop Docker and any dependent containers:

   ```sh
   sudo systemctl stop docker.service docker.socket
   ```

1. Create the dataset and disable autosnapshots:

   ```sh
   sudo zfs create -o mountpoint=legacy fastdisk/system/var/docker
   sudo zfs set com.sun:auto-snapshot=false fastdisk/system/var/docker
   ```

1. Mount the new dataset at a temporary path:

   ```sh
   sudo mkdir -p /mnt/docker-zfs
   sudo mount -t zfs fastdisk/system/var/docker /mnt/docker-zfs
   ```

1. Either migrate the current Docker state or intentionally start clean:

   ```sh
   # Preserve current Docker state
   sudo rsync -aHAX --numeric-ids /var/lib/docker/ /mnt/docker-zfs/

   # Or, if you want a clean cache instead, skip rsync and repull images later
   ```

1. Unmount the temporary path:

   ```sh
   sudo umount /mnt/docker-zfs
   ```

1. Move the old directory aside before the new dataset is mounted there:

   ```sh
   sudo mv /var/lib/docker /var/lib/docker.pre-zfs
   sudo mkdir -p /var/lib/docker
   ```

1. Rebuild/apply the host config so the new dataset mounts at
   `/var/lib/docker`, then verify the mount:

   ```sh
   sudo nixos-rebuild switch --flake /etc/nixos#skaia
   mount | grep '/var/lib/docker'
   df -h /var/lib/docker
   ```

1. Once Docker starts cleanly and the data looks correct, remove the old copy:

   ```sh
   sudo rm -rf /var/lib/docker.pre-zfs
   ```

**Important:** Do not mount the new dataset on top of an existing populated
`/var/lib/docker` directory without first moving or deleting the old contents.
If you do, the old files become hidden under the mount but still consume space
in `fastdisk/system/var`.

**In config:**

- `hosts/skaia/default.nix` — look for
  `# COLD START: Create ZFS dataset fastdisk/system/var/docker`
  next to `fileSystems."/var/lib/docker"`.

---

## Move LAN DNS to `skaia`

**Context:** The home router may not support the desired static records for the
`veil.home.arpa` zone. DNS will be hosted on `skaia` while Skaia continues to
use NetworkManager for its own connectivity.

**Step-by-step:**

1. Configure a DNS service on `skaia` (e.g., unbound) to:
   - Bind to `192.168.0.160` and `127.0.0.1`
   - Serve the zone `veil.home.arpa` with static records
     (e.g., `ingress.veil.home.arpa` → `192.168.0.220`)
   - Forward other queries to upstream resolvers (router or public)
1. Open firewall on `skaia` for TCP/UDP 53.
1. Update the router's DHCP settings so the LAN DNS server is
   `192.168.0.160`. Copy Address Reservations (MAC → IP) from
   `docs/residence-1/ADDRESSING.md`. iPhone entries use the Private
   Wi-Fi MAC for this SSID with Private Wi-Fi Address set to
   **Fixed**, not the printed hardware address and not Rotating.
1. Validate from a LAN client with
   `dig +short @192.168.0.160 ingress.veil.home.arpa`.

**In config:**

- Add `# COLD START: Router DHCP must be updated to point LAN DNS to
  192.168.0.160` near Skaia's DNS service definition when added.

---

## Set `networking.hostId` per host

**Context:** `networking.hostId` is used by ZFS and system components to uniquely
identify a host. Placeholder values should be replaced with real IDs on first
install.

**Step-by-step (preferred on ZFS systems):**

1. Generate a hostid (8 hex chars) and write `/etc/hostid`:

   ```sh
   # Use the kernel's hostid if present
   hostid | cut -c1-8
   # Or generate a deterministic one from machine-id:
   dd if=/etc/machine-id bs=4 count=1 2>/dev/null | hexdump -e '1/4 "%08x" "\n"'
   ```

1. Copy the value into the host's Nix config:

   ```nix
   networking.hostId = "<8-hex-chars>";
   ```

1. Rebuild the system.

**Notes:**

- Ensure each meteor has a unique hostId.
- If using ZFS, `hostid` must match across boots for import pools.

**In config:**

- See `hosts/meteor-*/default.nix` lines with `# COLD START: set a unique hostId`.

---

## Secrets management

### Grafana secret key

Grafana uses a secret key for signing cookies and encrypting
datasource credentials.

```sh
head -c 32 /dev/urandom | base64 > secrets/grafana-secret-key
git secret add secrets/grafana-secret-key
git secret hide
git add secrets/grafana-secret-key.secret .gitignore
```

After `make reveal-secrets`, the key is available at
`/etc/nixos/secrets/grafana-secret-key`.

**In config:**

- `hosts/skaia/observability.nix` — `secretKeyFile` option
- `modules/grafana.nix` — loads key via Grafana's `$__file{}`
  syntax

---

## Veil cluster cold start (meteors)

Context: Bring up the HA k3s cluster (veil) across `meteor-1..4`.

### Initial cluster bootstrap (one-time)

1. Ensure DHCP reservations exist for all meteors and the MetalLB pool is
   reserved and outside DHCP. See `docs/residence-1/ADDRESSING.md`.

1. Generate the k3s join token (one-time, already done):

   ```sh
   head -c 48 /dev/urandom | base64 | tr -d '\n' > secrets/veil-k3s-token
   git secret add secrets/veil-k3s-token
   git secret hide
   ```

1. Bootstrap `meteor-1` first (runs with `--cluster-init`), then other nodes.

### Adding a new meteor node

A same-hostname disk replacement is in
[Meteor disk replacement](runbooks/meteor-disk-replacement.md).

1. Boot from NixOS installer and complete base installation.

1. Restore the fleet SSH keys and GPG keyring from another meteor
   before `git pull` over SSH or `make reveal-secrets`. See
   [Meteor disk replacement](runbooks/meteor-disk-replacement.md)
   and [GPG key setup](#gpg-key-setup-prerequisite-for-secrets).

1. Put the config checkout at `~/workspace/nixos-config`, matching
   the other hosts, and reveal secrets:

   ```sh
   mkdir -p ~/workspace
   git clone https://github.com/othercriteria/nixos-config.git \
     ~/workspace/nixos-config
   cd ~/workspace/nixos-config && make reveal-secrets
   ```

   The k3s join token at `secrets/veil-k3s-token` is now in place.
   `make apply-host` copies it to `/etc/nixos/secrets/`.

1. Copy the installer's disk UUIDs into the host hardware config,
   and generate a unique hostId if this is a new hostname:

   ```sh
   sudo cp /etc/nixos/hardware-configuration.nix \
     hosts/meteor-N/hardware-configuration.nix
   HOSTID=$(dd if=/dev/urandom bs=4 count=1 2>/dev/null | hexdump -e '1/4 "%08x" "\n"')
   sed -i "s/FIXME000/$HOSTID/" hosts/meteor-N/default.nix
   ```

1. Build and switch:

   ```sh
   make apply-host HOST=meteor-N
   ```

   The installer hostname is still `nixos`, so `apply-host` will
   warn and ask for confirmation. That override is expected.
   `apply-host` also enables `nix-command` and `flakes` for the
   first switch.

1. Reboot and unlock LUKS. Then verify cluster membership:

   ```sh
   k3s kubectl get nodes -o wide
   k3s kubectl get --raw "/readyz?verbose"
   ```

1. If k3s started before the reboot, a stale `nixos` Node can
   remain. Confirm the live `meteor-N` Node is Ready, then remove
   the stale Node only after making sure that delete will not
   drop the live etcd member. See
   [Meteor disk replacement](runbooks/meteor-disk-replacement.md).

1. Mint and stage a Teleport join token as in
   [Teleport cluster bootstrap](#teleport-cluster-bootstrap).
   Copy the token as `dlk`. `sudo scp` logs in as `root`, which
   the meteors reject, and repeated failures trip fail2ban.

**In config:**

- See `hosts/meteor-1/k3s/default.nix` (initial node with `--cluster-init`)
- See `hosts/meteor-{2,3,4}/k3s/default.nix` (join via meteor-1)
- Common flags in `modules/veil/k3s-common.nix`

---

## Flux bootstrap for veil (GitOps)

**Context:** Flux controllers reconcile Helm releases from a private Git repo
(`gitops-veil`), providing versioned, declarative cluster management. The repo
appears in-tree as a submodule for local editing.

### Prerequisites

- SSH key with access to `github.com:othercriteria/gitops-veil.git`
- `kubectl` configured for the veil cluster

### Step-by-step

1. Initialize the `gitops-veil` submodule (for local editing):

   ```bash
   make add-gitops-veil
   ```

1. Install Flux controllers (one-time per cluster):

   ```bash
   kubectl create ns flux-system || true
   kubectl apply -f \
     https://github.com/fluxcd/flux2/releases/latest/download/install.yaml
   kubectl -n flux-system get pods
   ```

1. Create the deploy key for Flux to pull from the private repo:

   ```bash
   # Generate a deploy key (do this once, store securely)
   ssh-keygen -t ed25519 -f /tmp/gitops-veil-deploy -N ""

   # Add the public key to GitHub repo Settings > Deploy keys (read-only)
   cat /tmp/gitops-veil-deploy.pub

   # Create the secret in-cluster
   kubectl -n flux-system create secret generic gitops-veil-deploy-key \
     --from-file=identity=/tmp/gitops-veil-deploy \
     --from-literal=known_hosts="github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"

   # Clean up local key
   rm /tmp/gitops-veil-deploy /tmp/gitops-veil-deploy.pub
   ```

1. Bootstrap the SOPS age key. Flux's kustomize-controller decrypts
   `gitops-veil/private/*.sops.yaml` using an age private key mounted via
   a Kubernetes Secret in `flux-system`. The matching public key is
   committed at `gitops-veil/.sops.yaml`; the private key is held in
   `nixos-config/secrets/sops-age.key` (git-secret encrypted).

   ```bash
   # From the nixos-config workspace
   make reveal-secrets   # decrypts secrets/* including sops-age.key

   kubectl -n flux-system create secret generic sops-age \
     --from-file=age.agekey=secrets/sops-age.key

   # Sanity check: the kustomize-controller pod should see the key
   kubectl -n flux-system get secret sops-age
   ```

   To rotate the age key later, see
   [SOPS workflow](runbooks/sops-workflow.md#rotate-the-age-keypair).

1. Apply the GitOps bootstrap (GitRepository + Kustomization):

   ```bash
   kubectl apply -f gitops-veil/bootstrap/
   ```

1. Verify Flux is reconciling:

   ```bash
   kubectl -n flux-system get gitrepositories,kustomizations
   kubectl get hr -A
   ```

### Workflow after bootstrap

Edit manifests locally in `gitops-veil/`, then:

```bash
cd gitops-veil
git add . && git commit -m "description" && git push
# Flux auto-reconciles within ~1 minute
```

Watch reconciliation:

```bash
kubectl -n flux-system get kustomizations -w
```

**In config:**

- `gitops-veil/` submodule contains all veil cluster manifests
- `gitops-veil/bootstrap/` contains the GitRepository and Kustomization that
  point Flux at the repo itself
- `gitops-veil/.sops.yaml` declares the age public key + creation_rules
  for encrypted secret manifests under `private/`
- [SOPS workflow](runbooks/sops-workflow.md) — encrypt, edit, age-key
  rotation

---

## cert-manager CA secret

The `home-ca` ClusterIssuer signs TLS for veil cluster services. The
CA keypair lives in `secrets/home-ca.{crt,key}` (git-secret); the
public root is checked in as `assets/certs/rootCA.pem` and trusted
system-wide on every NixOS host via `security.pki.certificateFiles`
in `hosts/common` (skaia) and `hosts/server-common` (hive +
meteor-1..4).

With secrets revealed (GPG key setup), seed the in-cluster CA secret:

```bash
kubectl -n cert-manager create secret tls home-ca-secret \
  --cert=secrets/home-ca.crt \
  --key=secrets/home-ca.key
```

The `cert-manager` namespace is auto-created by the Flux HelmRelease
(`gitops-veil/public/cert-manager.yaml`); only run `kubectl create
ns cert-manager` first if you're seeding the secret pre-Flux. The
ClusterIssuer itself is defined in
`gitops-veil/issuer/clusterissuer.yaml` and is referenced from
ingresses via `cert-manager.io/cluster-issuer: "home-ca"`.

To rotate the CA, see [docs/runbooks/home-ca-rotation.md][home-ca-rotation].

[home-ca-rotation]: runbooks/home-ca-rotation.md

---

## MinIO root credentials (object-store)

**Context:** The MinIO HelmRelease reads its root user/password from the
Secret `minio-root` (`auth.existingSecret`). This is now the SOPS Secret
`gitops-veil/private/minio-root.sops.yaml`, applied by Flux — there is **no**
manual Secret to create. MinIO is the *only* consumer of the root credential;
every application uses a dedicated, bucket-scoped MinIO user instead:

| User | Policy (buckets) | Secret source |
| --- | --- | --- |
| `registry-svc` | `registry` | `gitops-veil/private/registry-s3.sops.yaml` |
| `jsa-agent` | `job-search-agent` | `job-search-2026` (see its `COLD-START.md`) |
| `stiletto-svc` | `stiletto`, `stiletto-scratch` | `stiletto/stiletto-secrets` (out-of-band, ArgoCD `IgnoreExtraneous`) |

**Cold start:** nothing manual for root — once Flux has decryption wired
(see `gitops-veil/.sops.yaml`) it applies `minio-root` before MinIO starts.
The scoped *application* users are MinIO IAM objects (not Flux-managed) and
must be provisioned with a throwaway `mc` pod using the root credential;
each consumer's cold-start doc carries the exact snippet (see
[Docker registry (in-cluster, veil)](#docker-registry-in-cluster-veil)).

To rotate the root password, see
[MinIO root rotation](runbooks/minio-root-rotation.md).
To heal, move, or reclaim a drive, see
[MinIO drive maintenance](runbooks/minio-drive-maintenance.md).

**In config:**

- `gitops-veil/public/minio.yaml` — HelmRelease, `auth.existingSecret`
- `gitops-veil/private/minio-root.sops.yaml` — root creds (SOPS)

---

## User cache ZFS dataset (outside `$HOME`)

**Context:** `~/.cache` can grow large and is not worth keeping in ZFS
snapshots. To avoid login races and nested filesystem ordering issues, mount
the cache dataset outside `$HOME` and point `XDG_CACHE_HOME` to it.

**Step-by-step:**

1. Create the dataset with a legacy mountpoint and disable autosnapshots:

   ```sh
   zfs create -o mountpoint=legacy fastdisk/user/home/dlk-cache
   zfs set com.sun:auto-snapshot=false fastdisk/user/home/dlk-cache
   ```

1. Add a persistent mount for the cache outside `$HOME` in the host config:

   ```nix
   # hosts/skaia/default.nix
   # COLD START: Create ZFS dataset fastdisk/user/home/dlk-cache with legacy
   # mountpoint and disable autosnapshots on it. Mount outside $HOME.
   fileSystems."/fastcache/dlk" = {
     device = "fastdisk/user/home/dlk-cache";
     fsType = "zfs";
   };
   ```

1. Rebuild and switch to activate the mount:

   ```sh
   sudo nixos-rebuild switch --flake /etc/nixos#skaia
   ```

1. Create the mountpoint and set ownership:

   ```sh
   sudo mkdir -p /fastcache/dlk
   sudo chown -R dlk:users /fastcache/dlk
   ```

1. Point the user cache to the new location (Home Manager):

   ```nix
   # home/default.nix
   xdg.cacheHome = "/fastcache/dlk";
   ```

**Recovering space from past snapshots:**

Moving the cache prevents future snapshots from including it, but existing
snapshots may still hold space. Review and destroy old snapshots as needed:

```sh
# Inspect snapshot usage at the home dataset level
zfs get used,usedbysnapshots fastdisk/user/home/dlk

# List snapshots with sizes (oldest first)
zfs list -t snapshot -o name,used,creation -s creation \
  fastdisk/user/home/dlk | cat

# Destroy specific snapshots you no longer need (example)
sudo zfs destroy fastdisk/user/home/dlk@auto-2025-09-10-1200

# Or destroy a range after careful review (example shows first 10)
# WARNING: This is irreversible; confirm names before running
zfs list -H -t snapshot -o name -s creation fastdisk/user/home/dlk | \
  sed -n '1,10p' | xargs -n1 sudo zfs destroy
```

**In config:**

- See `hosts/skaia/default.nix` for the `fileSystems."/home/dlk/.cache"` entry
  and the `# COLD START:` annotation.

---

## Render scratch ZFS dataset (`skaia`)

**Context:** Renders rewrite large files. On `fastdisk/user/home/dlk`
those copies stay in `zfs-auto-snapshot` until the hourly (24h) or
daily (7d) snapshot that saw them is gone. `~/scratch` is a separate
dataset with snapshots off, a 1M record size, and compression off.

The dataset is mounted at `/fastscratch/dlk`, outside `$HOME`, for the
same reason as the cache. `~/scratch` is a symlink to that mount.

An hourly scan measures bytes whose birth time is older than 7 days.
Prometheus warns (`ScratchDataStale`) when that is more than 10 GiB.
Two more warnings fire if the scan itself fails or stops running.

**Step-by-step:**

1. Create the dataset before rebuilding a config that mounts it. If
   the dataset is missing, the mount unit fails during switch:

   ```sh
   sudo zfs create \
     -o mountpoint=legacy \
     -o com.sun:auto-snapshot=false \
     -o recordsize=1M \
     -o compression=off \
     -o atime=off \
     fastdisk/user/home/dlk-scratch
   sudo mkdir -p /fastscratch/dlk
   ```

1. Rebuild and switch:

   ```sh
   sudo nixos-rebuild switch --flake /etc/nixos#skaia
   ```

   The activation mounts the dataset, links `~/scratch`, and starts
   the age scan. A boot-time service sets the four properties again
   and chowns the mounted dataset root to `dlk:users`. Chown before
   the mount only changes the directory underneath it.

1. Confirm the mount, the symlink, and the properties:

   ```sh
   findmnt -T /fastscratch/dlk
   ls -ld /home/dlk/scratch /fastscratch/dlk
   zfs get com.sun:auto-snapshot,recordsize,compression,atime \
     fastdisk/user/home/dlk-scratch
   ```

**Using it:** Put render working trees and `TMPDIR` here. Copy
finished files back under `~/workspace` when they should join normal
snapshot history. `/tmp` is on `fastdisk/system/root`, which is
snapshotted, so it has the same rewrite cost as home.

**In config:**

- `hosts/skaia/scratch.nix` — mount, symlink, property service, age
  scan
- `modules/prometheus-rules.nix` — `ScratchDataStale`,
  `ScratchAgeScanFailing`, `ScratchAgeScanStalled`
- `docs/OBSERVABILITY.md` — what those alerts mean

---

## Router port forwards for `skaia` ingress

**Context:** External access to public web content and Teleport passes through
the TP-Link AC2300 router. The router must forward specific TCP ports to
`skaia` before these services become reachable from the internet.

**Step-by-step:**

1. Sign in to the router admin UI (default `http://192.168.0.1`) with an admin
   account.
1. Navigate to **NAT Forwarding → Virtual Servers**.
1. Add or update entries so that:
   - TCP `80` → `192.168.0.160` (`skaia`, nginx HTTP)
   - TCP `443` → `192.168.0.160` (`skaia`, nginx HTTPS)
   - UDP `8000` → `192.168.0.160` (`skaia`, SRS WebRTC media)
   - TCP `3023` → `192.168.0.160` (`skaia`, Teleport proxy)
   - TCP `3024` → `192.168.0.160` (`skaia`, Teleport reverse tunnel)
1. Save changes and confirm the new rules are active. The router may require a
   reboot to apply updates.
1. Ensure public DNS records point at the router's WAN IP. `ddclient` updates
   `valueof.info`, `teleport.valueof.info`, and `urbit.valueof.info`
   automatically once secrets are in place.
1. Verify externally by connecting through a non-LAN network (e.g., mobile
   hotspot) and running:

   ```sh
   curl -I http://valueof.info/
   curl -I https://teleport.valueof.info/
   tsh login --proxy teleport.valueof.info:443
   # Confirm reverse tunnel port is reachable
   nc -vz valueof.info 3024
   ```

**In config:**

- `hosts/skaia/nginx.nix` — see the `# COLD START:` comment preceding the nginx
  service.
- `hosts/skaia/teleport.nix` — see the `# COLD START:` comment preceding the
  Teleport service.

---

## Teleport cluster bootstrap

**Context:** Teleport provides authenticated access (SSH, Kubernetes, web apps).
The initial admin user and node enrollments require manual steps.

**Step-by-step:**

1. After deploying `skaia` with Teleport enabled, create the storage directory
   if it does not exist (usually handled automatically):

   ```sh
   sudo install -d -m 700 /var/lib/teleport
   ```

1. Generate the first administrator:

   ```sh
   sudo tctl users add <admin-user> --roles=editor,access
   ```

   This prints a one-time invitation URL such as
   `https://teleport.valueof.info/web/invite/...`. Open it in a browser (the
   request stays on nginx with an ACME certificate) or continue via CLI in the
   next step.

1. Log in from your workstation (or from `skaia` for the first run):

   ```sh
   tsh login --proxy teleport.valueof.info:443 --user=<admin-user>
   ```

   If the invite was completed in the browser, `tsh login` should proceed
   without additional prompts. This step only provisions Teleport credentials
   for the user; node enrollment happens separately.

1. Grant each user the Unix logins they should be allowed to assume. Without
   this, SSH and Kubernetes access will be denied even though the user can
   authenticate:

   ```sh
   sudo tctl users update <admin-user> --set-logins=dlk,root
   # repeat for any additional users
   ```

   After changing roles or logins, have the user re-run `tsh logout` and
   `tsh login ...` so new certificates pick up the updated traits.

1. Grant Kubernetes RBAC for Teleport-issued credentials. For quick
   administrative access you can map the user into `system:masters`:

   ```sh
   sudo tctl users update <admin-user> --set-kubernetes-groups=system:masters
   ```

   Re-login with `tsh logout`/`tsh login` to refresh certificates.

1. For each server you want in Teleport (e.g., `skaia`, `meteor-*`), mint a
   one-time join token and stage it on the host. Write the token to a
   file owned by `dlk`, and copy it with plain `scp`. A root-owned
   mode `600` file cannot be read by `scp`, and `sudo scp` logs in as
   `root`, which the servers reject:

   ```sh
   # Example for meteor-1 (repeat for each host, adjusting names)
   sudo tctl tokens add --type=node --format=text --ttl=1h \
     --labels=host=meteor-1 > /tmp/meteor-1.token
   chmod 600 /tmp/meteor-1.token
   scp /tmp/meteor-1.token meteor-1.home.arpa:/tmp/meteor-1.token
   rm -f /tmp/meteor-1.token
   ```

   On the target host:

   ```sh
   sudo mkdir -p /etc/nixos/secrets/teleport
   sudo install -m 600 /tmp/meteor-1.token \
     /etc/nixos/secrets/teleport/meteor-1.token
   rm -f /tmp/meteor-1.token
   sudo systemctl restart teleport-node
   ```

   If the token file is empty or missing, the service starts using
   cached creds. A fresh disk has no cached identity, so it needs a
   current token.

1. Verify from the Teleport auth server that the node registered. On `skaia`:

   ```sh
   sudo systemctl status teleport
   tsh ls
   ```

   Nodes running `custom.teleportNode` will show up alongside the proxy host.

1. Once a node appears, wipe the token file to avoid storing long-lived join
   secrets:

   ```sh
   sudo truncate -s0 /etc/nixos/secrets/teleport/meteor-1.token
   ```

**In config:**

- `hosts/skaia/teleport.nix` contains the Teleport service definition and
  `# COLD START:` notes.
- Future host-specific Teleport agent modules should add their own `# COLD START`
  comments referencing the join token requirement.

1. Test Kubernetes access via Teleport once the kubernetes service is enabled on
   `skaia`:

   ```sh
   tsh kube login skaia
   tsh kubectl -n default get pods
   ```

   If this fails, confirm the user has the expected Kubernetes groups and
   that `skaia` can reach the k3s API on port `6443`.

1. The Teleport pre-start hook normalizes the copied k3s kubeconfig so the
   cluster/context is named `skaia`. If you ever need to rotate the kubeconfig
   manually, copy the raw k3s config and replace every `name: default`,
   `cluster: default`, and `user: default` with `skaia`, then ensure
   `current-context: skaia`.

---

## ArgoCD repository credentials

**Context:** ArgoCD needs SSH credentials to access private Git repositories.
The SSH key is stored encrypted in `secrets/argocd-repo-key`.

**Step-by-step:**

1. Ensure secrets are revealed:

   ```bash
   make reveal-secrets
   ```

1. Create the ArgoCD repository secret:

   ```bash
   kubectl -n argocd create secret generic argocd-repo-creds \
     --from-literal=type=git \
     --from-literal=url=git@github.com:othercriteria \
     --from-file=sshPrivateKey=secrets/argocd-repo-key
   kubectl -n argocd label secret argocd-repo-creds \
     argocd.argoproj.io/secret-type=repo-creds
   ```

   This creates a credential template that matches all repos under the
   `othercriteria` GitHub account.

1. Verify in ArgoCD UI: Settings → Repository certificates and known hosts
   should show the credential, and you can now add Applications pointing to
   private repos.

**In config:**

- `secrets/argocd-repo-key` — SSH private key (encrypted via git-secret)
- The secret uses `repo-creds` type (credential template) rather than a
  per-repo secret, so it applies to all matching repos automatically

---

## Docker registry (in-cluster, veil)

**Context:** The veil cluster runs an in-cluster Docker Registry backed by
MinIO (`registry` bucket). Storage credentials are a dedicated, bucket-scoped
MinIO user (`registry-svc`), delivered as the SOPS Secret
`gitops-veil/private/registry-s3.sops.yaml` and applied by Flux — there is no
manual Secret to create. Manifest deletes and a nightly garbage-collect
CronJob are enabled in the HelmRelease.

**Manual step** (MinIO objects are not Flux-managed): create the bucket and
the scoped `registry-svc` user, with a secret matching the SOPS Secret. Run
*after* Flux has applied `registry-s3` (the snippet reads the secret as the
source of truth), using a throwaway `mc` pod with the MinIO root credential:

```bash
ROOT_USER=$(kubectl -n object-store get secret minio-root \
  -o jsonpath='{.data.root-user}' | base64 -d)
ROOT_PASS=$(kubectl -n object-store get secret minio-root \
  -o jsonpath='{.data.root-password}' | base64 -d)
REG_KEY=registry-svc
REG_SECRET=$(kubectl -n registry get secret registry-s3 \
  -o jsonpath='{.data.s3SecretKey}' | base64 -d)

kubectl -n object-store run mc-bootstrap --image=minio/mc --restart=Never \
  --env=ROOT_USER="$ROOT_USER" --env=ROOT_PASS="$ROOT_PASS" \
  --env=REG_KEY="$REG_KEY" --env=REG_SECRET="$REG_SECRET" \
  --command -- sh -c '
set -e
mc alias set m \
  "http://object-store-minio.object-store.svc.cluster.local:9000" \
  "$ROOT_USER" "$ROOT_PASS"
mc mb --ignore-existing m/registry
cat > /tmp/p.json <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:*"],
"Resource":["arn:aws:s3:::registry","arn:aws:s3:::registry/*"]}]}
JSON
mc admin policy create m registry-rw /tmp/p.json || true
mc admin user add m "$REG_KEY" "$REG_SECRET" || true
mc admin policy attach m registry-rw --user "$REG_KEY"
'
kubectl -n object-store logs mc-bootstrap        # verify, then:
kubectl -n object-store delete pod mc-bootstrap
```

The registry is then reachable at `https://registry.veil.home.arpa`. Push
with `docker tag ... registry.veil.home.arpa/<img>` then `docker push`.

**Pruning:** with deletes enabled, remove a tag by its manifest digest
(`curl -I -H 'Accept: application/vnd.oci.image.index.v1+json' .../manifests/<tag>`
to read `Docker-Content-Digest`, then `DELETE .../manifests/<digest>`). Note
the delete is digest-scoped: every tag sharing that digest is removed. The
nightly GC CronJob reclaims the blobs.

**In config:**

- `gitops-veil/public/registry.yaml` — HelmRelease (delete + nightly GC on)
- `gitops-veil/private/registry-s3.sops.yaml` — scoped MinIO creds (SOPS)
- MinIO S3 backend via `s3.veil.home.arpa`; TLS via cert-manager (home CA)

---

## Harmonia binary cache signing key

**Context:** Harmonia serves the nix store from `skaia` to other LAN hosts. It
signs cached derivations with a private key; clients verify with the
corresponding public key.

**Step-by-step:**

1. Generate the signing keypair (one-time, from the repo root):

   ```sh
   nix-store --generate-binary-cache-key cache.home.arpa \
     secrets/harmonia-cache-private-key \
     assets/harmonia-cache-public-key.txt
   ```

   The public key file will contain something like:

   ```text
   cache.home.arpa:AbCdEf123...base64...==
   ```

1. Add the private key to git-secret and encrypt:

   ```sh
   git secret add secrets/harmonia-cache-private-key
   git secret hide
   ```

1. Commit both files:

   ```sh
   git add secrets/harmonia-cache-private-key.secret \
           assets/harmonia-cache-public-key.txt \
           .gitignore
   git commit -m "feat: add harmonia binary cache signing keys"
   ```

1. Deploy to `skaia`:

   ```sh
   make reveal-secrets
   make apply-host HOST=skaia
   ```

1. Verify Harmonia is serving:

   ```sh
   curl -I http://cache.home.arpa/nix-cache-info
   ```

   Expected output includes `StoreDir: /nix/store` and `Priority: 30`.

1. Deploy to meteors to pick up the new substituter config:

   ```sh
   make apply-host HOST=meteor-1
   # repeat for other hosts
   ```

1. Test that meteors use the cache by building something available on skaia:

   ```sh
   # On a meteor, with nix verbose output
   nix build nixpkgs#hello --print-build-logs -v 2>&1 | grep cache.home.arpa
   ```

**In config:**

- `modules/harmonia.nix` — service definition (skaia only)
- `hosts/skaia/nginx.nix` — reverse proxy for `cache.home.arpa`
- `hosts/skaia/unbound.nix` — DNS record for `cache.home.arpa`
- `hosts/server-common/default.nix` — substituter config for meteor nodes
- `assets/harmonia-cache-public-key.txt` — public key (plain text, committed)
- `secrets/harmonia-cache-private-key` — private key (git-secret encrypted)

Rotation is an ongoing operation, not a cold-start step. See
`docs/runbooks/harmonia-key-rotation.md`.

---

## Hive migration and bootstrap

**Context:** `hive` is a headless server running Urbit. It streams metrics and
logs to `skaia` for centralized observability.

**Prerequisites:**

- Existing hive system with LUKS-encrypted root, storage mounts
- Old config archived at `~/configuration.nix.old` on hive

**Migration steps:**

1. Clone the config repo on hive:

   ```sh
   sudo git clone https://github.com/othercriteria/nixos-config.git /etc/nixos
   cd /etc/nixos && sudo make reveal-secrets
   ```

1. Build and switch on hive:

   ```sh
   sudo nixos-rebuild switch --flake /etc/nixos#hive
   ```

   Note: This syncs `/etc/nixos/` from the repo, so any manually-placed files
   (like Teleport tokens) must be added *after* this step.

1. Generate Teleport join token on skaia and deploy to hive:

   ```sh
   # On skaia
   sudo tctl tokens add --type=node --ttl=1h --format=text > /tmp/hive.token

   # Copy to hive (after nixos-rebuild, so the sync doesn't overwrite it)
   ssh hive.home.arpa 'sudo mkdir -p /etc/nixos/secrets/teleport'
   scp /tmp/hive.token hive.home.arpa:/tmp/
   ssh hive.home.arpa 'sudo mv /tmp/hive.token /etc/nixos/secrets/teleport/ && \
     sudo chmod 600 /etc/nixos/secrets/teleport/hive.token'
   rm /tmp/hive.token
   ```

1. Restart teleport-node on hive to pick up the token:

   ```sh
   ssh hive.home.arpa 'sudo systemctl restart teleport-node'
   ```

1. Verify Teleport joined (on skaia):

   ```sh
   tsh ls
   # Should show: hive  192.168.0.144:3022  role=urbit,site=residence-1
   ```

1. Verify other services on hive:

   ```sh
   # Observability (metrics stream to skaia)
   systemctl status prometheus-node-exporter netdata alloy

   # Check netdata is streaming to skaia
   journalctl -u netdata | grep -i stream
   ```

1. Verify in skaia's observability:

   ```sh
   # Prometheus should show hive target
   curl -s localhost:9001/api/v1/targets | jq '.data.activeTargets[] | select(.labels.job=="hive")'

   # Netdata dashboard should show hive as a child node
   # Visit netdata.home.arpa and look for hive in the node list
   ```

1. Truncate the Teleport token after successful join:

   ```sh
   ssh hive.home.arpa 'sudo truncate -s0 /etc/nixos/secrets/teleport/hive.token'
   ```

### Urbit

Urbit ships/fakes are stored under `~/workspace/urbit/` on hive:

- `taptev-donwyx` — main ship
- `zod` — local fakeship for testing
- `zod-backup-*` — backups

Urbit is run manually (not as a systemd service) via:

```sh
cd ~/workspace/urbit/taptev-donwyx
./urbit .
```

The web interface is exposed on port 8080 and proxied through skaia's nginx at
`https://urbit.valueof.info`.

**In config:**

- `hosts/hive/default.nix` — main configuration
- `hosts/hive/observability.nix` — metrics/logs streaming to skaia
- `hosts/skaia/observability.nix` — netdata parent + prometheus scrape for hive
- `hosts/skaia/nginx.nix` — urbit.valueof.info proxy to hive:8080

---

## GitHub Actions self-hosted runners

**Context:** CI runs on self-hosted runners on `skaia`. Three runner
instances are configured:

- **skaia** (nixos-config): Full toolchain with KVM access for NixOS
  integration tests. Builds populate the Harmonia cache.
- **skaia-rpm** and **skaia-rpm-2**
  (remedial-portfolio-management): Two identical ephemeral runners.
  A second instance lets GitHub assignment latency overlap the other
  runner's work. Minimal packages; `nix develop` provides the Python
  toolchain.

All three share the `github-runner` user/group and run in ephemeral
mode. Both RPM runners share `secrets/github-runner-token-rpm`.

### nixos-config runner

Managed declaratively via `modules/github-runner.nix` using the built-in
NixOS `services.github-runners` module.

1. Create a fine-grained Personal Access Token (PAT) on GitHub:

   - Go to GitHub → Settings → Developer settings → Personal access
     tokens → Fine-grained tokens
   - Generate new token with:
     - Repository access: Only select repositories → `nixos-config`
     - Permissions → Repository permissions → Administration:
       Read and write (grants self-hosted runner management)
   - Copy the token (starts with `github_pat_...`)

1. Store the token as a secret:

   ```sh
   echo -n 'github_pat_...' > secrets/github-runner-token
   git secret add secrets/github-runner-token
   git secret hide
   git add secrets/github-runner-token.secret
   git commit -m "feat: add github runner token"
   ```

1. Enable the runner in your host config
   (e.g., `hosts/skaia/default.nix`):

   ```nix
   imports = [ ../../modules/github-runner.nix ];
   custom.githubRunner.enable = true;
   ```

1. Deploy:

   ```sh
   make reveal-secrets
   make apply-host HOST=skaia
   ```

1. Verify the runner registered:

   ```sh
   systemctl status github-runner-skaia
   # Should show: Active: active (running)
   # And: Listening for Jobs
   ```

1. Verify in GitHub UI:

   - Repository → Settings → Actions → Runners
   - Should show: `skaia` with status **Idle** and labels
     `self-hosted`, `Linux`, `X64`, `nixos`, `kvm`

### RPM runners

Configured directly in `hosts/skaia/default.nix` using
`services.github-runners.skaia-rpm` and
`services.github-runners.skaia-rpm-2` (same URL, labels, token).
Uses minimal `extraPackages` because `nix develop` provides the
full Python/uv/pyright/ruff toolchain.

1. Create a fine-grained PAT scoped to
   `othercriteria/remedial-portfolio-management` with
   "Read and Write access to repository self hosted runners".

1. Store the token as a secret:

   ```sh
   echo -n 'github_pat_...' > secrets/github-runner-token-rpm
   git secret add secrets/github-runner-token-rpm
   git secret hide
   git add secrets/github-runner-token-rpm.secret
   git commit -m "feat: add github runner token for RPM"
   ```

1. Deploy:

   ```sh
   make reveal-secrets
   make apply-host HOST=skaia
   ```

1. Verify both runners registered:

   ```sh
   systemctl status github-runner-skaia-rpm
   systemctl status github-runner-skaia-rpm-2
   # Should show: Active: active (running)
   # And: Listening for Jobs
   ```

1. Verify in GitHub UI:

   - Repository → Settings → Actions → Runners
   - Should show: `skaia-rpm` and `skaia-rpm-2`, each **Idle** with
     labels `self-hosted`, `Linux`, `X64`, `nixos`

**In config:**

- `modules/github-runner.nix` — nixos-config runner module
- `hosts/skaia/default.nix` — RPM runner definitions
- `.github/workflows/ci.yml` — CI workflow using
  `runs-on: self-hosted`
- All three runners share the `github-runner` user; nixos-config
  has KVM access, RPM runners use minimal packages
- nixos-config builds populate `/nix/store`, served by Harmonia

---

## SRS WebRTC streaming failover

**Context:** Self-hosted WebRTC streaming via SRS provides a failover for Twitch
streams. OBS publishes via WHIP to `stream.valueof.info`, and viewers connect
via WHEP for low-latency (<2-3s) playback.

**Prerequisites:**

- DNS A record for `stream.valueof.info` pointing to `skaia`'s public IP
- Router UDP port forward (see [Router port forwards](#router-port-forwards-for-skaia-ingress))
- Docker/containerd running on `skaia`
- Bearer token secret for WHIP authentication

**Step-by-step:**

1. Create the WHIP bearer token secret:

   ```sh
   # Generate a secure random token
   openssl rand -base64 32 > secrets/srs-whip-bearer-token

   # Add to git-secret and encrypt
   git secret add secrets/srs-whip-bearer-token
   git secret hide

   # Commit the encrypted secret
   git add secrets/srs-whip-bearer-token.secret .gitignore
   git commit -m "feat: add SRS WHIP bearer token secret"
   ```

1. Ensure the DNS A record exists. ddclient on skaia already publishes
   the `stream` label. Namecheap wants that host label, not the FQDN
   `stream.valueof.info`.

1. Verify the router forwards UDP `8000` to `skaia` (see [Router port forwards](#router-port-forwards-for-skaia-ingress)).

1. After deploying the config, verify the SRS container is running:

   ```sh
   docker ps | grep srs
   # Should show ossrs/srs:5 container
   ```

1. Verify the nginx vhost responds:

   ```sh
   curl -I https://stream.valueof.info/
   # Should return 200 OK
   ```

1. Verify the auth service is running:

   ```sh
   systemctl status srs-auth
   ```

1. Test WHIP publishing from OBS:
   - Settings → Stream → Service: WHIP
   - Server: `https://stream.valueof.info/rtc/v1/whip/?app=live&stream=main`
   - Bearer Token: contents of `/etc/nixos/secrets/srs-whip-bearer-token`
   - Start streaming and check for errors

1. Test WHEP playback from a browser. Open
   `https://stream.valueof.info/`. The page connects by itself.
   Tap the video for sound. The SRS demo player and `/console/`
   are not exposed on this vhost.

**In config:**

- `hosts/skaia/streaming.nix` — SRS container, nginx vhost, firewall rules

---

## Home Assistant integration

**Context:** Home Assistant Yellow (or similar) runs on the LAN at `192.168.0.184`.
Integration with skaia provides secure external access via nginx, metrics in
Prometheus/Grafana, and fail2ban protection against brute-force attacks.

### HA Integration Prerequisites

- Home Assistant is running and accessible at `http://192.168.0.184:8123`
- You have admin access to Home Assistant

### HA Integration Steps

1. **Enable 2FA/TOTP in Home Assistant** (strongly recommended before external
   access):

   - Go to Settings → People → [your user]
   - Click "Enable Multi-factor Authentication"
   - Set up TOTP with your authenticator app

1. **Configure trusted proxies in Home Assistant** (required for nginx
   proxy). Since Core 2026.8 this is UI-only; an `http:` block in
   `configuration.yaml` is ignored and raises a repair.

   Settings → System → Network → HTTP server:

   - Enable "Use X-Forwarded-For header"
   - Add trusted proxy `192.168.0.160/32` (skaia nginx)

   Without this, HA returns `400 Bad Request` for proxied requests.

1. **Enable Prometheus integration in Home Assistant** (requires YAML config):

   SSH into your Home Assistant or use the File Editor add-on to edit
   `configuration.yaml`. Add:

   ```yaml
   # Enable Prometheus metrics endpoint at /api/prometheus
   prometheus:
   ```

   For more control over what's exported, you can filter entities:

   ```yaml
   prometheus:
     namespace: hass
     filter:
       include_domains:
         - sensor
         - binary_sensor
         - light
         - switch
         - climate
       exclude_entity_globs:
         - sensor.* _battery  # Exclude noisy battery sensors if desired
   ```

   After saving, restart Home Assistant (Settings → System → Restart).

   Verify it's working:

   ```sh
   curl -s http://192.168.0.184:8123/api/prometheus
   # Should return Prometheus metrics text
   ```

1. **Create a long-lived access token for Prometheus scraping:**

   - Click your username in the HA sidebar (bottom left)
   - Scroll to "Long-Lived Access Tokens"
   - Click "Create Token"
   - Name it `nixos-prometheus` (or similar)
   - Copy the token immediately (you won't see it again)

1. **Store the token as a secret:**

   ```sh
   # IMPORTANT: Use -n to avoid trailing newline
   echo -n 'eyJ0eXAi...' > secrets/homeassistant-token
   git secret add secrets/homeassistant-token
   git secret hide
   git add secrets/homeassistant-token.secret
   git commit -m "feat: add homeassistant prometheus token"
   ```

1. **Deploy to skaia:**

   ```sh
   make reveal-secrets
   make apply-host HOST=skaia
   ```

1. **Fix token permissions for Prometheus:**

   Prometheus runs as the `prometheus` user and needs to read the token:

   ```sh
   sudo chown prometheus:prometheus /etc/nixos/secrets/homeassistant-token
   sudo chmod 400 /etc/nixos/secrets/homeassistant-token
   ```

1. **Trigger ACME certificate issuance** (first time only):

   The initial deploy creates a self-signed placeholder. Trigger the real
   Let's Encrypt certificate:

   ```sh
   sudo systemctl start acme-assistant.valueof.info.service
   sudo systemctl reload nginx
   ```

1. **Verify the nginx proxy is working:**

   ```sh
   # LAN access
   curl -I http://assistant.home.arpa/

   # External access (after DNS propagates)
   curl -I https://assistant.valueof.info/
   ```

1. **Verify Prometheus is scraping HA metrics:**

   ```sh
   curl -s localhost:9001/api/v1/targets | jq '.data.activeTargets[] | select(.labels.job=="homeassistant")'
   ```

**In config:**

- `hosts/skaia/homeassistant.nix` — nginx proxy, fail2ban, prometheus scrape
- `hosts/skaia/unbound.nix` — DNS `assistant.home.arpa` → skaia (for port 80
  proxy, not direct to HA)
- `hosts/skaia/ddclient.nix` — Dynamic DNS for `assistant.valueof.info`
- `modules/prometheus-rules.nix` — alerting rules for auth failures

---

## Home Assistant Z-Wave keys

**Context:** The Yellow runs the Z-Wave JS add-on for the SONOFF
Dongle-MZG23. The add-on holds the keys for every secure Z-Wave
device. Those keys live in the add-on configuration on the Yellow.
`secrets/zwave-js-keys` is the encrypted off-box backup. Nothing in
Nix copies this file onto a host, and it is not installed under
`/etc/nixos/secrets/`.

### Restore the keys

1. **Reveal the backup:**

   ```sh
   make reveal-secrets
   ```

1. **Paste each key** into the Z-Wave JS add-on configuration on the
   Yellow, using the same field name:

   - `network_key`
   - `s0_legacy_key`
   - `s2_access_control_key`
   - `s2_authenticated_key`
   - `s2_unauthenticated_key`
   - `lr_s2_access_control_key`
   - `lr_s2_authenticated_key`

   `home_id` in the file identifies the network. It is not a key, and
   it is not pasted into a key field.

1. **Restart the add-on** and confirm the controller returns with the
   same home ID.

### Store the keys again after they change

If the add-on generates new keys, replace `secrets/zwave-js-keys`,
then encrypt the backup:

```sh
git secret hide
git add secrets/zwave-js-keys.secret
```

---

## Home Assistant SSH access

**Context:** SSH access to the Home Assistant Yellow allows agents (AI
assistants) to directly edit `configuration.yaml` and other files without
manual intervention.

### HA Integration Steps for SSH

1. **Install the Terminal & SSH add-on** in Home Assistant:

   - Settings → Add-ons → Add-on Store
   - Search for "Terminal & SSH" and install it

1. **Add your SSH public key** to the add-on configuration:

   ```yaml
   authorized_keys:
     - ssh-ed25519 AAAAC3... your-key-here
   ```

   Get your public key from skaia: `cat ~/.ssh/id_ed25519.pub`

1. **Enable SSH server** in the add-on config (ensure port is set, e.g., `22`)

1. **Start the add-on**

1. **Test SSH access** (use direct IP, not proxied hostname):

   ```sh
   ssh root@assistant-direct.home.arpa
   # or: ssh root@192.168.0.184
   ```

**In config:**

- `hosts/skaia/unbound.nix` — DNS `assistant-direct.home.arpa` → HA Yellow IP
  (bypasses nginx proxy for SSH)

---

## MQTT broker (NixOS ↔ Home Assistant)

**Context:** Mosquitto MQTT broker on skaia enables bidirectional state sharing
between NixOS infrastructure and Home Assistant.

### MQTT Integration Steps

1. **Generate MQTT passwords** (already done if following this guide):

   ```sh
   head -c 24 /dev/urandom | base64 > secrets/mqtt-homeassistant-password
   head -c 24 /dev/urandom | base64 > secrets/mqtt-nixos-password
   git secret add secrets/mqtt-homeassistant-password secrets/mqtt-nixos-password
   git secret hide
   ```

1. **Deploy to skaia:**

   ```sh
   make reveal-secrets
   make apply-host HOST=skaia
   ```

1. **Copy MQTT passwords to runtime location:**

   ```sh
   sudo cp ~/workspace/nixos-config/secrets/mqtt-*.password /etc/nixos/secrets/
   sudo chmod 600 /etc/nixos/secrets/mqtt-*.password
   ```

1. **Add MQTT integration in Home Assistant via UI:**

   - Settings → Devices & Services → Add Integration → MQTT
   - Broker: `192.168.0.160`
   - Port: `1883`
   - Username: `homeassistant`
   - Password: contents of `secrets/mqtt-homeassistant-password`

1. **Verify sensors appear** in Home Assistant:

   - Skaia GPU Temperature
   - Skaia GPU Utilization
   - Skaia GPU Memory Used
   - Skaia Status
   - Skaia Streaming
   - Skaia VPN
   - Meteor-4 GPU Temperature
   - Meteor-4 GPU Utilization
   - Meteor-4 GPU Memory Used

**Published MQTT topics:**

- `nixos/skaia/status` — online/offline
- `nixos/skaia/gpu/temperature` — GPU temp in °C
- `nixos/skaia/gpu/utilization` — GPU utilization %
- `nixos/skaia/gpu/memory_used` — GPU memory in MiB
- `nixos/skaia/streaming` — on/off (SRS WebRTC status)
- `nixos/skaia/vpn` — connected/disconnected
- `nixos/meteor-4/gpu/temperature` — GPU temp in °C
- `nixos/meteor-4/gpu/utilization` — GPU utilization %
- `nixos/meteor-4/gpu/memory_used` — GPU memory in MiB

meteor-4's sensors are not in this repo. They are MQTT sensor entries
in `/config/configuration.yaml` on the HA Yellow, parallel to skaia's.
On a new Yellow, add:

```yaml
    - name: "Meteor-4 GPU Temperature"
      state_topic: "nixos/meteor-4/gpu/temperature"
      unit_of_measurement: "°C"
      device_class: temperature
      state_class: measurement

    - name: "Meteor-4 GPU Utilization"
      state_topic: "nixos/meteor-4/gpu/utilization"
      unit_of_measurement: "%"
      state_class: measurement

    - name: "Meteor-4 GPU Memory Used"
      state_topic: "nixos/meteor-4/gpu/memory_used"
      unit_of_measurement: "MiB"
      state_class: measurement
```

**In config:**

- `hosts/skaia/mqtt.nix` — Mosquitto broker configuration
- `hosts/skaia/mqtt-state-publisher.nix` — NixOS state publisher service
- `hosts/meteor-4/mqtt-gpu.nix` — meteor-4 GPU publisher

---

## Interactive Brokers TWS first-time setup

**Context:** TWS (Trader Workstation) provides API access for trading tools.
Installed declaratively via `modules/tws.nix`.

**Step-by-step:**

1. Launch TWS:

   ```sh
   tws
   ```

1. Log in with your IBKR credentials and complete 2FA.

1. Enable API access:

   - Configure → Settings → API → Settings
   - Check "Enable ActiveX and Socket Clients"
   - Set Socket port: `4002` (paper) or `4001` (live)

1. (Optional) Set Java heap to 4096 MB for bulk data operations:

   - Configure → Settings → API → Precautions

**Updating TWS:** When IBKR releases a new version, update the hash in
`modules/tws.nix`. The build error will show the new hash.

**In config:**

- `modules/tws.nix` — TWS package using buildFHSEnv for robust installation
- `home/default.nix` — `twsPackage` in home.packages
- `hosts/skaia/default.nix` — `_JAVA_AWT_WM_NONREPARENTING` session variable
  for Sway compatibility

---

## Printer configuration (Brother HL-L2350DW)

**Context:** Printer configuration in NixOS is inherently imperative — CUPS stores
printer definitions in its own database (`/var/lib/cups/`). The brlaser driver is
installed declaratively, but adding the printer and setting options requires
manual steps.

### Printer Requirements

- Avahi/mDNS enabled (provided by `hosts/skaia/airplay.nix` with `nssmdns4 = true`)
- brlaser driver installed (provided by `modules/printing.nix`)
- Printer powered on and connected to LAN

### Step-by-step (first-time setup)

1. **Discover the printer via mDNS:**

   ```sh
   avahi-browse -rt _pdl-datastream._tcp
   # Note the hostname (e.g., BRWD89C672FCCC5)
   ```

1. **Add the printer via CUPS web UI:**

   Open `http://localhost:631/admin` and add a new printer:

   - URI: `lpd://BRWD89C672FCCC5.local/BINARY_P1`
   - Driver: `Brother HL-L2350DW series (brlaser)`

   Alternatively via CLI:

   ```sh
   lpadmin -p Brother_HL-L2350DW_series \
     -v "lpd://BRWD89C672FCCC5.local/BINARY_P1" \
     -m drv:///brlaser.drv/brl2350dw.ppd \
     -E
   ```

1. **Set as default printer:**

   ```sh
   lpoptions -d Brother_HL-L2350DW_series
   ```

1. **Test printing:**

   ```sh
   echo "Test page from $(hostname) at $(date)" | lp -
   lpstat -t  # Verify job completed
   ```

### Important: Use `.local` suffix

The printer URI **must** use the `.local` mDNS suffix (e.g.,
`lpd://BRWD89C672FCCC5.local/...`) for name resolution to work. Without the
suffix, CUPS cannot resolve the hostname.

**In config:**

- `modules/printing.nix` — CUPS service and brlaser driver (declarative)
- `hosts/skaia/airplay.nix` — Avahi/mDNS with `nssmdns4 = true` (declarative)
- CUPS printer definition — stored in `/var/lib/cups/` (imperative)

---

## Forgejo on `skaia`

**Context:** `skaia` hosts a private, LAN-first Forgejo instance backed by
local PostgreSQL. The service state lives on dedicated ZFS datasets mounted at
`/var/lib/postgresql`, `/var/lib/forgejo`, `/var/lib/forgejo-repositories`,
and `/var/lib/forgejo-lfs`. The MVP keeps the web UI behind nginx at
`http://forgejo.home.arpa`, enables Git LFS, and disables Forgejo SSH until
the deployment has settled.

### ZFS datasets

1. Create the dedicated datasets:

   ```sh
   sudo zfs create -p -o mountpoint=legacy fastdisk/services/forgejo
   sudo zfs create -o mountpoint=legacy fastdisk/services/forgejo/postgresql
   sudo zfs create -o mountpoint=legacy fastdisk/services/forgejo/app
   sudo zfs create -o mountpoint=legacy fastdisk/services/forgejo/repos
   sudo zfs create -o mountpoint=legacy fastdisk/services/forgejo/lfs
   ```

1. If Forgejo was already running on the parent `/var` dataset, stop the
   services and copy the state into the datasets before switching the
   config:

   ```sh
   sudo systemctl stop forgejo postgresql

   sudo mkdir -p /mnt/forgejo-{pg,app,repos,lfs}
   sudo mount -t zfs fastdisk/services/forgejo/postgresql /mnt/forgejo-pg
   sudo mount -t zfs fastdisk/services/forgejo/app /mnt/forgejo-app
   sudo mount -t zfs fastdisk/services/forgejo/repos /mnt/forgejo-repos
   sudo mount -t zfs fastdisk/services/forgejo/lfs /mnt/forgejo-lfs

   sudo rsync -aHAX --numeric-ids /var/lib/postgresql/ /mnt/forgejo-pg/
   sudo rsync -aHAX --numeric-ids /var/lib/forgejo/ /mnt/forgejo-app/
   sudo rsync -aHAX --numeric-ids /var/lib/forgejo-repositories/ /mnt/forgejo-repos/
   sudo rsync -aHAX --numeric-ids /var/lib/forgejo-lfs/ /mnt/forgejo-lfs/

   sudo umount /mnt/forgejo-pg /mnt/forgejo-app /mnt/forgejo-repos /mnt/forgejo-lfs
   sudo rmdir /mnt/forgejo-pg /mnt/forgejo-app /mnt/forgejo-repos /mnt/forgejo-lfs
   ```

1. Move the old directories aside so the new mounts do not hide stale data on
   the parent dataset:

   ```sh
   sudo mv /var/lib/postgresql /var/lib/postgresql.pre-zfs
   sudo mv /var/lib/forgejo /var/lib/forgejo.pre-zfs
   sudo mv /var/lib/forgejo-repositories /var/lib/forgejo-repositories.pre-zfs
   sudo mv /var/lib/forgejo-lfs /var/lib/forgejo-lfs.pre-zfs

   sudo mkdir -p /var/lib/postgresql /var/lib/forgejo \
     /var/lib/forgejo-repositories /var/lib/forgejo-lfs
   ```

1. Switch to the config that mounts the datasets, then verify:

   ```sh
   sudo nixos-rebuild switch --flake /etc/nixos#skaia

   mount | grep '/var/lib/postgresql\|/var/lib/forgejo'
   systemctl status postgresql forgejo --no-pager
   ```

1. After verifying the service is healthy on the mounted datasets, remove the
   `.pre-zfs` rollback copies:

   ```sh
   sudo rm -rf /var/lib/postgresql.pre-zfs
   sudo rm -rf /var/lib/forgejo.pre-zfs
   sudo rm -rf /var/lib/forgejo-repositories.pre-zfs
   sudo rm -rf /var/lib/forgejo-lfs.pre-zfs
   ```

### Initial admin bootstrap

1. After Forgejo starts cleanly, create the first admin user:

   ```sh
   sudo -u forgejo forgejo admin user create \
     --config /var/lib/forgejo/custom/conf/app.ini \
     --username dlk \
     --email othercriteria@gmail.com \
     --admin \
     --password 'choose-a-strong-password'
   ```

1. Log in at `http://forgejo.home.arpa/`.

1. Create a personal access token for local Git and agent workflows.

1. Create private repositories as needed and enable Git LFS in those repos:

   ```sh
   git lfs install
   ```

### Notes

- `services.forgejo.dump.enable = true` writes periodic dump archives to
  `/bulk/forgejo-backups`.
- A later refinement can move the web UI behind Teleport application access
  and add declarative admin bootstrap from a secret-backed password file.

**In config:**

- `hosts/skaia/forgejo.nix` — Forgejo, PostgreSQL, ZFS-backed mounts
- `hosts/skaia/nginx.nix` — LAN reverse proxy for `forgejo.home.arpa`
- `hosts/skaia/unbound.nix` — DNS record for `forgejo.home.arpa`

---

## F5-TTS image on `skaia`

**Context:** `docker-tts` runs the local image `f5-tts:latest`. Nix
starts that container. It does not build the image, and the tag is
not published. A new Docker dataset needs the image before the unit
can start. The Dockerfile pins F5-TTS v1.2.0.

**Step-by-step:**

1. Build and tag the image from this checkout:

   ```sh
   docker build -t f5-tts:latest assets/f5-tts
   ```

1. Apply the host config. Activation starts `tts-setup-voices` and
   `docker-tts`.

**In config:**

- `assets/f5-tts/Dockerfile` — image build
- `hosts/skaia/tts.nix` — container, default voice, nginx vhost

---

## Trivia drip-release file server on `skaia`

Not a from-scratch host step. The service and vhost are declarative;
event setup (htpasswd secret, TLS smoke test, round staging) is in
[Trivia setup](runbooks/trivia-setup.md).

---

## Harness Lab operator on `skaia`

The NixOS module installs `harness-lab-operator`. It does not copy
the lab checkout, create the bulk dataset, or download weights.
For `skaia` and `dedicated`, the wrapper builds every package
that checkout's flake exports and keeps a gc root under
`$LOCAL_HARNESS_ROOT/nix-roots`. That holds the b12966, b13171,
and b13494 backends the registry names, and the ladder image
decoder pinned for `view_image`. Activation does not start a
GPU session.

1. Clone `https://github.com/othercriteria/harness-lab` and check out
   revision `2576da9` or a later descendant. On this host the
   checkout is `/home/dlk/workspace/harness-lab`.
1. The wrapper exports `LOCAL_HARNESS_ROOT` from `bulkRoot` and
   `BIG_MODELS_ROOT` from `modelsRoot`. Revision `2576da9` honors
   those paths, as `52d4d35`, `80475d3`, and `a6c1e01` did. The
   original experiment directory, `/bulk/dlk/local-harness`, still
   requires mount source `slowdisk/bulk`. This host uses that
   directory.
1. The wrapper exports `LOCAL_HARNESS_HOST_PROFILE` from
   `hostProfile`. Revision `80475d3` refuses live GPU dispatch
   when that variable is unset, and `2576da9` still does. This
   host sets `skaia`. CPU preparation and replay still run
   without a profile. Selecting `dedicated` also requires
   Landlock TCP support at ABI 4 or later and seccomp. This
   host's kernel exposes Landlock ABI 7.
1. Put model weights in the host's `modelsRoot`. This host uses
   `/bulk/dlk/big-local-models`. With that original model store,
   profiles that historically placed weights under the experiment
   directory still find them there.
1. From the checkout, enter the dev shell and install the locked
   Python environment once:

   ```sh
   nix develop --command python scripts/lab.py setup
   ```

1. Keep that checkout and its `.venv` in place while registered
   packages refer to them.

A different host selects its own `custom.harnessLab.hostProfile`
and sets `checkout`, `bulkRoot`, and `modelsRoot` to its own
absolute paths. The wrapper passes those through. `skaia` and
`dedicated` also realize that checkout's flake packages.
An alternate experiment directory is accepted when its backing
mount can be verified.

## Hive system disk replacement

Not a from-scratch step. See
[Hive system disk replacement](runbooks/hive-disk-replacement.md) (NVMe swap
while keeping data disks and pier).

## Meteor disk replacement

Not a from-scratch step. See
[Meteor disk replacement](runbooks/meteor-disk-replacement.md) (same
hostname, new NVMe, cattle rebuild) and
[MinIO drive maintenance](runbooks/minio-drive-maintenance.md).
