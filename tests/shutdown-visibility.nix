# NixOS integration test for shutdown visibility
#
# This test uses the SAME module as production, validating that:
# - custom.shutdownVisibility can be enabled
# - log-shutdown-reason-reboot.service writes its log line on start
#
# Run with: nix flake check
# Or directly: nix build .#checks.x86_64-linux.shutdown-visibility

{ pkgs, ... }:

pkgs.testers.nixosTest {
  name = "shutdown-visibility";

  nodes.monitor =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      # Use the SAME module as production hosts
      imports = [
        ../modules/shutdown-visibility.nix
      ];

      # Enable shutdown visibility via shared module
      custom.shutdownVisibility.enable = true;

      # VM tuning for faster tests
      virtualisation = {
        memorySize = 1024;
        cores = 2;
      };
    };

  testScript = ''
    monitor.start()

    with subtest("log-shutdown-reason-reboot.service writes the log line"):
        monitor.succeed("systemctl start log-shutdown-reason-reboot.service")
        monitor.succeed(
            "grep -q 'Shutdown initiated (target: reboot)' /var/log/shutdown-reasons.log"
        )

    monitor.log("Shutdown visibility integration test passed!")
  '';
}
