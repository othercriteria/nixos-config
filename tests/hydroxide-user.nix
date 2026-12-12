# NixOS integration test for the hydroxide service user/environment
#
# This test uses the SAME module as production, validating that:
# - hydroxide.service runs as a dynamic user with HOME and XDG_CONFIG_HOME
#   under /var/lib/hydroxide
# - the login auth.json is copied into that state dir, not bind-mounted
# - the unit does not set User = "dlk"
#
# Run with: nix flake check
# Or directly: nix build .#checks.x86_64-linux.hydroxide-user

{ pkgs, ... }:

pkgs.testers.nixosTest {
  name = "hydroxide-user";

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
        ../hosts/skaia/email-alerts.nix
      ];

      # Do not start Hydroxide at boot. The mail units require it, so
      # clear their wantedBy as well. The test only inspects the unit.
      systemd = {
        services = {
          hydroxide.wantedBy = lib.mkForce [ ];
          "boot-mail-alert".wantedBy = lib.mkForce [ ];
          "shutdown-mail-alert".wantedBy = lib.mkForce [ ];
          "weekly-mail-alert".wantedBy = lib.mkForce [ ];
        };
        timers."weekly-mail-alert".wantedBy = lib.mkForce [ ];
      };

      # VM tuning for faster tests
      virtualisation = {
        memorySize = 1024;
        cores = 2;
      };
    };

  testScript = ''
    monitor.start()

    with subtest("hydroxide.service has dynamic user and state dir env"):
        unit = monitor.succeed("systemctl cat hydroxide.service")
        assert "DynamicUser=true" in unit
        assert "HOME=/var/lib/hydroxide" in unit
        assert "XDG_CONFIG_HOME=/var/lib/hydroxide" in unit
        assert "BindReadOnlyPaths" not in unit
        assert "User=dlk" not in unit
        script = [
            line.split("=", 1)[1].removeprefix("+")
            for line in unit.splitlines()
            if line.startswith("ExecStartPre=+")
        ][0]
        body = monitor.succeed(f"cat {script}")
        assert "/home/dlk/.config/hydroxide/auth.json" in body
        assert "-nt" in body
        stop = [
            line.split("=", 1)[1].removeprefix("+")
            for line in unit.splitlines()
            if line.startswith("ExecStopPost=+")
        ][0]
        stop_body = monitor.succeed(f"cat {stop}")
        assert "-nt" in stop_body

    monitor.log("Hydroxide user integration test passed!")
  '';
}
