# Meteor Disk Replacement

Replace a veil meteor NVMe and rebuild the same hostname. The
meteors are cattle: keep the name, reinstall, and rejoin. Do not
invent a new hostname unless a second chassis will stay powered
on.

This is distinct from
[Adding a new meteor node](../COLD-START.md#adding-a-new-meteor-node).
The hive procedure is different because hive keeps data disks and
an Urbit pier. See
[Hive system disk replacement](hive-disk-replacement.md).

LUKS protects root only. `/boot` is unencrypted vfat. Keep a
failed drive; do not sell or discard it on the assumption that
encryption covered the whole disk.

## Before the swap

1. Confirm the other three meteors are Ready and etcd is healthy.
   Four voters need three for quorum. After this node is removed,
   the remaining three need two.

   ```sh
   k3s kubectl get nodes
   k3s kubectl get --raw "/readyz?verbose"
   ```

1. Take an etcd snapshot on a healthy member:

   ```sh
   sudo k3s etcd-snapshot save --name pre-meteor-N-disk-$(date +%F)
   ```

1. Delete the Kubernetes Node. On this k3s, that also removes the
   etcd member and the node-password secret:

   ```sh
   k3s kubectl delete node meteor-N
   ```

1. Leave MinIO PVCs in place until the replacement node is Ready.
   The volumes are node-affine `local-path` claims. Deleting the
   node leaves those pods Pending instead of creating empty disks
   on another host.

## Reinstall

1. Replace the drive, install NixOS, unlock LUKS, and install the
   login SSH key in `~dlk/.ssh/authorized_keys`.

1. Restore the fleet user keys from another meteor. The rebuilt
   host starts with an empty `~dlk/.ssh` and `~dlk/.gnupg`. Copy
   as `dlk`, not with `sudo scp`:

   ```sh
   ssh meteor-1.home.arpa \
     'tar -C ~/.ssh -cf - id_ed25519 id_ed25519.pub \
       id_ed25519_github id_ed25519_github.pub' \
     | ssh meteor-N.home.arpa \
       'mkdir -p ~/.ssh && chmod 700 ~/.ssh && tar -C ~/.ssh -xf -'
   ssh meteor-1.home.arpa \
     'tar -C ~ -cf - --exclude=".gnupg/S.*" .gnupg' \
     | ssh meteor-N.home.arpa 'rm -rf ~/.gnupg && tar -C ~ -xf -'
   ```

   `id_ed25519` is the key GitHub currently accepts for
   `othercriteria`. Then confirm:

   ```sh
   ssh meteor-N.home.arpa 'ssh -T git@github.com'
   ssh meteor-N.home.arpa 'gpg --list-secret-keys'
   ```

   If `gpg --list-secret-keys` prints nothing, run
   `gpgconf --launch keyboxd` on the target and list again.
   `make reveal-secrets` still needs
   [GPG key setup](../COLD-START.md#gpg-key-setup-prerequisite-for-secrets)
   if the keyring copy is not used. Meteors should keep only
   `veil-k3s-token` and the host Teleport token on disk.

1. Follow [Adding a new meteor node](../COLD-START.md#adding-a-new-meteor-node):
   check out `~/workspace/nixos-config`, copy the new
   `hardware-configuration.nix` UUIDs, and keep the existing
   hostId.

1. `make apply-host HOST=meteor-N` while the installer hostname is
   still `nixos`. Confirm the hostname-mismatch override.

1. Reboot and unlock LUKS.

## After the node is Ready

1. If a stale `nixos` Node remains, do not delete it blindly. A
   join that happened before the reboot can leave the live
   `meteor-N` Node and the stale `nixos` Node sharing one etcd
   member name. Deleting `nixos` can then remove the live member.

   Check both Nodes:

   ```sh
   k3s kubectl get node nixos meteor-N -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.metadata.annotations.etcd\.k3s\.cattle\.io/node-name}{"\n"}{end}'
   ```

   If they share a member name, mark the stale Node as already
   removed from etcd, then delete only that Node object:

   ```sh
   k3s kubectl annotate node nixos \
     etcd.k3s.cattle.io/removed-node-name=<shared-member-name> \
     --overwrite
   k3s kubectl delete node nixos
   ```

1. If CoreDNS, local-path-provisioner, or metrics-server are stuck
   on the dead Node, force-delete those pods so they reschedule.

1. After the replacement node is Ready and the provisioner is
   running, replace the old MinIO drives and wait for heal as in
   [MinIO drive maintenance](minio-drive-maintenance.md).

1. Stage a fresh Teleport token as in
   [Teleport cluster bootstrap](../COLD-START.md#teleport-cluster-bootstrap).
   Copy it as `dlk`, not with `sudo scp`.

1. If the etcd member name still has the installer hostname,
   rename it only while this meteor holds at most one MinIO
   drive. Four voters need three for quorum, so the other three
   stay up. Snapshot first, then rejoin so k3s generates a
   `meteor-N-*` member name:

   ```sh
   # on a healthy member
   sudo k3s etcd-snapshot save --name pre-meteor-N-etcd-rename-$(date +%F)

   # on meteor-N; stop drains the node
   sudo systemctl stop k3s
   sudo rm -rf /var/lib/rancher/k3s/server/db

   # on a healthy member
   k3s kubectl delete node meteor-N

   # on meteor-N
   sudo systemctl start k3s
   ```

   Confirm the Node is Ready and the member name starts with
   `meteor-N-`. `minio` pods whose PVCs are affine to this host
   stay Pending until k3s is back.

   Check the new pod CIDR against live pod IPs as in
   [MinIO drive maintenance](minio-drive-maintenance.md).
   Recreate overlay pods whose addresses fall outside the new
   CIDR before trusting MinIO health.

1. If a MinIO drive landed on the wrong meteor, move it with
   [MinIO drive maintenance](minio-drive-maintenance.md).

## Extra disk space

A larger replacement disk does not automatically enlarge MinIO.
The pool is six equal `local-path` drives. Extra space on one
meteor stays unused local capacity unless a later change puts it
to work. Record that difference with a Teleport label, as
`hosts/meteor-2/default.nix` does with `disk=2tb`.
