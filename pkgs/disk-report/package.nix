# `disk-report`: what fills the disk, biggest first, each with the command that
# clears it. Read-only. nix, docker, uv, journalctl and sudo come from the caller's PATH.
{
  writeShellApplication,
  coreutils,
  findutils,
  gnused,
  jq,
  kondo,
  btrfs-progs,
  compsize,
}:
writeShellApplication {
  name = "disk-report";
  runtimeInputs = [coreutils findutils gnused jq kondo btrfs-progs compsize];
  # The clear commands are printed for a person, so their `~` stays literal.
  excludeShellChecks = ["SC2088"];
  text = builtins.readFile ./disk-report.sh;
}
