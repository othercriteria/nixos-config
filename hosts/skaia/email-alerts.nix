{ config, pkgs, ... }:

let
  inherit (config.networking) hostName;
  emailTo = "daniel.l.klein@pm.me";
  emailFrom = "daniel.l.klein@pm.me";

  # Persistent (not /run, which is tmpfs) record of the boot for which the
  # "just booted" alert has already been sent. /proc/sys/kernel/random/boot_id
  # changes on every boot and stays constant within a boot, so it separates
  # a first start after a real boot from a restart caused by a configuration
  # switch. Created by boot-mail-alert's StateDirectory.
  bootIdFile = "/var/lib/email-alerts/boot-id";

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
        # TODO: fix the hack of having to use an ordinary user here
        # With the default user, it fails like:
        # 454 4.7.0 failed to get auth file path: neither $XDG_CONFIG_HOME nor $HOME are defined
        User = "dlk";
        ExecStart = "${pkgs.hydroxide}/bin/hydroxide smtp";
        Restart = "always";
        RestartSec = "5";
      };
    };
    "boot-mail-alert" = {
      # Boot vs. switch: this oneshot is restarted by a configuration
      # switch just as it is started on a real boot, so the start alone
      # cannot tell them apart. Compare the current boot_id with the one
      # recorded when the host last booted. The same id on a restart
      # means the host stayed up and only the configuration was switched.
      # A different stored id means a real boot. An absent stored id is
      # the first start of this unit: treat it as a boot while the
      # manager is still starting or the host has been up less than ten
      # minutes, and otherwise as the switch that first deployed this
      # unit. The switch notification is sent here, and only here, so a
      # switch produces exactly one alert and no spurious boot alert.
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
        StateDirectory = "email-alerts";
      };
      script = ''
        current_boot_id=$(${pkgs.coreutils}/bin/cat /proc/sys/kernel/random/boot_id)
        stored_boot_id=$(${pkgs.coreutils}/bin/cat ${bootIdFile} 2>/dev/null || true)
        if [ -n "$stored_boot_id" ] && [ "$stored_boot_id" = "$current_boot_id" ]; then
          ${sendBothEvents {
            event = "configuration switched";
            tags = "gear,computer";
          }}
        else
          event=boot
          if [ -z "$stored_boot_id" ]; then
            system_state=$(${pkgs.systemd}/bin/systemctl is-system-running 2>/dev/null || true)
            uptime_s=$(${pkgs.coreutils}/bin/cut -d. -f1 /proc/uptime)
            if [ "$system_state" != "starting" ] && [ "$system_state" != "initializing" ] && [ "$uptime_s" -ge 600 ]; then
              event=switch
            fi
          fi
          ${pkgs.coreutils}/bin/mkdir -p /var/lib/email-alerts
          printf %s "$current_boot_id" > ${bootIdFile}
          if [ "$event" = "switch" ]; then
            ${sendBothEvents {
              event = "configuration switched";
              tags = "gear,computer";
            }}
          else
            ${sendBothEvents {
              event = "just booted";
              tags = "white_check_mark,computer";
            }}
          fi
        fi
      '';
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
      # Shutdown vs. switch: preStop runs both on a real shutdown and when
      # a configuration switch restarts this RemainAfterExit unit, so
      # sending unconditionally reported every switch as a shutdown.
      # Only notify when systemd is actually shutting down: the manager
      # state is "shutting down"/"stopping", or shutdown.target is active
      # / has a pending start job. On a switch restart the state stays
      # "running" (or "degraded") and no shutdown.target job exists, so
      # preStop stays silent and the switch is reported by
      # boot-mail-alert instead. The checks are disjunctive so a shutdown
      # is still reported even if one signal lags the others.
      preStop = ''
        if ${pkgs.systemd}/bin/systemctl is-system-running 2>/dev/null | ${pkgs.gnugrep}/bin/grep -qxE 'shutting down|stopping' \
          || ${pkgs.systemd}/bin/systemctl is-active --quiet shutdown.target \
          || ${pkgs.systemd}/bin/systemctl list-jobs --no-legend 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q 'shutdown.target'; then
          ${sendBothEvents {
            event = "is shutting down";
            priority = "high";
            tags = "warning,computer";
          }}
        else
          echo "shutdown-mail-alert: stopping without a shutdown (switch/restart); no shutdown alert"
        fi
      '';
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
