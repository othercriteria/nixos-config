# MinIO Drive Maintenance

Operate the veil MinIO pool when a drive is empty, misplaced, or
left behind after a node rebuild. Root rotation is a separate
procedure: [MinIO root password rotation](minio-root-rotation.md).
A same-hostname meteor rebuild is
[Meteor disk replacement](meteor-disk-replacement.md).

The pool is EC(4,2): six pods, one `local-path` drive each,
125 GiB. Any two drives may be offline. A third offline drive
loses the pool. Two drives on one meteor means that meteor's
loss consumes the full parity budget.

Current placement after the 2026-12-22 `meteor-2` rebuild:

- `meteor-1`: `minio-0`, `minio-3`
- `meteor-2`: `minio-1`, `minio-5`
- `meteor-3`: `minio-2`, `minio-4`
- `meteor-4`: none

## Check pool health

Run these from a Ready meteor. The Bitnami image already has
`mc` and `curl`. Do not start `mc admin heal -r`: that walks
every object and is not needed to watch a drive rebuild.

```sh
k3s kubectl -n object-store get pods -o wide
k3s kubectl -n object-store exec object-store-minio-0 -- sh -c '
  MC=/opt/bitnami/minio-client/bin/mc
  USER=$(cat /opt/bitnami/minio/secrets/root-user)
  PASS=$(cat /opt/bitnami/minio/secrets/root-password)
  $MC alias set local http://127.0.0.1:9000 "$USER" "$PASS" >/dev/null
  $MC admin info local
  $MC admin heal local
'
```

Healthy output shows `6 drives online, 0 drives offline` and
either no active heal or a heal with `Objects Failed: 0`.
A restarted pod can stay `1/1 Running` while MinIO still reports
that node as initializing. Trust `mc admin info`, not only
Kubernetes Ready.

## Heal a replaced drive

After a meteor rebuild, leave the old MinIO PVCs until the node
is Ready. Then delete those claims so the StatefulSet recreates
empty drives on the new node. Heal fills them from the remaining
drives.

1. Confirm the other drives are online and no heal is already
   rebuilding a different disk.

1. Delete the old pods, then the old PVCs. `pvc-protection` keeps
   a claim Terminating while its pod still exists.

1. Wait until the new PVCs are Bound on the replacement node and
   `mc admin info` shows six drives online.

1. Watch `mc admin heal local` until it reports no active heal.
   Background heal of this pool takes hours: millions of small
   objects, not just the used GiB.

## Move a drive to another meteor

Use this when a replacement node was not Ready in time and
`local-path` placed the new claim on a different host.

1. Confirm six drives online and heal idle. Do not move a drive
   while another drive is still rebuilding.

1. Confirm the destination is Ready and will hold at most two
   MinIO drives after the move.

1. Cordon every other node so the replacement claim can schedule
   only on the destination.

1. Delete the MinIO pod, then its PVC. Wait for the new PVC to
   Bind on the destination:

   ```sh
   k3s kubectl cordon meteor-A meteor-B meteor-C
   k3s kubectl -n object-store delete pod object-store-minio-N
   k3s kubectl -n object-store delete pvc data-object-store-minio-N
   k3s kubectl -n object-store get pvc,pod -o wide
   ```

1. Uncordon immediately. `local-path` reclaim helper pods must
   schedule on the old node. A cordoned source leaves the old PV
   Released and the helper Pending until the 120s helper timeout.

   ```sh
   k3s kubectl uncordon meteor-A meteor-B meteor-C
   ```

1. Watch heal as above. The pool stays writable with one drive
   rebuilding.

## Reclaim a leftover local-path volume

`local-path` teardown is `rm -rf` in a helper pod. The
provisioner kills that helper after 120 seconds. A MinIO drive
with hundreds of thousands of objects does not finish in one
pass. Each retry deletes more of the tree, then times out again.
The retry budget is 15 failures.

Watch the Released PV, the helper pod, and disk use on the old
node:

```sh
k3s kubectl get pv
k3s kubectl -n kube-system get pods | grep helper-pod-delete
k3s kubectl -n kube-system logs deploy/local-path-provisioner --tail=20
```

If disk use on the old node stops falling and the helper is gone,
finish the delete as root, then wait for the next provisioner
retry to remove the PV:

```sh
# on the node named in the PV local.path / selected-node annotation
sudo rm -rf /var/lib/rancher/k3s/storage/pvc-<uid>_object-store_data-object-store-minio-N
```

Do not remove a Bound volume path. Confirm the PV is Released
and the claim name now points at a different PV.

## After a node rejoin

A recreated Node can receive a new pod CIDR while kubelet
readopts old pods on the previous CIDR. Other nodes then cannot
reach those pods, and MinIO reports the drive initializing even
though the container is Running. Compare the Node CIDR with pod
IPs and recreate overlay pods whose addresses fall outside it:

```sh
k3s kubectl get node meteor-N -o jsonpath='{.spec.podCIDR}{"\n"}'
k3s kubectl get pods -A -o wide --field-selector spec.nodeName=meteor-N
```

Host-network pods keep the node address and do not need this
recycle.
