{
  shared = {
    fireproof.trusted = true;

    fireproof.desktop.enable = true;
    fireproof.dev.enable = true;
    fireproof.dev.clickhouse.enable = true;
    fireproof.work.enable = true;
    fireproof.work.sshRoute = "office";
    fireproof.hardware.nvidia.enable = true;
    fireproof.dev.llm = {
      enable = true;
      vramGiB = 12; # RTX 4070
    };
    fireproof.claude-code.work.enable = true;
    fireproof.claude-code.usage-report.enable = true;

    # Work-owned machine: `tailscale up` by hand rather than enrolling itself
    # into the personal tailnet on first boot.
    fireproof.tailscale.autoLogin = false;
  };

  homeManager = {lib, ...}: {
    programs.firefox.profiles.default.settings."browser.startup.homepage" =
      lib.mkForce "https://glance.nickolaj.com/work";

    programs.ssh.settings.homelab.ProxyJump = "bastion.ao";
  };
}
