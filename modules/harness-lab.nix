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

    bulkRoot = lib.mkOption {
      type = lib.types.str;
      description = ''
        Experiment, session, and job store. The wrapper exports this
        as LOCAL_HARNESS_ROOT. The lab release that introduced the
        operator preflight still accepts only a directory beneath
        /bulk/dlk on the slowdisk/bulk mount. Later lab revisions can
        honor other roots through this same option.
      '';
    };

    modelsRoot = lib.mkOption {
      type = lib.types.str;
      description = ''
        Directory containing local model weights. The wrapper exports
        this as BIG_MODELS_ROOT.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "harness-lab-operator" ''
        set -eu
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
