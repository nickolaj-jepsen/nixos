# Shell for an agent launcher, just before its `exec`: moves the launcher into a scope of its
# own with a CPU quota of half the machine's threads. Without it every agent in a herdr pane
# shares one control group, CPU is split per thread, and one agent's test run starves the
# others' (load 76 on 16 cores, three repos' suites timing out together).
# The scopes sit in app-agents.slice, inside app.slice: the agents together weigh what herdr's
# one service did against Firefox and the other apps (responsiveness.nix), and they stay in
# oomd's kill pool (oomd.nix), which now takes one agent instead of every pane at once.
# Diagnose: systemd-cgtop user.slice; systemctl --user list-units 'agent-*'.
{
  pkgs,
  lib,
}: name:
lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
  # No user bus (a sandbox, a container): the agent starts where it is, unlimited.
  if [ -S "''${XDG_RUNTIME_DIR:-}/bus" ]; then
    # --all: a launcher started by another agent would otherwise halve its parent's share again.
    agent_cpus=$(($(${pkgs.coreutils}/bin/nproc --all) / 2))
    [ "$agent_cpus" -ge 2 ] || agent_cpus=2
    agent_dir=''${PWD##*/}
    agent_dir=''${agent_dir//[^A-Za-z0-9_]/_}
    agent_unit="agent-${name}-''${agent_dir:0:40}-$$.scope"
    # busctl, not `systemd-run --scope`: this adopts the running shell, so the launcher's own
    # `exec` (and its argv[0]) stays as it is and a failure here costs the agent nothing.
    if ${pkgs.systemd}/bin/busctl --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 \
      org.freedesktop.systemd1.Manager StartTransientUnit 'ssa(sv)a(sa(sv))' \
      "$agent_unit" fail 4 \
      PIDs au 1 "$$" \
      Slice s app-agents.slice \
      Description s "${name} in $PWD" \
      CPUQuotaPerSecUSec t "$((agent_cpus * 1000000))" \
      0 >/dev/null 2>&1; then
      # The move is a queued job: wait for it, or what the agent starts first stays behind.
      for _ in {1..100}; do
        [[ $(</proc/$$/cgroup) == *"/$agent_unit"* ]] && break
        ${pkgs.coreutils}/bin/sleep 0.01
      done
      # Rust, Go and coreutils size themselves from the quota; Node and Python count every core.
      # Only xdist's `-n auto` is told: VITEST_MAX_WORKERS and DRIVE_JOBS override what a repo
      # chose for itself, and would raise the counts sjusk and agents keep low on purpose.
      export PYTEST_XDIST_AUTO_NUM_WORKERS="''${PYTEST_XDIST_AUTO_NUM_WORKERS:-$agent_cpus}"
    fi
  fi
''
