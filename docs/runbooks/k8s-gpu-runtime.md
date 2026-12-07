# k8s GPU Runtime Check

How to tell whether a k3s node is running containers with the host NVIDIA
runtime from `modules/k3s-nvidia-runtime.nix`. `skaia` and `meteor-4`
import that module. The runtime class is `nvidia`.

## What a switch does not do

`make apply-host` installs the containerd template through the
generation's tmpfiles. It does not restart `k3s`. The server process
keeps the containerd it started with. Old `containerd-shim` processes
can keep existing pods running across a later restart too.

After `sudo systemctl restart k3s`, this log line means the version 3
template was the one containerd read:

```text
Using containerd config template at
/var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.tmpl
```

A pod that started before that line is not evidence for the new
template. The generation's tmpfiles entry for the same path is the
on-disk copy; the log line is the copy the running server used.

## What the legacy runtime puts in the container

`nvidia-container-runtime.legacy` bind-mounts the host driver libraries
and the `/dev/nvidia*` nodes. It does not put `nvidia-smi` on `PATH`. A
container whose command is `nvidia-smi` exits 127 even when the GPU is
attached.

The hook worked when the container has all of these:

- `/dev/nvidia0`, `/dev/nvidiactl`, and `/dev/nvidia-uvm`
- a `libnvidia-ml.so.*` mount under `/usr/lib/x86_64-linux-gnu`,
  visible in `/proc/mounts`
- `NVIDIA_VISIBLE_DEVICES` set when the pod reserved `nvidia.com/gpu`

`libnvidia-ml.so.1` can answer a device count and a name through NVML.
That is the check that the injected driver library works.

The GPU Operator `nvidia-cuda-validator` pod only prints a fixed
string. It does not open the GPU.

## Scheduling on skaia

`skaia` advertises one `nvidia.com/gpu`. `stiletto/stiletto-gpu` holds
it, and Argo CD restores that deployment. Delete that pod, or scale
that one deployment to zero, or the probe stays Pending with
`Insufficient nvidia.com/gpu`.

Leave the rest of the namespace alone. `stiletto-cpu` replicas belong
to an HPA.

Give the probe `runtimeClassName: nvidia` and
`resources.limits.nvidia.com/gpu: "1"`. An image already on the node is
enough. `localhost:5000/stiletto-runner` has Python, so it can call
NVML. The device-plugin image and the DCGM exporter image are also
present, and neither contains `nvidia-smi`.

Delete the probe when it finishes so `stiletto-gpu` can take the device
again.

## meteor-4

The same module is imported there. Repeat the restart check and the
device-node check on that node. Its GPU is not the one `stiletto`
holds.
