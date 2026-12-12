# Pull request

## Summary

What changed, and why.

## Acceptance

Host:

Revision:

- [ ] The branch includes every commit this apply must keep
- [ ] `make build-host HOST=<host>` succeeds for that revision
- [ ] `make apply-host HOST=<host> REV=<revision>` is the accepted
      switch. Run it from a terminal that can prompt for sudo
- [ ] The journal shows that switch finished
- [ ] `/etc/nixos` matches `<revision>` for the files this change
      touches
- [ ] The running nixpkgs revision is the one this change intends
- [ ] `systemctl is-system-running` reports `running`, and no new
      units failed

Record the system closure the switch activated:

```text
system:
```

`make build-host` evaluates the git checkout, so it omits untracked
files such as private fonts. Apply copies `private-assets/fonts`
into `/etc/nixos`. Read the switched system.

An unchanged generation is a successful switch when the edit does
not change the evaluated system. The journal and the synced file
hashes are the check.

GitHub CI runs on push to `master`. This checklist is the
acceptance for the pull request. `master` takes that push from a
merge commit only. A direct push is rejected, and squash and
rebase merges are disabled.

## Worker landing

Fill this in when a Worker wrote the change.

- [ ] `docs/harness-landings/` contains the landing receipt
- [ ] The landing commit has `Model-Author` and the six
      `Delegate-*` trailers
- [ ] `Delegate-Review` points at that receipt
- [ ] Receipt hashes are allowlisted in `.secrets.baseline`
- [ ] The pull request uses a merge commit, so the trailers stay
      on the topic commit
