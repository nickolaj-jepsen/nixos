{
  shared = {
    fireproof.hostname = "laptop";
    fireproof.trusted = true;

    fireproof.desktop.enable = true;
    fireproof.dev.enable = true;
    fireproof.dev.clickhouse.enable = true;
    fireproof.work.enable = true;
    fireproof.hardware.laptop = true;
  };

  homeManager = {
    programs.ssh.settings."bastion.ao" = {
      ProxyJump = "homelab";
    };
  };
}
