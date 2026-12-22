# Veil Cluster: Plan and Progress

This document tracks rollout of the headless Kubernetes cluster "veil"
(`meteor-1..4`) and minimal refactors. Focus is on outstanding work and
validation.

## Status

- k3s HA control plane across `meteor-1..4` is healthy (4-member etcd)
- FluxCD bootstrapped in `flux-system`, reconciling from `gitops-veil` repo
- Core services installed via Flux:
  - MetalLB (L2, pool 192.168.0.220–239)
  - ingress-nginx (LoadBalancer)
  - kube-prometheus-stack (Prometheus, Alertmanager, Grafana)
- API readyz and etcd health verified
- MetalLB LoadBalancer assignment validated (`lb-test` at 192.168.0.222)
- LAN DNS moved to `skaia` (Unbound). DHCP updated to point clients at
  `192.168.0.160`. Zones served:
  - `veil.home.arpa` (cluster services): `ingress`, `grafana`, `prometheus`,
    `alertmanager`, `s3`, `s3-console`, `argocd`
  - `home.arpa` (LAN hosts): `skaia`, `meteor-1..4`, `hive`
- DNS filtering enabled on `skaia` via Unbound RPZ (StevenBlack list)
- `skaia` remains on NetworkManager (no migration to systemd-networkd)
- Observability validated: Grafana reachable via `grafana.veil.home.arpa`
- Monitoring: Ingress hosts configured; default rules enabled. etcd metrics are
  scraped from control-plane nodes and the etcd dashboard is available and
  populated. kube-proxy, controller-manager, and scheduler metrics are scraped
  from nodes; corresponding alerts are clear.
- GPU support (`meteor-4`): RTX 3080 Ti via OCuLink, NVIDIA driver managed by
  NixOS, nvidia-container-toolkit for k3s containerd runtime. Device plugin
  exposes `nvidia.com/gpu`, DCGM exporter provides Prometheus metrics.
- `meteor-2` system disk replaced 2026-12-22 with a Samsung 990 PRO 2TB.
  The other meteors remain 1TB Kingston NVMe. Root on `meteor-2` now
  has about 1.6 TiB free. That spare capacity is unused for now.
  Teleport label: `disk=2tb`.
- cert-manager with home CA (`home-ca` ClusterIssuer) for automatic TLS
- ArgoCD at `argocd.veil.home.arpa` (TLS via cert-manager)
- GitOps via private `gitops-veil` repo (Flux reconciles automatically)

## Outstanding work

- Configure Alertmanager receivers/routes once rules are settled
- Observability robustness:
  - Enable PVC persistence for Prometheus, Grafana, and Alertmanager (initially
    with `local-path`), and consider a networked or replicated StorageClass
    (Longhorn, Rook-Ceph, OpenEBS) for node independence
  - Configure Prometheus retention and `walCompression: true`
  - Optionally add remote_write to a durable backend (Thanos/Mimir/VictoriaMetrics)
    and/or Thanos sidecar + Thanos Query for HA reads and long-term storage
  - Add PDBs and anti-affinity/topology spread where applicable
- Runbooks (backups)

## Distributed MinIO

- Configuration: EC(4,2) with 6 pods × 1 drive × 125 GiB = 750 GiB raw → ~500
  GiB usable
- Failure tolerance: any 2 drives in the erasure set
- StorageClass: `local-path` per-node PVCs
- Drive placement after the 2026-12-22 `meteor-2` rebuild:
  `minio-0` and `minio-3` on `meteor-1`, `minio-1` and `minio-5`
  on `meteor-2`, `minio-2` and `minio-4` on `meteor-3`.
  `meteor-4` currently holds no MinIO drive. Losing `meteor-2`
  takes two drives, the full EC(4,2) parity budget. The extra
  space on `meteor-2` is not in the MinIO pool: the six 125 GiB
  drives stay the same size.
- Drive heal, move, and `local-path` reclaim:
  [MinIO drive maintenance](runbooks/minio-drive-maintenance.md)
- AuthN/Z: root credentials via Secret `minio-root` in `object-store` namespace
- Exposure: Ingress-NGINX at `s3.veil.home.arpa`, `s3-console.veil.home.arpa`

References:

- Cold start steps: `docs/COLD-START.md`
- Network/DNS details: `docs/residence-1/ADDRESSING.md`
- GitOps manifests: `gitops-veil/` submodule (private repo)
- Public snapshot: `flux-snapshot/veil/public/` (illustrative, not authoritative)

## Post-setup (later)

- [ ] Runbooks (backups)
  - On-demand etcd snapshot:

    ```bash
    sudo k3s etcd-snapshot save --name on-demand-$(date +%F)
    ```

## Open items

- (none)
