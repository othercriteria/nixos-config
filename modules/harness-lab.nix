{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.harnessLab;
in
{
  options.custom.harnessLab = {
    enable = lib.mkEnableOption "Harness Lab operator wrapper";

    # A string, not a Nix path: evaluation must not copy the checkout
    # into the store. The wrapper enters this directory and runs its flake.
    checkout = lib.mkOption {
      type = lib.types.str;
      description = ''
        Filesystem path of a harness-lab git checkout.
      '';
    };

    hostProfile = lib.mkOption {
      type = lib.types.enum [
        "cpu"
        "dedicated"
        "skaia"
      ];
      description = ''
        Harness Lab operator policy exported as
        LOCAL_HARNESS_HOST_PROFILE. Revision 80475d3 refuses live
        GPU dispatch when this variable is unset. Revision 52d4d35
        keeps the same three profiles. Selecting dedicated also
        requires Landlock TCP support at ABI 4 or later and seccomp.
      '';
    };

    bulkRoot = lib.mkOption {
      type = lib.types.str;
      description = ''
        Experiment, session, and job store. The wrapper exports this
        as LOCAL_HARNESS_ROOT. Revision 52d4d35 honors that path,
        as 80475d3 and a6c1e01 did. The original default,
        /bulk/dlk/local-harness, still requires the slowdisk/bulk
        mount. Another absolute directory is accepted when its
        backing mount can be verified.
      '';
    };

    modelsRoot = lib.mkOption {
      type = lib.types.str;
      description = ''
        Directory containing local model weights and the GPU lock.
        The wrapper exports this as BIG_MODELS_ROOT. Revision
        52d4d35 reads weights and the lock from this path, as
        80475d3 did.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "harness-lab-operator" ''
        set -euo pipefail
        export LOCAL_HARNESS_HOST_PROFILE=${lib.escapeShellArg cfg.hostProfile}
        export LOCAL_HARNESS_ROOT=${lib.escapeShellArg cfg.bulkRoot}
        export BIG_MODELS_ROOT=${lib.escapeShellArg cfg.modelsRoot}
        export LOCAL_HARNESS_RUNS="$LOCAL_HARNESS_ROOT/runs"
        export UV_CACHE_DIR="$LOCAL_HARNESS_ROOT/cache/uv"
        cd ${lib.escapeShellArg cfg.checkout}

        # Registry entries name store paths from this checkout's flake.
        # Build each llama-server package and keep a gc root so those
        # paths survive garbage collection. CPU operation does not
        # need them. The source stamp skips a repeat when flake.nix,
        # flake.lock, and nix/ are unchanged and every root still resolves.
        if [ "$LOCAL_HARNESS_HOST_PROFILE" != cpu ]; then
          roots="$LOCAL_HARNESS_ROOT/nix-roots"
          mkdir -p "$roots"
          current=$(
            find flake.nix flake.lock nix -type f -print0 \
              | sort -z \
              | xargs -0 sha256sum \
              | sha256sum \
              | cut -c1-64
          )
          stamp="$roots/source-stamp"
          ready=0
          if [ -f "$stamp" ] && [ "$(head -n 1 "$stamp")" = "$current" ]; then
            ready=1
            exec 3< "$stamp"
            read -r _ <&3
            while IFS= read -r name <&3; do
              if [ -n "$name" ] && [ ! -e "$roots/$name" ]; then
                ready=0
                break
              fi
            done
            exec 3<&-
          fi
          if [ "$ready" = 0 ]; then
            echo "harness-lab-operator: realizing llama-server packages" >&2
            names=$(nix eval --raw --apply 'pkgs:
              builtins.concatStringsSep " " (
                builtins.filter (name:
                  builtins.match ".*llama-server.*" name != null
                ) (builtins.attrNames pkgs)
              )' ".#packages.${pkgs.stdenv.hostPlatform.system}")
            for name in $names; do
              nix build ".#$name" --out-link "$roots/$name"
            done
            {
              printf '%s\n' "$current"
              for name in $names; do
                printf '%s\n' "$name"
              done
            } > "$stamp"
          fi
        fi

        if [ "$#" -eq 0 ]; then
          exec nix develop
        fi
        exec nix develop --command "$@"
      '')
    ];
  };
}
