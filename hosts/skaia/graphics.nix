{
  config,
  lib,
  pkgs,
  ...
}:

let
  nctk = config.hardware.nvidia-container-toolkit;
  # Same generator the NixOS module would run. Kept as the normal path so
  # a driver bump still picks up nixpkgs' mounts and flags.
  stock =
    pkgs.callPackage
      "${pkgs.path}/nixos/modules/services/hardware/nvidia-container-toolkit/cdi-generate.nix"
      {
        inherit (nctk)
          csv-files
          device-name-strategy
          discovery-mode
          mounts
          disable-hooks
          enable-hooks
          extraArgs
          ;
        nvidia-container-toolkit = nctk.package;
        nvidia-driver = config.hardware.nvidia.package;
      };

  # A switch installs the new NVIDIA userspace immediately, but the kernel
  # module stays at the booted version until reboot. The stock generator
  # then fails NVML with "Driver/library version mismatch", and stopping
  # the unit deletes /run/cdi, so Kokoro and F5-TTS fail the activation
  # and nh refuses to install the generation.
  #
  # RuntimeDirectoryPreserve=restart keeps an existing spec across that
  # restart. If generation fails with the mismatch, put the spec back and
  # succeed. If the spec was already deleted, generate one against the
  # loaded module's userspace so GPU containers keep working until reboot.
  # The next boot runs the stock generator against the new module.
  cdiGenerator = pkgs.writeShellScript "nvidia-cdi-generator-loaded-driver" ''
    set -eu
    spec="''${RUNTIME_DIRECTORY}/nvidia-container-toolkit.json"
    saved=$(mktemp)
    log=$(mktemp)
    trap 'rm -f "$saved" "$log"' EXIT
    if [ -s "$spec" ]; then
      cp -a "$spec" "$saved"
    fi

    set +e
    ${lib.getExe stock} >"$log" 2>&1
    status=$?
    set -e
    cat "$log" >&2
    if [ "$status" -eq 0 ]; then
      exit 0
    fi
    if ! grep -q "Driver/library version mismatch" "$log"; then
      exit "$status"
    fi

    if [ -s "$saved" ]; then
      cp -a "$saved" "$spec"
      echo "NVIDIA userspace does not match the loaded kernel module; keeping the existing CDI spec until reboot." >&2
      exit 0
    fi

    loaded=$(sed -n 's/.*Kernel Module  *\([0-9][0-9.]*\).*/\1/p' /proc/driver/nvidia/version | head -n 1)
    libdir=
    shopt -s nullglob
    for candidate in /nix/store/*-nvidia-x11-"$loaded"/lib; do
      if [ -e "$candidate/libnvidia-ml.so.1" ]; then
        libdir=$candidate
        break
      fi
    done
    if [ -z "$libdir" ]; then
      echo "No CDI spec to keep, and no userspace for the loaded NVIDIA module ($loaded)." >&2
      exit "$status"
    fi

    echo "Generating a CDI spec for the loaded NVIDIA module $loaded ($libdir)." >&2
    ${lib.getExe' nctk.package "nvidia-ctk"} cdi generate \
      --format json \
      --discovery-mode ${lib.escapeShellArg nctk.discovery-mode} \
      --device-name-strategy ${lib.escapeShellArg nctk.device-name-strategy} \
      ${
        lib.concatMapStringsSep " \\\n      " (
          hook: "--disable-hook ${lib.escapeShellArg hook}"
        ) nctk.disable-hooks
      } \
      ${
        lib.concatMapStringsSep " \\\n      " (
          hook: "--enable-hook ${lib.escapeShellArg hook}"
        ) nctk.enable-hooks
      } \
      --ldconfig-path ${lib.escapeShellArg (lib.getExe' pkgs.glibc "ldconfig")} \
      --library-search-path "$libdir" \
      --nvidia-cdi-hook-path ${lib.escapeShellArg "${lib.getOutput "tools" nctk.package}/bin/nvidia-cdi-hook"} \
      ${lib.escapeShellArgs nctk.extraArgs} \
      >"$spec"
  '';
in
{
  hardware = {
    # Enable NVIDIA container toolkit for Docker GPU access
    # This generates CDI specs at boot, allowing --gpus flag to work
    nvidia-container-toolkit.enable = true;

    graphics = {
      enable = true;
      enable32Bit = true;
      extraPackages = with pkgs; [
        nvidia-vaapi-driver
        libva-vdpau-driver
        libvdpau
      ];
    };
    nvidia = {
      powerManagement = {
        enable = false;
        finegrained = false;
      };

      modesetting.enable = true;

      # nvidiaPersistenced = true;

      forceFullCompositionPipeline = true;

      open = false;

      # Exposed via `nvidia-settings`.
      nvidiaSettings = true;

      package = config.boot.kernelPackages.nvidiaPackages.latest;
    };
  };

  systemd.services.nvidia-container-toolkit-cdi-generator.serviceConfig = {
    RuntimeDirectoryPreserve = "restart";
    ExecStart = lib.mkForce cdiGenerator;
  };

  # switch-to-configuration restarts Kokoro in parallel with the
  # generator. Wait until the spec exists.
  systemd.services.docker-kokoro = {
    after = [ "nvidia-container-toolkit-cdi-generator.service" ];
    wants = [ "nvidia-container-toolkit-cdi-generator.service" ];
  };
}
