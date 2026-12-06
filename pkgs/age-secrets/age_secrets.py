"""age-secrets: write, re-encrypt and inspect the files under secrets/.

Every secrets/**/*.age is an ordinary age file, encrypted to its readers:

  master/<name>   secrets/masters/<name>.pub        reads everything
  <host>/system   secrets/hosts/<host>/system.pub   root on a NixOS host
  <host>/user     secrets/hosts/<host>/user.pub     home-manager on any host

The flake says which hosts declare a file (`nix eval .#secretsPlan`), which is
who it should be encrypted to. secrets/manifest.json records who it is
encrypted to now, because an age file does not say. Where the two differ the
file is stale, and `rekey` re-encrypts it.

modules/base/secrets is the half that decrypts on a host. The interface to this
one is `just secret-*` and `just host-enrol`, run from the repository root.
"""

import argparse
import functools
import hashlib
import json
import os
import re
import secrets
import shlex
import string
import subprocess
import sys
import tempfile
from pathlib import Path

# age refuses to mix these with classic recipients, so one classic key anywhere
# would force every file back to classic encryption.
POST_QUANTUM = ("age1pq1", "age1tagpq1")

# What a `generate` template may hold; each occurrence gets its own value.
GENERATORS = {
    "{password}": lambda: "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(48)),
    # Six groups of five lowercase letters: 141 bits that survive being typed on a phone.
    "{passphrase}": lambda: "-".join("".join(secrets.choice(string.ascii_lowercase) for _ in range(5)) for _ in range(6)),
}

# Run on the host that owns the identity, the new key on stdin: $1 path, $2 owner or -.
# The key it replaces stays in the file as a second identity, so the host still
# decrypts what was encrypted before the rekey that follows.
PLACE = """
set -eu
dir=$(dirname "$1")
[ -d "$dir" ] || { mkdir -p "$dir" && chmod 755 "$dir"; }
umask 077
{ cat; if [ -e "$1" ]; then grep -m1 '^AGE-SECRET-KEY-' "$1" || true; fi; } >"$1.new"
if [ "$2" != - ]; then chown "$2" "$1.new"; fi
chmod 400 "$1.new"
mv -f "$1.new" "$1"
"""


class Fail(Exception):
    """Something the user can act on; printed without a traceback."""


def note(message):
    print(message, file=sys.stderr)


def fingerprint(recipient):
    # Same as `fingerprint` in modules/base/secrets/_lib.nix.
    return hashlib.sha256(recipient.encode()).hexdigest()[:16]


def fingerprints(recipients):
    """A file's manifest entry: who it is encrypted to, as {reader: fingerprint}."""
    return {reader: fingerprint(recipient) for reader, recipient in recipients.items()}


def read_recipient(path):
    """The recipient in a .pub file; `age-plugin-yubikey --list` puts comments around it."""
    for line in map(str.strip, path.read_text().splitlines()):
        if line and not line.startswith("#"):
            return line
    raise Fail(f"{path} holds no recipient")


def render(template):
    placeholders = "|".join(map(re.escape, GENERATORS))
    return re.sub(placeholders, lambda match: GENERATORS[match[0]](), template).encode()


def hosts_of(readers):
    hosts = sorted({reader.split("/")[0] for reader in readers} - {"master"})
    return ", ".join(hosts) if hosts else "the masters only"


