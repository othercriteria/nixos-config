{ lib, pkgs, ... }:

let
  # hwmon indexes move when another sensor probes first. The NCT6798
  # platform path and name stay put. HWMON is replaced at start.
  fancontrolConfig = pkgs.writeText "fancontrol.conf" ''
    # Curves from the original pwmconfig run. The hwmon index is filled in
    # by fancontrol's preStart from the NCT6798 platform device.
    INTERVAL=10
    DEVPATH=HWMON=devices/platform/nct6775.656
    DEVNAME=HWMON=nct6798
    FCTEMPS=HWMON/pwm7=HWMON/temp2_input HWMON/pwm5=HWMON/temp2_input HWMON/pwm3=HWMON/temp2_input HWMON/pwm2=HWMON/temp2_input
    FCFANS=HWMON/pwm7=HWMON/fan7_input HWMON/pwm5=HWMON/fan5_input HWMON/pwm3=HWMON/fan3_input HWMON/pwm2=HWMON/fan2_input
    MINTEMP=HWMON/pwm7=30 HWMON/pwm5=35 HWMON/pwm3=30 HWMON/pwm2=40
    MAXTEMP=HWMON/pwm7=50 HWMON/pwm5=65 HWMON/pwm3=60 HWMON/pwm2=70
    MINSTART=HWMON/pwm7=135 HWMON/pwm5=135 HWMON/pwm3=135 HWMON/pwm2=120
    MINSTOP=HWMON/pwm7=40 HWMON/pwm5=40 HWMON/pwm3=40 HWMON/pwm2=40
  '';
in
{
  boot.kernelModules = [
    "nct6775"
    "jc42"
    "lm75"
  ];

  environment.systemPackages = with pkgs; [
    # May need to run `sudo sensors-detect` to configure sensors
    # May need to run `sudo pwmconfig` to configure fan control
    lm_sensors
  ];

  # skaia, on the NCT6798 at devices/platform/nct6775.656:
  #   temp2_input is the CPU temperature
  #   fans under PWM control:
  #     fan2_input (rear)
  #     fan3_input (???)
  #     fan5_input (bottom)
  #     fan7_input (???)
  # The hwmon class index is not stable across boots. preStart finds it.

  hardware.fancontrol = {
    enable = true;
    # Satisfies the module option. The service below writes the live file.
    config = "INTERVAL=10";
  };

  systemd.services.fancontrol = {
    serviceConfig = {
      RuntimeDirectory = "fancontrol";
      ExecStart = lib.mkForce "${lib.getExe' pkgs.lm_sensors "fancontrol"} /run/fancontrol/fancontrol.conf";
    };
    preStart = ''
      hwmon=
      for d in /sys/class/hwmon/hwmon*; do
        name=$(cat "$d/name" 2>/dev/null || true)
        path=$(readlink -f "$d/device" 2>/dev/null | sed 's|^/sys/||' || true)
        if [ "$name" = nct6798 ] && [ "$path" = devices/platform/nct6775.656 ]; then
          hwmon=$(basename "$d")
          break
        fi
      done
      if [ -z "$hwmon" ]; then
        echo "nct6798 at devices/platform/nct6775.656 not found" >&2
        exit 1
      fi
      sed "s/HWMON/$hwmon/g" ${fancontrolConfig} > /run/fancontrol/fancontrol.conf
    '';
  };
}

# COLD START: This host may require manual firmware/module setup and sensor/fan configuration. See docs/COLD-START.md for details.
