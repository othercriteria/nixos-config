{ config, pkgs, ... }:

let
  inherit (config.networking) hostName;
  emailTo = "daniel.l.klein@pm.me";
  emailFrom = "daniel.l.klein@pm.me";

  # ntfy notification helper - instant push notifications
  # Uses basic auth from secrets file
  sendNtfyEvent =
    {
      event,
      priority ? "default",
      tags ? "computer",
    }:
    ''
          NTFY_PASS=$(cat /etc/nixos/secrets/ntfy-password)
          ${pkgs.curl}/bin/curl -s \
            -u "dlk:$NTFY_PASS" \
            -H "Title: ${hostName} ${event}" \
            -H "Priority: ${priority}" \
            -H "Tags: ${tags}" \
            -d "$(${pkgs.coreutils}/bin/date --iso-8601=seconds)

      zpool status:
      $(${pkgs.zfs}/bin/zpool status)" \
            http://127.0.0.1:8090/system-events || true
    '';

  # Email notification helper - audit trail
  sendEmailEvent = { event }: ''
    if ! printf "Subject: ${hostName} ${event} $(${pkgs.coreutils}/bin/date --iso-8601=seconds)\n\nzpool status:\n\n$(${pkgs.zfs}/bin/zpool status)" | ${pkgs.msmtp}/bin/msmtp -a default ${emailTo}; then
      echo "Warning: failed to send ${hostName} ${event} email alert" >&2
    fi
  '';

  # Hydroxide rewrites auth.json on login, including refreshed tokens.
  # The login copy is the bootstrap. The state-directory copy is the
  # writable cache. A newer login file wins on start, and the cache is
  # copied back only when it is newer, so a fresh auth is not clobbered.
  authSrc = "/home/dlk/.config/hydroxide/auth.json";
  authState = "/var/lib/hydroxide";
  authCache = "${authState}/hydroxide/auth.json";
  seedAuthCache = pkgs.writeShellScript "hydroxide-seed-auth" ''
    set -eu
    mkdir -p "$(dirname '${authCache}')"
    if [ ! -s '${authCache}' ] || [ '${authSrc}' -nt '${authCache}' ]; then
      rm -f '${authCache}'
      install -o "$(stat -c %u '${authState}/')" \
        -g "$(stat -c %g '${authState}/')" \
        -m 0600 '${authSrc}' '${authCache}'
    fi
  '';
  saveAuthCache = pkgs.writeShellScript "hydroxide-save-auth" ''
    set -eu
    if [ -s '${authCache}' ] && [ '${authCache}' -nt '${authSrc}' ]; then
      install -o dlk -g users -m 0600 '${authCache}' '${authSrc}'
    fi
  '';

  # Combined notification - ntfy for instant alert, email for records
  sendBothEvents =
    {
      event,
      priority ? "default",
      tags ? "computer",
    }:
    ''
      ${sendNtfyEvent { inherit event priority tags; }}
      ${sendEmailEvent { inherit event; }}
    '';
in
{
  programs.msmtp = {
    enable = true;
    accounts.default = {
      auth = "plain";
      host = "127.0.0.1";
      port = 1025;
      from = emailFrom;
      user = emailFrom;
      passwordeval = "cat /etc/nixos/secrets/dlk-protonmail-password";
      tls = false;
      tls_starttls = false;
    };
  };

  systemd.services = {
    hydroxide = {
      description = "Hydroxide";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        DynamicUser = true;
        StateDirectory = "hydroxide";
        Environment = [
          "HOME=/var/lib/hydroxide"
          "XDG_CONFIG_HOME=/var/lib/hydroxide"
        ];
        ExecStartPre = "+${seedAuthCache}";
        ExecStopPost = "+${saveAuthCache}";
        ExecStart = "${pkgs.hydroxide}/bin/hydroxide smtp";
        Restart = "always";
        RestartSec = "5";
      };
    };
    "boot-mail-alert" = {
      wantedBy = [ "multi-user.target" ];
      after = [
        "hydroxide.service"
        "ntfy-sh.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "hydroxide.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = sendBothEvents {
        event = "just booted";
        tags = "white_check_mark,computer";
      };
    };
    "shutdown-mail-alert" = {
      wantedBy = [ "multi-user.target" ];
      after = [
        "hydroxide.service"
        "ntfy-sh.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "hydroxide.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = "true";
      preStop = sendBothEvents {
        event = "is shutting down";
        priority = "high";
        tags = "warning,computer";
      };
    };
    "weekly-mail-alert" = {
      serviceConfig.Type = "oneshot";
      after = [
        "hydroxide.service"
        "ntfy-sh.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "hydroxide.service" ];
      script = sendBothEvents {
        event = "is still alive";
        tags = "heartbeat";
      };
    };
  };

  systemd.timers."weekly-mail-alert" = {
    wantedBy = [ "timers.target" ];
    partOf = [ "weekly-mail-alert.service" ];
    after = [ "hydroxide.service" ];
    requires = [ "hydroxide.service" ];
    timerConfig.OnCalendar = "weekly";
  };
}
