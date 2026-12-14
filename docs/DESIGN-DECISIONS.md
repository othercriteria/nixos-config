# Design Decisions

This document records significant design choices in this NixOS configuration,
including the reasoning, trade-offs, and alternatives considered. Each decision
includes a rough timestamp to help identify when it might be due for
reconsideration.

Format inspired by [Architecture Decision Records (ADRs)](https://adr.github.io/).

---

## Using Nix Flakes

**Date:** Pre-2024 (inherited) | **Status:** Active | **Last reviewed:** Dec 2025

**Problem:** Need reproducible, composable NixOS configuration management.

**Decision:** Use flakes as the primary configuration mechanism (`flake.nix`).

**Why:** Flakes provide hermetic evaluation via `flake.lock`, standardized
structure, easy composition of external modules, and alignment with modern Nix
tooling (`nix develop`, `nix build`, `nix flake`). Most new NixOS projects
assume flakes.

**Trade-offs:**

- ✅ Reproducible builds across machines and time
- ✅ Clean dependency management
- ❌ Still technically "experimental" (though widely adopted)
- ❌ Learning curve; some older docs don't apply

**Alternatives:** Traditional `configuration.nix` (simpler but less
reproducible), Niv + channels (pre-flakes pinning, more manual).

**Risks:** Flakes API could change before stabilization (low risk given
adoption). Some tools/docs still assume non-flake setups.

**Local apply:** `make apply-host` rsyncs `SYNC_PATHS` to
`/etc/nixos` and switches that directory. `/etc/nixos` has no
`.git`, so Nix copies the files on disk, including ones git does
not track yet. `REV=<commit>` syncs that commit's tracked paths
instead and leaves the checkout on its current branch. Revealed
secrets still come from this workspace, and `private-assets` is
read from the submodule commit that revision records. Omitting
`REV` keeps the working-tree sync. `make build-host` and
`nix build .#...` evaluate this git checkout instead. Those
include edits to tracked files and leave untracked files out.

**Reconsider if:** Flakes are deprecated, or a better alternative emerges.

---

## Host NVIDIA Drivers for Kubernetes

**Date:** ~2025 | **Status:** Active | **Last reviewed:** Dec 2025

**Problem:** GPU workloads in Kubernetes typically use the NVIDIA GPU Operator,
which assumes FHS-compliant filesystem layout (`/usr/lib`, etc.) and manages
drivers independently. NixOS has non-standard paths and immutable configuration.

**Decision:** Use NixOS-managed NVIDIA drivers on the host with
`nvidia-container-toolkit` for containerd integration, rather than GPU Operator.

**Why:**

- GPU Operator assumes FHS paths that don't exist on NixOS
- Driver version controlled via NixOS config, not separate operator lifecycle
- Host drivers are tested with NixOS kernel; container drivers may mismatch
- No need for compatibility shims or workarounds

**Implementation:**

```nix
services.xserver.videoDrivers = [ "nvidia" ];
hardware.nvidia-container-toolkit.enable = true;
```

Kubernetes accesses GPUs via device plugin (`nvidia.com/gpu` resource).
A switch does not restart k3s, and the legacy runtime does not install
`nvidia-smi`. See [k8s GPU runtime check](runbooks/k8s-gpu-runtime.md).

**Trade-offs:**

- ✅ Works reliably on NixOS
- ✅ Declarative driver management
- ❌ Can't use GPU Operator's automatic updates
- ❌ Driver updates require host rebuild

**Alternatives:** GPU Operator with workarounds (extensive patching needed),
pre-built images with baked-in drivers (loses flexibility).

**Risks:** Must manually track NVIDIA driver updates. Most k8s GPU docs assume
GPU Operator.

**Reconsider if:** GPU Operator gains NixOS support, NVIDIA releases official
NixOS packaging, or multi-distro cluster standardization becomes important.

---

## CI on Push Only (No PR Triggers)

**Date:** Dec 2025 | **Status:** Active | **Last reviewed:** Dec 2026

**Problem:** GitHub Actions CI can trigger on `push` and `pull_request`. This
repo uses a self-hosted runner on `skaia` with KVM access for NixOS VM tests.
The repo is public.

**Decision:** Only trigger CI on `push` to `master`, not on
`pull_request`.

**Why:** GitHub
[explicitly warns](https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners/about-self-hosted-runners#self-hosted-runner-security)
that forks of public repos can run arbitrary code on self-hosted runners via
PRs. With `pull_request` enabled, anyone could fork the repo, modify the
workflow, open a PR, and execute arbitrary commands on `skaia`.

**Implementation:**

```yaml
# .github/workflows/ci.yml
on:
  push:
    branches: [master]
  # pull_request: deliberately omitted for security
```

**Trade-offs:**

- ✅ No arbitrary code execution from forks
- ✅ Simpler security model
- ❌ No automatic PR checks
- ❌ Must run tests manually before merging
- ❌ External contributors don't get CI feedback

**Alternatives:**

1. **Make repo private** — eliminates risk but loses portfolio value
1. **Require approval for fork PRs** — GitHub setting adds friction but allows
   PR checks after manual review
1. **GitHub-hosted for PRs, self-hosted for main** — complex, limited free tier,
   no KVM
1. **Isolated VM runner** — more infrastructure to manage

**Mitigations:** Run `make test` locally before merging. Pre-commit
hooks catch common issues. Branch protection does not require this
workflow, because a pull request never starts it. See
[Pull requests into master](#pull-requests-into-master). Consider
requiring approval for fork pull requests if outside contributions
increase.

**Risks:** Broken code could be pushed if local testing is skipped. External
contributors won't see CI results.

**Reconsider if:** Repo becomes private, GitHub adds better runner isolation,
external contributions increase, or CI moves to isolated environment.

---

## Per-host Secrets Allowlist (vs. encrypt-time recipients)

**Date:** May 2026 | **Status:** Active | **Last reviewed:** May 2026

**Problem:** `make sync-to-system` rsyncs the entire decrypted
`secrets/` directory from the workspace into `/etc/nixos/secrets/` on
the target host (modulo `*.secret`). Combined with the cold-start
practice of importing the operator's GPG key on each host, this
gives every host on-disk access to every plaintext secret in the
repo. The blast radius is wider than necessary for nodes like the
veil meteors that only need a small subset (k3s join token, per-host
Teleport token).

**Decision:** Enforce a per-host allowlist at NixOS activation time
(`modules/host-secrets-manifest.nix`). Each host declares the
relative paths under `/etc/nixos/secrets/` its services actually
reference; the activation script deletes anything else.

**Why activation-time, not encrypt-time:**

- The encrypted `.secret` files in the repo are encrypted to the
  operator's personal GPG key, not to per-host keys. Restricting
  *who can decrypt* would require restructuring the recipient model
  (e.g. SOPS with per-host age keys), which is a larger refactor
  with broader consequences.
- The actual runtime blast radius is what services on a host can
  read from disk. Pruning post-rsync addresses that directly,
  needs no recipient restructuring, and is opt-in per host.
- Plaintext briefly exists on disk between the rsync and the
  activation scrub. That window is acceptable in this threat model;
  closing it further would require either filtering at rsync time
  (more brittle, lives in the `Makefile` not in NixOS) or
  reorganising recipients.

**Trade-offs:**

- Defense against service-level compromise: a misconfigured or
  exploited service sees only its host's manifested subset
- Defense against fs-read on a meteor: only veil-relevant secrets,
  not skaia's signing keys or OAuth tokens
- Opt-in: hosts without a manifest behave as before (no change)
- Does NOT address the workspace-checkout-plus-GPG-key blast
  radius. A host that holds both the encrypted `.secret` files and
  the operator's GPG private key can still decrypt everything. That
  is a separate, larger refactor (e.g. deploy secrets from a single
  trusted host instead of decrypting on each host).

**Alternatives:**

- SOPS with per-host age recipients. Cleaner conceptually, but a
  larger lift, and would be more disruptive to the existing
  git-secret workflow that works well for skaia.
- Filter at rsync time via per-host include lists in the
  `Makefile`. Smaller change but moves policy out of NixOS into
  shell glue; easier to skip accidentally.
- Stop deploying with a workspace checkout on each host; push
  secrets out-of-band from a single trusted host. Right answer
  long-term, much bigger change.

**Risks:** A future contributor adds a service on a host without
updating its manifest and the activation script deletes the secret
it needs at next rebuild. Mitigation: the activation script logs
each pruned path to journald, and `nixos-rebuild switch` runs
activation immediately, so the breakage surfaces during the same
rebuild that introduced it.

**Reconsider if:** We migrate to SOPS (subsumes this), or we adopt a
deploy-from-trusted-host model (also subsumes this).

**In config:** `modules/host-secrets-manifest.nix`,
`hosts/server-common/default.nix` (import),
`hosts/meteor-{1,2,3,4}/default.nix` (current consumers).

---

## Post-Quantum Key Exchange

**Date:** Dec 2026 | **Status:** Active | **Last reviewed:** Dec 2026

**Problem:** skaia terminates SSH and HTTPS on the public internet. On
2 Dec 2026 the NSA told National Security System operators to
accelerate the move to CNSA 2.0. The same day, ONCD, NSA, and CISA
said recent frontier-model findings do not present an immediate,
widespread break of cryptography in use. The question is what, if
anything, to change here.

**Decision:** Change nothing in the NixOS config. Keep OpenSSH and
nginx on the upstream defaults, which already negotiate hybrid
post-quantum key exchange. Do not set `KexAlgorithms` or
`ssl_ecdh_curve`. Revisit Teleport's SSH proxy and the home CA when
the software can actually speak a hybrid or ML-DSA.

**Why:** Harvest-now, decrypt-later depends on the key exchange, not
on certificate or host-key signatures. AES and ChaCha20 are not the
algorithms this transition replaces. CNSA 2.0's next hard date
(1 Jan 2027) is a procurement rule for new National Security Systems,
not a defect notice for this network.

Checked on skaia, 2 Dec 2026, against the flake lock of 9 Nov 2026
(OpenSSH 10.6p1, OpenSSL 3.5.9):

- `ssh -G localhost` offers `mlkem768x25519-sha256` first, then
  `sntrup761x25519-sha512`. `diffie-hellman-group1-sha1` is still in
  `ssh -Q kex` and is not in the offer list. `ssh -Q kex | head` is
  the wrong check.
- `openssl s_client -connect valueof.info:443 -groups X25519MLKEM768`
  negotiated `X25519MLKEM768` and `TLS_AES_256_GCM_SHA384`.
- `nginx` is not on a login `PATH`. The handshake is the check that
  matters. Forcing the group proves the server accepts it. Preference
  comes from OpenSSL 3.5's default group list, which this config does
  not override.

**Gaps, left as gaps:**

- Teleport 18's SSH proxy (TCP 3023) uses Go's classical key-exchange
  list. Teleport rejects a `kex_algos` value that
  `golang.org/x/crypto/ssh` does not implement, and that list has no
  hybrid. The web UI on 443 is covered by nginx. Traffic that has to
  stay confidential against a later decryption should use OpenSSH on
  port 22 until Teleport ships a hybrid.
- `home-ca` is ECDSA P-256. It signs certificates. It does not encrypt
  sessions, so a future quantum computer does not unlock old traffic
  through it. cert-manager cannot yet issue a hybrid or ML-DSA root
  that clients will accept. The next rotation should check again
  before minting another five-year P-256. RSA-3072, mentioned by NSA
  as a stopgap where post-quantum is unavailable, would be a step
  backward from this CA.
- age (SOPS) and git-secret (GPG) have no stable hybrid recipient. Do
  not hand-roll one. Those ciphertexts are a harvest target only for
  someone who already has them.

**Do not:**

- Add OpenSSH `ssh-mldsa44-ed25519` host keys until every client is on
  OpenSSH 10.6. That changes authentication, not confidentiality of
  recorded sessions, and ML-DSA-44 is smaller than CNSA's ML-DSA-87.
- Deploy quantum key distribution. NSA does not accept it for this
  purpose.
- Pin an explicit curve or key-exchange list from an older hardening
  guide. That is how a default hybrid gets turned off.

**Trade-offs:**

- Public SSH and HTTPS get hybrid key exchange with no local policy
  to drift away from upstream.
- Teleport's raw SSH and tunnel listeners stay classically keyed
  until upstream grows a hybrid.
- The home CA remains forgeable by a future cryptographically
  relevant quantum computer. Recorded sessions do not depend on it.

**Reconsider if:** Teleport ships a hybrid SSH key exchange,
cert-manager can issue a hybrid or ML-DSA CA that our clients trust,
age grows a hybrid recipient, or a named practical break of X25519 or
ML-KEM-768 shows up.

**In config:** `hosts/common/default.nix` and
`hosts/server-common/default.nix` (`services.openssh`, no
`KexAlgorithms`), `hosts/skaia/nginx.nix` (no `ssl_ecdh_curve`),
`hosts/skaia/teleport.nix`, `docs/runbooks/home-ca-rotation.md`.

---

## Pull Requests Into Master

**Date:** Dec 2026 | **Status:** Active | **Last reviewed:** Dec 2026

**Problem:** `master` accepted both direct pushes and pull requests.
The acceptance checklist, worker-landing trailers, and CI-on-push
decision all assume a pull request. Nothing rejected a push straight
to `master`.

**Decision:** `master` changes only through a pull request merged
with a merge commit. Branch protection enforces that for everyone,
including the repository owner. Approving reviews are not required.
Status checks are not required. Squash and rebase merges are
disabled.

**Why:**

- One route keeps the checklist and the git history on the same
  path.
- A merge commit leaves worker landing trailers on the topic
  commit. A squash merge would drop them.
- CI cannot be a required check. The workflow does not run on
  `pull_request`, because this public repo's self-hosted runner
  would execute fork pull-request code on `skaia`. See
  [CI on Push Only](#ci-on-push-only-no-pr-triggers).
- One person has write access. A required approving review would
  mean that person could not merge their own pull request.

**Protection:**

- Rejects a direct push to `master`, including from an admin
- Rejects force-push and deletion of `master`
- Requires the commits to arrive through a pull request
- Does not require a review or a green check

**How to land a change:**

1. Branch from `master` and commit.
1. Open a pull request and fill in the template.
1. Run the local checks the change needs before merging.
   Pre-commit runs on the commit. `make build-host`, `make test`,
   and `make check-all` are the heavier ones. GitHub will not run
   them on the pull request.
1. Merge with a merge commit. GitHub then deletes the remote
   topic branch.
1. Delete the local topic branch. `make prune-branches` does
   that for every local branch already contained in
   `origin/master`.
1. CI runs on the push to `master` that the merge creates.

Merging does not switch a host. The template's acceptance list is
that switch.

**Bypass:** None while the rule is enabled. An admin can turn the
protection off, push, and turn it back on. That is for a `master`
that cannot be repaired through a pull request.

**Trade-offs:**

- ✅ Direct pushes cannot skip the pull request
- ✅ Topic commits keep their trailers
- ✅ A merged pull request deletes its remote branch
- ❌ No review gate, because there is no second maintainer
- ❌ A broken merge is caught by CI after it is already on `master`

**Alternatives:**

1. Require the CI Success check. Impossible until CI can run on a
   same-repo pull request without exposing the self-hosted runner
   to forks.
1. Require one approving review. Locks out the only maintainer.
1. Leave protection off and treat pull requests as a convention.
   That is the state this decision replaces.

**Risks:** Local checks get skipped and CI fails on `master` after
the merge. The fix is another pull request.

**Reconsider if:** A second maintainer joins, the repository becomes
private, CI moves off the `skaia` runner, or worker landings no
longer need their trailers preserved.

**In config:** branch protection on `master`, repository settings
`allow_squash_merge` and `allow_rebase_merge` off,
`delete_branch_on_merge` on, `make prune-branches`,
`.github/PULL_REQUEST_TEMPLATE.md`.

---

## Adding New Decisions

When documenting a new decision, include:

- **Date/Status:** When decided, current state
- **Problem:** What situation prompted this
- **Decision:** What we chose
- **Why:** Rationale
- **Trade-offs:** Benefits (✅) and costs (❌)
- **Alternatives:** What else was considered
- **Risks:** What could go wrong
- **Reconsider if:** Triggers for revisiting