class Repo:
    def __init__(self):
        self.dir = Path.cwd() / "secrets"
        if not self.dir.is_dir():
            raise Fail("run this from the repository root, as the just recipes do")
        self.manifest_path = self.dir / "manifest.json"
        self.manifest = json.loads(self.manifest_path.read_text()) if self.manifest_path.exists() else {}

    def rel(self, arg):
        """A path given on the command line, as the manifest names it: relative to secrets/."""
        path = Path(arg).resolve()
        if path.suffix != ".age" or not path.is_relative_to(self.dir):
            raise Fail(f"{arg} is not a path to a .age file under secrets/")
        return str(path.relative_to(self.dir))

    @functools.cached_property
    def hosts(self):
        """{host: {"username": ..., "readers": {"system" | "user": {"identity": path, "secrets": [{"file", "generate"}]}}}}"""
        result = subprocess.run(
            ["nix", "--extra-experimental-features", "nix-command flakes", "eval", "--json", ".#secretsPlan"],
            stdout=subprocess.PIPE,
        )
        if result.returncode:
            raise Fail("could not evaluate .#secretsPlan (nix's error is above)")
        return json.loads(result.stdout)

    @functools.cached_property
    def declared(self):
        """{file: {"readers": {"<host>/<half>", ...}, "generate": template or None}} for every file a host declares."""
        found = {}
        for host, facts in self.hosts.items():
            for half, reader in facts["readers"].items():
                for secret in reader["secrets"]:
                    entry = found.setdefault(secret["file"], {"readers": set(), "generate": secret["generate"]})
                    entry["readers"].add(f"{host}/{half}")
                    if entry["generate"] != secret["generate"]:
                        raise Fail(f"secrets/{secret['file']} is declared with two different `generate` templates")
        return found

    def files(self):
        """Every file to look after: the declared ones, and whatever else is under secrets/ (masters only)."""
        # One sealed with a passphrase was made by hand and is nobody's but its maker's.
        on_disk = {str(p.relative_to(self.dir)) for p in self.dir.rglob("*.age") if b"\n-> scrypt " not in p.read_bytes()[:64]}
        return sorted(on_disk | set(self.declared))

    def unenrolled(self):
        """Readers that declare something but have no key yet; they are left out until `enrol`."""
        readers = {reader for entry in self.declared.values() for reader in entry["readers"]}
        return sorted(reader for reader in readers if not (self.dir / "hosts" / f"{reader}.pub").exists())

    def recipients(self, rel):
        """{reader: recipient} the file should be encrypted to: every master, and each enrolled host that declares it."""
        found = {f"master/{p.stem}": read_recipient(p) for p in sorted((self.dir / "masters").glob("*.pub"))}
        if not found:
            raise Fail(
                "no master recipients: put a post-quantum recipient in secrets/masters/<name>.pub "
                "(age-plugin-yubikey --list, age-keygen -y) and a YubiKey's identity stub next to it as <name>.identity"
            )
        for reader in sorted(self.declared.get(rel, {}).get("readers", ())):
            pub = self.dir / "hosts" / f"{reader}.pub"
            if pub.exists():
                found[reader] = read_recipient(pub)
        return found

    def state(self, rel):
        if not (self.dir / rel).exists():
            return "missing"
        return "ok" if self.manifest.get(rel) == fingerprints(self.recipients(rel)) else "stale"

    def states(self):
        return {rel: self.state(rel) for rel in self.files()}

    def decrypt(self, rel):
        """The plaintext, read with a master: the stubs in secrets/masters/, or whatever AGE_SECRETS_IDENTITY names."""
        override = os.environ.get("AGE_SECRETS_IDENTITY")
        identities = override.split(os.pathsep) if override else sorted(map(str, (self.dir / "masters").glob("*.identity")))
        if not identities:
            raise Fail("nothing to decrypt with: no secrets/masters/*.identity, and AGE_SECRETS_IDENTITY is not set")
        args = ["age", "--decrypt", *(arg for identity in identities for arg in ("-i", identity)), str(self.dir / rel)]
        result = subprocess.run(args, stdout=subprocess.PIPE)
        if result.returncode:
            raise Fail(f"could not decrypt secrets/{rel}: is a master identity (the YubiKey) present?")
        return result.stdout

    def encrypt(self, rel, plaintext):
        recipients = self.recipients(rel)
        classic = [reader for reader, recipient in recipients.items() if not recipient.startswith(POST_QUANTUM)]
        if classic:
            raise Fail(f"not post-quantum, and age will not mix those with keys that are: {', '.join(classic)}. Replace them first.")
        path = self.dir / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(path.name + ".tmp")
        args = ["age", "--encrypt", "-o", str(tmp), *(arg for recipient in recipients.values() for arg in ("-r", recipient))]
        if subprocess.run(args, input=plaintext).returncode:
            tmp.unlink(missing_ok=True)
            raise Fail(f"could not encrypt secrets/{rel}")
        os.replace(tmp, path)
        self.manifest[rel] = fingerprints(recipients)
        note(f"secrets/{rel}: encrypted for {hosts_of(recipients)}")

    def save(self):
        """Write the manifest and stage it with the files it lists: the flake cannot see an untracked file."""
        self.manifest = {rel: entry for rel, entry in sorted(self.manifest.items()) if (self.dir / rel).exists()}
        self.manifest_path.write_text(json.dumps(self.manifest, indent=2, sort_keys=True) + "\n")
        subprocess.run(["git", "add", "--", "manifest.json", *self.manifest], cwd=self.dir, check=True)
        if unenrolled := self.unenrolled():
            note(f"Left out, not enrolled yet: {', '.join(unenrolled)}. `just host-enrol <host>`, then `just secret-rekey`.")


