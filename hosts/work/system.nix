{
  nixos = {
    # cross-builds the Raspberry Pi kiosk SD image (~/dev/kiosk)
    boot.binfmt.emulatedSystems = ["aarch64-linux"];

    services.pipewire.wireplumber.extraConfig.bluetoothEnhancements = {
      "monitor.bluez.properties" = {
        "bluez5.enable-sbc-xq" = true;
        "bluez5.enable-msbc" = true;
        "bluez5.enable-hw-volume" = true;
      };
    };
  };
}
