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
        GPU dispatch when this variable is unset.
      '';
    };

    bulkRoot = lib.mkOption {
      type = lib.types.str;
      description = ''
        Experiment, session, and job store. The wrapper exports this
        as LOCAL_HARNESS_ROOT. Revision 80475d3 honors that path,
        as a6c1e01 did. The original default,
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
        80475d3 reads weights and the lock from this path.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "harness-lab-operator" ''
        set -eu
        export LOCAL_HARNESS_HOST_PROFILE=${lib.escapeShellArg cfg.hostProfile}
        export LOCAL_HARNESS_ROOT=${lib.escapeShellArg cfg.bulkRoot}
        export BIG_MODELS_ROOT=${lib.escapeShellArg cfg.modelsRoot}
        export LOCAL_HARNESS_RUNS="$LOCAL_HARNESS_ROOT/runs"
        export UV_CACHE_DIR="$LOCAL_HARNESS_ROOT/cache/uv"
        cd ${lib.escapeShellArg cfg.checkout}
        if [ "$#" -eq 0 ]; then
          exec nix develop
        fi
        exec nix develop --command "$@"
      '')
    ];
  };
}