def cmd_write(repo, args):
    rel = repo.rel(args.file)
    if sys.stdin.isatty():
        raise Fail(f"expects the secret on stdin, e.g. printf 'KEY=value\\n' | just secret-write secrets/{rel}")
    if (repo.dir / rel).exists() and not args.force:
        raise Fail(f"secrets/{rel} exists and stdin would replace it: `just secret-edit` edits in place, force=1 overwrites")
    plaintext = sys.stdin.buffer.read()
    if not plaintext:
        raise Fail("stdin was empty; refusing to write an empty secret")
    repo.encrypt(rel, plaintext)
    repo.save()


def cmd_edit(repo, args):
    rel = repo.rel(args.file)
    before = repo.decrypt(rel) if (repo.dir / rel).exists() else b""
    editor = shlex.split(os.environ.get("VISUAL") or os.environ.get("EDITOR") or "vi")
    # The plaintext only ever touches a tmpfs.
    with tempfile.TemporaryDirectory(prefix="age-secrets-", dir=os.environ.get("XDG_RUNTIME_DIR")) as scratch:
        draft = Path(scratch) / Path(rel).name.removesuffix(".age")
        draft.write_bytes(before)
        subprocess.run([*editor, str(draft)], check=True)
        after = draft.read_bytes()
    if after == before:
        note(f"secrets/{rel} unchanged.")
    elif not after:
        raise Fail("refusing to write an empty secret")
    else:
        repo.encrypt(rel, after)
        repo.save()


def cmd_decrypt(repo, args):
    sys.stdout.buffer.write(repo.decrypt(repo.rel(args.file)))


def cmd_rotate(repo, args):
    rels = [repo.rel(file) for file in args.files]
    for rel in rels:
        if not repo.declared.get(rel, {}).get("generate"):
            raise Fail(
                f"secrets/{rel} declares no `generate` template, so only its issuer can mint a new value: "
                f"pipe that to `just secret-write secrets/{rel} force=1`"
            )
    for rel in rels:
        repo.encrypt(rel, render(repo.declared[rel]["generate"]))
    repo.save()


def cmd_rekey(repo, _args):
    states = repo.states()
    try:
        for rel, state in states.items():
            if state == "stale":
                repo.encrypt(rel, repo.decrypt(rel))
    finally:
        # A run that stops halfway keeps what it did; the next one picks up the rest.
        repo.save()
    if "stale" not in states.values():
        note("Nothing to rekey.")
    if "missing" in states.values():
        raise Fail("some declared secrets were never written: see `just secret-status`")


