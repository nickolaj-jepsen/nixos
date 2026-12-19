"""age-secrets: write, re-encrypt and inspect this repository's age files.

Every secret is an ordinary age file beside the module that declares it,
encrypted to its readers:

  master/<name>   reads everything
  <host>/system   root on a NixOS host
  <host>/user     home-manager on any host

The flake says who declares what and where the keys are (`nix eval
.#secretsPlan`), which is who each file should be encrypted to. The manifest
records who it is encrypted to now, because an age file does not say. Where the
two differ the file is stale, and `rekey` re-encrypts it.

A secret goes by its name, the attribute it is declared under, and its file is
<name>.age; a path to the file works too. The modules beside this directory are
the half that decrypts on a host. The interface to this one is `just secret <verb>`.
"""

import argparse
import functools
import getpass
import hashlib
import json
import os
import re
import secrets
import shlex
import socket
import string
import subprocess
import sys
import tempfile
from collections.abc import Callable, Iterable, Mapping
from pathlib import Path
from typing import Literal, TypedDict, cast

# age refuses to mix these with classic recipients, so one classic key anywhere
# would force every file back to classic encryption.
POST_QUANTUM = ("age1pq1", "age1tagpq1")

# What a `generate` template may hold; each occurrence gets its own value.
GENERATORS: dict[str, Callable[[], str]] = {
    "{password}": lambda: "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(48)),
    # For keys that must be exactly 32 bytes, such as oauth2-proxy's cookie secret.
    "{key32}": lambda: "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(32)),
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


class Secret(TypedDict):
    """One secret as the plan states it: `entry` in ../default.nix."""

    name: str
    description: str
    file: str
    generate: str | None
    issuer: str | None
    roll: str | None
    flags: list[str]


class Reader(TypedDict):
    """One half of a host: the identity it decrypts with and the secrets it declares."""

    identity: str
    recipient: str
    secrets: list[Secret]


class Host(TypedDict):
    username: str
    readers: dict[str, Reader]


class Plan(TypedDict):
    """`.#secretsPlan`: every path in it is relative to the repository root."""

    manifest: str
    masters: str
    ignore: list[str]
    aliases: dict[str, str]
    tools: list[Secret]
    hosts: dict[str, Host]


class Declared(TypedDict):
    """A declared file: what its declarations say of it, and every reader that declares it."""

    name: str
    description: str
    generate: str | None
    issuer: str | None
    roll: str | None
    flags: list[str]
    readers: set[str]


class Recorded(TypedDict):
    """A manifest entry: who a file is encrypted to now, by the fingerprints of their recipients."""

    name: str
    readers: dict[str, str]


type State = Literal["missing", "undeclared", "ok", "stale"]


def note(message: str) -> None:
    print(message, file=sys.stderr)


def fingerprint(recipient: str) -> str:
    # Same as `fingerprint` in ../_lib.nix.
    return hashlib.sha256(recipient.encode()).hexdigest()[:16]


def fingerprints(recipients: Mapping[str, str]) -> dict[str, str]:
    """Who a file is encrypted to, as the manifest records it: {reader: fingerprint}."""
    return {reader: fingerprint(recipient) for reader, recipient in recipients.items()}


def read_recipient(path: Path) -> str:
    """The recipient in a .pub file; `age-plugin-yubikey --list` puts comments around it."""
    for line in map(str.strip, path.read_text().splitlines()):
        if line and not line.startswith("#"):
            return line
    raise Fail(f"{path} holds no recipient")


def render(template: str) -> bytes:
    placeholders = "|".join(map(re.escape, GENERATORS))
    return re.sub(placeholders, lambda match: GENERATORS[match[0]](), template).encode()


def hosts_of(readers: Iterable[str]) -> str:
    hosts = sorted({reader.split("/")[0] for reader in readers} - {"master"})
    return ", ".join(hosts) if hosts else "the masters only"


def find_root() -> Path:
    """The repository: the nearest directory, from here upwards, that holds flake.nix."""
    for directory in (Path.cwd(), *Path.cwd().parents):
        if (directory / "flake.nix").exists():
            return directory
    raise Fail("not inside the repository: no flake.nix here or above")


class Repo:
    """The repository's secrets. A file is named by its path relative to the root throughout."""

    def __init__(self, root: str | Path) -> None:
        self.root = Path(root).resolve()

    @functools.cached_property
    def plan(self) -> Plan:
        """What the flake says, as ../default.nix lays it out."""
        result = subprocess.run(
            [
                "nix",
                "--extra-experimental-features",
                "nix-command flakes",
                "eval",
                "--json",
                f"{self.root}#secretsPlan",
            ],
            stdout=subprocess.PIPE,
            check=False,
        )
        if result.returncode:
            raise Fail("could not evaluate .#secretsPlan (nix's error is above)")
        return json.loads(result.stdout)

    @functools.cached_property
    def manifest(self) -> dict[str, Recorded]:
        """{sha256 of a file: {"name": ..., "readers": {reader: fingerprint}}}: who it is encrypted to now."""
        path = self.root / self.plan["manifest"]
        return json.loads(path.read_text()) if path.exists() else {}

    @functools.cached_property
    def readers(self) -> dict[str, Reader]:
        """{"<host>/<half>": {"identity": path on the host, "recipient": its .pub here, "secrets": [...]}}"""
        return {
            f"{host}/{half}": reader
            for host, facts in self.plan["hosts"].items()
            for half, reader in facts["readers"].items()
        }

    @functools.cached_property
    def declared(self) -> dict[str, Declared]:
        """{file: {"name": ..., "readers": {"<host>/<half>", ...}, "generate": template or None, "description": ..., ...}}

        Every declared file, with what its declarations say of it: they must all say the same.
        """
        found: dict[str, Declared] = {}
        declarations = [("a script", secret) for secret in self.plan["tools"]]
        declarations += [(reader, secret) for reader, facts in self.readers.items() for secret in facts["secrets"]]
        for reader, secret in declarations:
            facts = {key: value for key, value in secret.items() if key != "file"}
            # A Secret without its file, which differs per reader, is a Declared without its readers.
            entry = found.setdefault(secret["file"], cast(Declared, {**facts, "readers": set()}))
            stated: dict[str, object] = dict(entry)  # read by any key, which a TypedDict refuses
            for key, value in facts.items():
                if stated[key] != value:
                    raise Fail(
                        f"{secret['file']} is declared twice with a different `{key}`: {stated[key]!r} and {value!r}"
                    )
            if "/" in reader:
                entry["readers"].add(reader)
        files: dict[str, str] = {}
        for file, entry in found.items():
            if Path(file).name != f"{entry['name']}.age":
                raise Fail(
                    f"{entry['name']} is declared with the file {file}: a file is named after its secret, {entry['name']}.age"
                )
            other = files.setdefault(entry["name"], file)
            if other != file:
                raise Fail(
                    f"two files are declared as {entry['name']}: {other} and {file}. A name is one secret on every host."
                )
        return found

    @functools.cached_property
    def names(self) -> dict[str, str]:
        """{name: file} for every declared secret."""
        return {entry["name"]: file for file, entry in self.declared.items()}

    def resolve(self, arg: str) -> str:
        """The file a command line means: a declared name, or a path to an .age file."""
        if arg in self.names:
            return self.names[arg]
        path = Path(arg).resolve()
        if (
            path.suffix == ".age"
            and path.is_relative_to(self.root)
            and (path.exists() or str(path.relative_to(self.root)) in self.declared)
        ):
            return str(path.relative_to(self.root))
        raise Fail(f"no secret is declared as {arg}, and it is not a path to an .age file here: see `just secret list`")

    def label(self, file: str) -> str:
        """What to call a file: its name, or its path while nothing declares it."""
        return self.declared[file]["name"] if file in self.declared else file

    def on_disk(self) -> set[str]:
        """Every .age file git tracks or would track, but the fixtures."""
        listed = subprocess.run(
            ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.age"],
            cwd=self.root,
            stdout=subprocess.PIPE,
            check=True,
            text=True,
        )
        files = {file for file in listed.stdout.split("\0") if file and (self.root / file).exists()}
        return {
            file for file in files if not any(Path(file).is_relative_to(ignored) for ignored in self.plan["ignore"])
        }

    def files(self) -> list[str]:
        """Every file to look after: the declared ones, and whatever else is on disk."""
        return sorted(self.on_disk() | set(self.declared), key=self.label)

    def unenrolled(self) -> list[str]:
        """Readers that declare something but have no key yet; they are left out until `enrol`."""
        readers = {reader for entry in self.declared.values() for reader in entry["readers"]}
        return sorted(reader for reader in readers if not (self.root / self.readers[reader]["recipient"]).exists())

    def recipients(self, file: str) -> dict[str, str]:
        """{reader: recipient} the file should be encrypted to: every master, and each enrolled host that declares it."""
        masters = self.root / self.plan["masters"]
        found = {f"master/{p.stem}": read_recipient(p) for p in sorted(masters.glob("*.pub"))}
        if not found:
            raise Fail(
                f"no master recipients: put a post-quantum recipient in {self.plan['masters']}/<name>.pub "
                "(age-plugin-yubikey --list, age-keygen -y) and a YubiKey's identity stub next to it as <name>.identity"
            )
        for reader in sorted(self.declared.get(file, {}).get("readers", ())):
            pub = self.root / self.readers[reader]["recipient"]
            if pub.exists():
                found[reader] = read_recipient(pub)
        return found

    def digest(self, file: str) -> str:
        return hashlib.sha256((self.root / file).read_bytes()).hexdigest()

    def state(self, file: str) -> State:
        if not (self.root / file).exists():
            return "missing"
        if file not in self.declared:
            return "undeclared"
        recorded = self.manifest.get(self.digest(file), {}).get("readers")
        return "ok" if recorded == fingerprints(self.recipients(file)) else "stale"

    def states(self) -> dict[str, State]:
        return {file: self.state(file) for file in self.files()}

    def decrypt(self, file: str) -> bytes:
        """The plaintext, read with a master: the stubs beside the masters' .pub, or whatever AGE_SECRETS_IDENTITY names."""
        override = os.environ.get("AGE_SECRETS_IDENTITY")
        identities = (
            override.split(os.pathsep)
            if override
            else sorted(map(str, (self.root / self.plan["masters"]).glob("*.identity")))
        )
        if not identities:
            raise Fail(
                f"nothing to decrypt with: no {self.plan['masters']}/*.identity, and AGE_SECRETS_IDENTITY is not set"
            )
        args = [
            "age",
            "--decrypt",
            *(arg for identity in identities for arg in ("-i", identity)),
            str(self.root / file),
        ]
        result = subprocess.run(args, stdout=subprocess.PIPE, check=False)
        if result.returncode:
            raise Fail(f"could not decrypt {self.label(file)}: is a master identity (the YubiKey) present?")
        return result.stdout

    def encrypt(self, file: str, plaintext: bytes) -> None:
        recipients = self.recipients(file)
        classic = [reader for reader, recipient in recipients.items() if not recipient.startswith(POST_QUANTUM)]
        if classic:
            raise Fail(
                f"not post-quantum, and age will not mix those with keys that are: {', '.join(classic)}. Replace them first."
            )
        path = self.root / file
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(path.name + ".tmp")
        args = [
            "age",
            "--encrypt",
            "-o",
            str(tmp),
            *(arg for recipient in recipients.values() for arg in ("-r", recipient)),
        ]
        if subprocess.run(args, input=plaintext, check=False).returncode:
            tmp.unlink(missing_ok=True)
            raise Fail(f"could not encrypt {self.label(file)}")
        os.replace(tmp, path)
        self.manifest[self.digest(file)] = {"name": self.label(file), "readers": fingerprints(recipients)}
        note(f"{self.label(file)}: encrypted for {hosts_of(recipients)}")

    def save(self) -> None:
        """Write the manifest and stage it with the files it lists: the flake cannot see an untracked file."""
        current = {self.digest(file): file for file in self.files() if (self.root / file).exists()}
        # The name is only a label, for a diff a person can read.
        kept = {
            digest: entry | {"name": self.label(current[digest])}
            for digest, entry in self.manifest.items()
            if digest in current
        }
        self.manifest.clear()
        self.manifest.update(kept)
        path = self.root / self.plan["manifest"]
        ordered = dict(sorted(kept.items(), key=lambda item: item[1]["name"]))
        path.write_text(json.dumps(ordered, indent=2) + "\n")
        subprocess.run(
            ["git", "add", "--", self.plan["manifest"], *(current[digest] for digest in kept)],
            cwd=self.root,
            check=True,
        )
        if unenrolled := self.unenrolled():
            note(
                f"Left out, not enrolled yet: {', '.join(unenrolled)}. `just secret enrol <host>`, then `just secret rekey`."
            )


def cmd_set(repo: Repo, args: argparse.Namespace) -> None:
    file = repo.resolve(args.secret)
    name = repo.label(file)
    if (repo.root / file).exists() and not args.force:
        raise Fail(
            f"{name} exists and this would replace it: `just secret edit {name}` edits in place, --force overwrites"
        )
    if sys.stdin.isatty():
        # Hidden, and with no newline after it.
        plaintext = getpass.getpass(f"{name}: ").encode()
    else:
        plaintext = sys.stdin.buffer.read()
    if not plaintext:
        raise Fail("the value was empty; refusing to write an empty secret")
    repo.encrypt(file, plaintext)
    repo.save()


def cmd_edit(repo: Repo, args: argparse.Namespace) -> None:
    file = repo.resolve(args.secret)
    before = repo.decrypt(file) if (repo.root / file).exists() else b""
    editor = shlex.split(os.environ.get("VISUAL") or os.environ.get("EDITOR") or "vi")
    # The plaintext stays on tmpfs on Linux, or the per-user temp dir on macOS.
    scratch_base = os.environ.get("XDG_RUNTIME_DIR") or (
        os.confstr("CS_DARWIN_USER_TEMP_DIR") if hasattr(os, "confstr") and sys.platform == "darwin" else None
    )
    with tempfile.TemporaryDirectory(prefix="age-secrets-", dir=scratch_base) as scratch:
        draft = Path(scratch) / Path(file).name.removesuffix(".age")
        draft.write_bytes(before)
        subprocess.run([*editor, str(draft)], check=True)
        after = draft.read_bytes()
    if after == before:
        note(f"{repo.label(file)} unchanged.")
    elif not after:
        raise Fail("refusing to write an empty secret")
    else:
        repo.encrypt(file, after)
        repo.save()


def cmd_show(repo: Repo, args: argparse.Namespace) -> None:
    sys.stdout.buffer.write(repo.decrypt(repo.resolve(args.secret)))


def cmd_rotate(repo: Repo, args: argparse.Namespace) -> None:
    files = [repo.resolve(secret) for secret in args.secrets]
    for file in files:
        if not repo.declared.get(file, {}).get("generate"):
            name = repo.label(file)
            raise Fail(
                f"{name} declares no `generate` template, so only its issuer can mint a new value: "
                f"pipe that to `just secret set {name} --force`"
            )
    for file in files:
        template = repo.declared[file]["generate"]
        assert template is not None, "the loop above refused every file without one"
        repo.encrypt(file, render(template))
    repo.save()


def cmd_rekey(repo: Repo, _args: argparse.Namespace) -> None:
    states = repo.states()
    rekeyed = False
    try:
        for file, state in states.items():
            if state == "stale":
                repo.encrypt(file, repo.decrypt(file))
                rekeyed = True
    finally:
        # A run that stops halfway keeps what it did; the next one picks up the rest.
        if rekeyed:
            repo.save()
    if not rekeyed:
        note("Nothing to rekey.")
    if "missing" in states.values():
        raise Fail("some declared secrets were never written: see `just secret list`")


def cmd_list(repo: Repo, _args: argparse.Namespace) -> None:
    """The catalogue: what each declaration says of its secret, and the state of its file."""
    rows = [("STATE", "NAME", "WHAT", "ISSUER", "ROLL", "HOSTS")]
    for file, state in repo.states().items():
        facts = repo.declared.get(file, {})
        roll = ", ".join(filter(None, [facts.get("roll"), *facts.get("flags", ())]))
        rows.append(
            (
                state,
                repo.label(file),
                facts.get("description") or "-",
                facts.get("issuer") or "-",
                roll or "-",
                hosts_of(facts.get("readers", ())),
            )
        )
    widths = [max(map(len, column)) for column in zip(*rows)]
    for row in rows:
        print("  ".join(f"{cell:<{width}}" for cell, width in zip(row, widths)).rstrip())
    if unenrolled := repo.unenrolled():
        print(f"\nnot enrolled: {', '.join(unenrolled)}")


REMEDIES: dict[State, str] = {
    "missing": "declared but never written: pipe its value to `just secret set <name>`, or `just secret rotate <name>` where it declares `generate`",
    "stale": "its readers changed: `just secret rekey`",
    "undeclared": "nothing declares it: declare it where it is used, or delete it",
}


def cmd_check(repo: Repo, _args: argparse.Namespace) -> None:
    """Silent unless something is wrong: every file ok, and every declaring host enrolled."""
    problems = [f"{repo.label(file)}: {REMEDIES[state]}" for file, state in repo.states().items() if state != "ok"]
    # A file is ok without its unenrolled readers, but their host cannot build.
    problems += [
        f"{reader}: not enrolled: `just secret enrol {reader.split('/')[0]}`, then `just secret rekey`"
        for reader in repo.unenrolled()
    ]
    if problems:
        raise Fail("\n  ".join(["these need attention:", *problems]))


def cmd_enrol(repo: Repo, args: argparse.Namespace) -> None:
    hosts = repo.plan["hosts"]
    this = socket.gethostname().split(".")[0]
    name = args.host or repo.plan["aliases"].get(this, this)
    if name not in hosts:
        raise Fail(f"the flake has no host {name}")
    host = hosts[name]
    pubs = {half: repo.root / reader["recipient"] for half, reader in host["readers"].items()}
    if any(pub.exists() for pub in pubs.values()) and not (args.rotate or args.into):
        raise Fail(
            f"{name} is already enrolled; --rotate gives it new identities (the old ones keep decrypting until the rekey and switch that follow)"
        )

    for half, reader in host["readers"].items():
        keygen = subprocess.run(
            ["age-keygen", "-pq"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, text=True
        )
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
        if subprocess.run(command, input=identity, text=True, check=False).returncode:
            raise Fail(f"could not place {dest}" + (f" on {args.target}" if args.target else ""))

        pubs[half].parent.mkdir(parents=True, exist_ok=True)
        pubs[half].write_text(recipient + "\n")
        note(f"{name}/{half}: new identity at {dest}")

    subprocess.run(["git", "add", "--", *map(str, pubs.values())], cwd=repo.root, check=True)
    note("Next: `just secret rekey`, then switch the host.")


COMMANDS: dict[str, Callable[[Repo, argparse.Namespace], None]] = {
    "list": cmd_list,
    "check": cmd_check,
    "show": cmd_show,
    "edit": cmd_edit,
    "set": cmd_set,
    "rotate": cmd_rotate,
    "rekey": cmd_rekey,
    "enrol": cmd_enrol,
}


def main() -> None:
    parser = argparse.ArgumentParser(prog="age-secrets", description=__doc__.split("\n\n")[0])
    parser.add_argument("--root", help="the repository; the nearest flake.nix from here upwards when omitted")
    commands = parser.add_subparsers(dest="command", required=True)

    commands.add_parser(
        "list",
        help="every secret: its state (ok, stale, missing, undeclared), what it is, how it rolls and the hosts that read it",
    )
    commands.add_parser("check", help="exit 1 unless every secret is ok and every declaring host is enrolled")
    commands.add_parser("show", help="print a secret").add_argument("secret")
    commands.add_parser("edit", help="edit a secret in $EDITOR").add_argument("secret")

    write = commands.add_parser("set", help="give a secret the value on stdin, or typed at a hidden prompt")
    write.add_argument("secret")
    write.add_argument("--force", action="store_true", help="overwrite an existing secret")

    commands.add_parser("rotate", help="give secrets that declare `generate` a new value, or their first").add_argument(
        "secrets", nargs="+"
    )
    commands.add_parser("rekey", help="re-encrypt the files whose readers changed")

    enrol = commands.add_parser("enrol", help="give a host fresh age identities")
    enrol.add_argument("host", nargs="?", help="this machine's host when omitted")
    enrol.add_argument("target", nargs="?", help="user@host to reach it over ssh; this machine when omitted")
    enrol.add_argument("--rotate", action="store_true", help="replace the identities of an enrolled host")
    enrol.add_argument("--into", metavar="DIR", help="write the identities into an installer's file tree instead")

    args = parser.parse_args()
    try:
        COMMANDS[args.command](Repo(args.root or find_root()), args)
    except Fail as error:
        sys.exit(f"age-secrets: {error}")
    except subprocess.CalledProcessError as error:
        sys.exit(f"age-secrets: {error.cmd[0]} failed ({error.returncode})")


if __name__ == "__main__":
    main()