def cmd_status(repo, _args):
    states = repo.states()
    width = max(map(len, states), default=0)
    for rel, state in states.items():
        print(f"{state:<8} {rel:<{width}}  {hosts_of(repo.declared.get(rel, {}).get('readers', ()))}")
    if unenrolled := repo.unenrolled():
        print(f"\nnot enrolled: {', '.join(unenrolled)}")
    if set(states.values()) - {"ok"}:
        sys.exit(1)


def cmd_enrol(repo, args):
    if args.host not in repo.hosts:
        raise Fail(f"the flake has no host {args.host}")
    host = repo.hosts[args.host]
    pubs = repo.dir / "hosts" / args.host
    if any((pubs / f"{half}.pub").exists() for half in host["readers"]) and not (args.rotate or args.into):
        raise Fail(f"{args.host} is already enrolled; --rotate gives it new identities (the old ones keep decrypting until the rekey and switch that follow)")
    pubs.mkdir(parents=True, exist_ok=True)

    for half, reader in host["readers"].items():
        keygen = subprocess.run(["age-keygen", "-pq"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, text=True)
        identity = keygen.stdout
        recipient = next(line.split(": ", 1)[1] for line in identity.splitlines() if line.startswith("# public key: "))

        dest, owner = reader["identity"], "-"
        if args.into:
            # A staging tree for an installer, which copies it with these modes and root as owner.
            dest = str(Path(args.into) / dest.lstrip("/"))
        elif dest.startswith("/etc/"):
            owner = "root" if half == "system" else host["username"]
        command = ["sh", "-c", PLACE, "sh", dest, owner]
        if owner != "-":
            command = ["sudo", *command]
        if args.target:
            command = ["ssh", args.target, "--", shlex.join(command)]
        if subprocess.run(command, input=identity, text=True).returncode:
            raise Fail(f"could not place {dest}" + (f" on {args.target}" if args.target else ""))

        (pubs / f"{half}.pub").write_text(recipient + "\n")
        note(f"{args.host}/{half}: new identity at {dest}")

    subprocess.run(["git", "add", "--", str(pubs)], check=True)
    note("Next: `just secret-rekey`, then switch the host.")


COMMANDS = {
    "write": cmd_write,
    "edit": cmd_edit,
    "decrypt": cmd_decrypt,
    "rotate": cmd_rotate,
    "rekey": cmd_rekey,
    "status": cmd_status,
    "enrol": cmd_enrol,
}


def main():
    parser = argparse.ArgumentParser(prog="age-secrets", description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)

    write = commands.add_parser("write", help="replace a secret with stdin")
    write.add_argument("file")
    write.add_argument("--force", action="store_true", help="overwrite an existing secret")

    commands.add_parser("edit", help="edit a secret in $EDITOR").add_argument("file")
    commands.add_parser("decrypt", help="print a secret").add_argument("file")
    commands.add_parser("rotate", help="give secrets that declare `generate` a new value, or their first").add_argument("files", nargs="+")
    commands.add_parser("rekey", help="re-encrypt the files whose readers changed")
    commands.add_parser("status", help="every secret, the hosts that read it and its state; exits 1 unless all are ok")

    enrol = commands.add_parser("enrol", help="give a host fresh age identities")
    enrol.add_argument("host")
    enrol.add_argument("target", nargs="?", help="user@host to reach it over ssh; this machine when omitted")
    enrol.add_argument("--rotate", action="store_true", help="replace the identities of an enrolled host")
    enrol.add_argument("--into", metavar="DIR", help="write the identities into an installer's file tree instead")

    args = parser.parse_args()
    try:
        COMMANDS[args.command](Repo(), args)
    except Fail as error:
        sys.exit(f"age-secrets: {error}")
    except subprocess.CalledProcessError as error:
        sys.exit(f"age-secrets: {error.cmd[0]} failed ({error.returncode})")


if __name__ == "__main__":
    main()
