"""age-secrets: the encrypted files under secrets/ and the identities that read them.

Every secrets/**/*.age is an ordinary age file, encrypted to the masters
(secrets/masters/*.pub) and to each host scope that declares it
(secrets/hosts/<host>/{system,user}.pub). secrets/manifest.json records that
audience per file, because an age file does not say who can read it.
modules/base/secrets is the half that decrypts on the host; the justfile's
secret-* and host-enrol recipes are the interface to this one.
"""

import argparse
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

NIX = ["nix", "--extra-experimental-features", "nix-command flakes"]

# age refuses to mix these with classic recipients, so one classic key anywhere
# would force every file back to classic encryption.
POST_QUANTUM = ("age1pq1", "age1tagpq1")

GENERATORS = {
    "{password}": lambda: "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(48)),
    # Six groups of five lowercase letters: 141 bits that survive being typed on a phone.
    "{passphrase}": lambda: "-".join("".join(secrets.choice(string.ascii_lowercase) for _ in range(5)) for _ in range(6)),
}

# Run on the host that owns the identity, the new key on stdin. The key it replaces
# stays in the file as a second identity, so the host still decrypts what was
# encrypted before the rekey that follows. $1 path, $2 owner or -, $3 mode of its dir.
PLACE = """
set -eu
umask 077
dir=$(dirname "$1")
mkdir -p "$dir"
chmod "$3" "$dir"
{ cat; if [ -e "$1" ]; then grep -m1 '^AGE-SECRET-KEY-' "$1" || true; fi; } >"$1.new"
if [ "$2" != - ]; then chown "$2" "$1.new"; fi
chmod 400 "$1.new"
mv -f "$1.new" "$1"
"""

SSH_KEY = 'test -e ~/.ssh/id_ed25519 || ssh-keygen -q -t ed25519 -N "" -f ~/.ssh/id_ed25519; cat ~/.ssh/id_ed25519.pub'


class Fail(Exception):
    """Something the user can act on; printed without a traceback."""


def note(message):
    print(message, file=sys.stderr)


def fingerprint(recipient):
    # Same as `fingerprint` in modules/base/secrets/default.nix.
    return hashlib.sha256(recipient.encode()).hexdigest()[:16]


def read_recipient(path):
    for line in path.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            return line
    raise Fail(f"{path} holds no recipient")


def stanzas(path):
    """The recipient stanza types in an age file's header."""
    kinds = []
    with path.open("rb") as f:
        for line in f:
            if line.startswith(b"---"):
                break
            if line.startswith(b"-> "):
                kinds.append(line.split()[1].decode(errors="replace"))
    return kinds


def render(template):
    return re.sub(r"\{[a-z]+\}", lambda m: GENERATORS.get(m.group(), m.group)(), template).encode()


def keygen():
    """A fresh post-quantum identity: (identity file text, recipient)."""
    text = subprocess.run(["age-keygen", "-pq"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, text=True).stdout
    recipient = next(line.split(": ", 1)[1] for line in text.splitlines() if line.startswith("# public key: "))
    return text, recipient


class Repo:
    def __init__(self):
        start = Path(os.environ.get("AGE_SECRETS_REPO", ".")).resolve()
        for candidate in (start, *start.parents):
            if (candidate / "flake.nix").exists() and (candidate / "secrets").is_dir():
                self.root = candidate
                break
        else:
            raise Fail("run this inside the nixos repository")
        self.dir = self.root / "secrets"
        self.manifest_path = self.dir / "manifest.json"
        self.manifest = json.loads(self.manifest_path.read_text()) if self.manifest_path.exists() else {}
        self.touched = [self.manifest_path]
        self.unenrolled = set()
        self._plan = None

    def rel(self, arg):
        """A path given on the command line, as the manifest names it."""
        path = Path(arg).resolve()
        if path.suffix != ".age" or not path.is_relative_to(self.dir):
            raise Fail(f"{arg} is not a path to a .age file under secrets/")
        return str(path.relative_to(self.dir))

    def files(self):
        return sorted(str(p.relative_to(self.dir)) for p in self.dir.rglob("*.age"))

    def masters(self):
        found = {f"master/{p.stem}": read_recipient(p) for p in sorted((self.dir / "masters").glob("*.pub"))}
        if not found:
            raise Fail(
                "no master recipients: put a post-quantum recipient in secrets/masters/<name>.pub "
                "(age-plugin-yubikey --generate, age-keygen) and a YubiKey's identity stub next to it as <name>.identity"
            )
        return found

    def recipient(self, label):
        """The current key behind a manifest label, None when it has none."""
        owner, _, name = label.partition("/")
        path = self.dir / "masters" / f"{name}.pub" if owner == "master" else self.dir / "hosts" / owner / f"{name}.pub"
        return read_recipient(path) if path.exists() else None

    def identities(self):
        """What decrypts on this machine: the masters' stubs, or whatever AGE_SECRETS_IDENTITY names."""
        override = os.environ.get("AGE_SECRETS_IDENTITY")
        found = override.split(os.pathsep) if override else [str(p) for p in sorted((self.dir / "masters").glob("*.identity"))]
        if not found:
            raise Fail("nothing to decrypt with: no secrets/masters/*.identity, and AGE_SECRETS_IDENTITY is not set")
        return found

    def plan(self, host=None):
        if host is None and self._plan is not None:
            return self._plan
        attr = ".#secretsPlan" + (f'."{host}"' if host else "")
        result = subprocess.run([*NIX, "eval", "--json", attr], cwd=self.root, stdout=subprocess.PIPE)
        if result.returncode:
            raise Fail(f"could not evaluate {attr} (nix's error is above)")
        plan = json.loads(result.stdout)
        if host is None:
            self._plan = plan
        return plan

    def declared(self):
        """({file: scopes that declare it}, {file: its generate template})."""
        scopes, templates = {}, {}
        for host, facts in self.plan().items():
            for scope in ("system", "user"):
                for secret in facts.get(scope, {}).get("secrets", []):
                    scopes.setdefault(secret["file"], set()).add(f"{host}/{scope}")
                    template = secret["generate"]
                    if template is not None and templates.setdefault(secret["file"], template) != template:
                        raise Fail(f"secrets/{secret['file']} is declared with two different `generate` templates")
        return scopes, templates

    def audience(self, scopes):
        """{label: recipient} for the masters plus the given scopes."""
        found = self.masters()
        for label in sorted(scopes):
            recipient = self.recipient(label)
            if recipient is None:
                self.unenrolled.add(label)
            else:
                found[label] = recipient
        return found

    def audience_of(self, rel):
        """Who a file is written for: the masters and every scope that declares it."""
        return self.audience(self.declared()[0].get(rel, set()))

    def decrypt(self, rel):
        args = ["age", "--decrypt"]
        for identity in self.identities():
            args += ["-i", identity]
        result = subprocess.run([*args, str(self.dir / rel)], stdout=subprocess.PIPE)
        if result.returncode:
            raise Fail(f"could not decrypt secrets/{rel}: is a master identity (the YubiKey) present?")
        return result.stdout

    def encrypt(self, rel, plaintext, audience):
        classic = [label for label, recipient in audience.items() if not recipient.startswith(POST_QUANTUM)]
        if classic:
            raise Fail(f"not post-quantum, and age will not mix those with keys that are: {', '.join(classic)}. Replace them first.")
        path = self.dir / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(path.name + ".tmp")
        args = ["age", "--encrypt", "-o", str(tmp)]
        for recipient in audience.values():
            args += ["-r", recipient]
        if subprocess.run(args, input=plaintext).returncode:
            tmp.unlink(missing_ok=True)
            raise Fail(f"could not encrypt secrets/{rel}")
        os.replace(tmp, path)
        self.manifest[rel] = {label: fingerprint(recipient) for label, recipient in sorted(audience.items())}
        self.touched.append(path)

    def save(self):
        """Write the manifest and stage what changed: the flake cannot see an untracked file."""
        self.manifest = {rel: entry for rel, entry in sorted(self.manifest.items()) if (self.dir / rel).exists()}
        self.manifest_path.write_text(json.dumps(self.manifest, indent=2, sort_keys=True) + "\n")
        subprocess.run(["git", "add", "--", *map(str, self.touched)], cwd=self.root, check=True)
        if self.unenrolled:
            hosts = sorted({label.split("/")[0] for label in self.unenrolled})
            note(f"Not enrolled, so left out: {', '.join(sorted(self.unenrolled))}. Run `just host-enrol <host>` for {', '.join(hosts)}, then `just secret-rekey`.")


def readers(audience):
    hosts = sorted({label.split("/")[0] for label in audience if not label.startswith("master/")})
    return ", ".join(hosts) if hosts else "the masters only"


def cmd_write(repo, args):
    rel = repo.rel(args.file)
    if sys.stdin.isatty():
        raise Fail(f"expects the secret on stdin, e.g. printf 'KEY=value\\n' | just secret-write secrets/{rel}")
    if (repo.dir / rel).exists() and not args.force:
        raise Fail(f"secrets/{rel} exists and stdin would replace it: `just secret-edit` edits in place, force=1 overwrites")
    plaintext = sys.stdin.buffer.read()
    if not plaintext:
        raise Fail("stdin was empty; refusing to write an empty secret")
    audience = repo.audience_of(rel)
    repo.encrypt(rel, plaintext, audience)
    repo.save()
    note(f"Wrote secrets/{rel} for {readers(audience)}.")


def cmd_edit(repo, args):
    rel = repo.rel(args.file)
    before = repo.decrypt(rel) if (repo.dir / rel).exists() else b""
    audience = repo.audience_of(rel)
    editor = shlex.split(os.environ.get("VISUAL") or os.environ.get("EDITOR") or "vi")
    # The plaintext only ever touches a tmpfs.
    with tempfile.TemporaryDirectory(prefix="age-secrets-", dir=os.environ.get("XDG_RUNTIME_DIR")) as scratch:
        draft = Path(scratch) / Path(rel).name.removesuffix(".age")
        draft.write_bytes(before)
        subprocess.run([*editor, str(draft)], check=True)
        after = draft.read_bytes()
    if after == before:
        note(f"secrets/{rel} unchanged.")
        return
    if not after:
        raise Fail("refusing to write an empty secret")
    repo.encrypt(rel, after, audience)
    repo.save()
    note(f"Wrote secrets/{rel} for {readers(audience)}.")


def cmd_decrypt(repo, args):
    sys.stdout.buffer.write(repo.decrypt(repo.rel(args.file)))


def cmd_rotate(repo, args):
    scopes, templates = repo.declared()
    rels = [repo.rel(file) for file in args.files]
    for rel in rels:
        if rel not in templates:
            raise Fail(
                f"secrets/{rel} declares no `generate` template, so only its issuer can mint a new value: "
                f"pipe that to `just secret-write secrets/{rel} force=1`"
            )
    for rel in rels:
        audience = repo.audience(scopes[rel])
        repo.encrypt(rel, render(templates[rel]), audience)
        note(f"New value in secrets/{rel}: switch {readers(audience)}.")
    repo.save()


def survey(repo):
    """Every known file with its state and the audience it should have."""
    scopes, templates = repo.declared()
    for rel in sorted(set(repo.files()) | set(scopes)):
        path = repo.dir / rel
        audience = repo.audience(scopes.get(rel, set()))
        want = {label: fingerprint(recipient) for label, recipient in audience.items()}
        if not path.exists():
            state = "generate" if rel in templates else "missing"
        elif "scrypt" in stanzas(path):
            state = "passphrase"
        elif repo.manifest.get(rel) != want:
            state = "stale"
        else:
            state = "ok"
        yield rel, state, audience, templates.get(rel)


def cmd_rekey(repo, args):
    todo = [row for row in survey(repo) if row[1] != "ok" or args.all]
    missing = [rel for rel, state, _, _ in todo if state == "missing"]
    pending = [(rel, state, audience, template) for rel, state, audience, template in todo if state in ("stale", "ok", "generate")]
    for rel, state, _, _ in todo:
        if state == "passphrase":
            note(f"secrets/{rel}: passphrase-encrypted, left alone.")
    if args.check:
        for rel, state, _, _ in pending:
            note(f"secrets/{rel}: {'not created yet' if state == 'generate' else 'needs rekeying'}")
    else:
        try:
            for rel, state, audience, template in pending:
                repo.encrypt(rel, render(template) if state == "generate" else repo.decrypt(rel), audience)
                note(f"secrets/{rel}: {'created' if state == 'generate' else 'rekeyed'} for {readers(audience)}")
        finally:
            # A run that stops halfway keeps what it did; the next one picks up the rest.
            repo.save()
    for rel in missing:
        note(f"secrets/{rel}: declared but never written; pipe its value to `just secret-write secrets/{rel}`")
    if missing or (args.check and pending):
        raise Fail("secrets are not up to date" if args.check else "some declared secrets do not exist yet")
    if not pending:
        note("Nothing to rekey.")


def cmd_status(repo, _args):
    rows = list(survey(repo))
    scopes, _ = repo.declared()
    width = max((len(rel) for rel, *_ in rows), default=0)
    for rel, state, audience, _ in rows:
        detail = readers(audience)
        if state == "stale":
            have = repo.manifest.get(rel, {})
            want = {label: fingerprint(recipient) for label, recipient in audience.items()}
            changes = [f"+{label}" for label in want if label not in have]
            changes += [f"-{label}" for label in have if label not in want]
            changes += [f"~{label}" for label in want if label in have and have[label] != want[label]]
            detail += f"  [{' '.join(changes)}]"
        elif state == "ok" and len(stanzas(repo.dir / rel)) != len(audience):
            state, detail = "stale", detail + "  [the file does not match the manifest]"
        if rel not in scopes and state in ("ok", "stale"):
            detail += "  (no host declares it)"
        print(f"{state:<10} {rel:<{width}}  {detail}")
    if repo.unenrolled:
        print(f"\nnot enrolled: {', '.join(sorted(repo.unenrolled))}")


def place(target, dest, owner, text):
    """Install an identity at dest on this machine, or on target over ssh."""
    root = dest.startswith("/etc/")
    command = [*(["sudo"] if root else []), "sh", "-c", PLACE, "sh", dest, owner if root else "-", "755" if root else "700"]
    if target:
        command = ["ssh", target, "--", shlex.join(command)]
    if subprocess.run(command, input=text, text=True).returncode:
        raise Fail(f"could not place {dest}" + (f" on {target}" if target else ""))


def cmd_enrol(repo, args):
    facts = repo.plan(args.host)
    scopes = [scope for scope in ("system", "user") if scope in facts]
    host_dir = repo.dir / "hosts" / args.host
    enrolled = [scope for scope in scopes if (host_dir / f"{scope}.pub").exists()]
    if enrolled and not (args.rotate or args.into):
        raise Fail(f"{args.host} is already enrolled; --rotate gives it new identities (the old ones keep decrypting until the rekey and switch that follow)")
    host_dir.mkdir(parents=True, exist_ok=True)
    for scope in scopes:
        dest = facts[scope]["identity"]
        text, recipient = keygen()
        if args.into:
            # A staging tree for an installer, which copies it with these modes and root as owner.
            staged = Path(args.into) / dest.lstrip("/")
            staged.parent.mkdir(parents=True, exist_ok=True)
            staged.parent.chmod(0o755)
            staged.touch(mode=0o600)
            staged.write_text(text)
            staged.chmod(0o400)
        else:
            place(args.target, dest, "root" if scope == "system" else facts["username"], text)
        pub = host_dir / f"{scope}.pub"
        pub.write_text(recipient + "\n")
        repo.touched.append(pub)
        note(f"{args.host}/{scope}: new identity at {dest}")

    ssh_pub = host_dir / "id_ed25519.pub"
    login = args.target.split("@")[0] if args.target and "@" in args.target else None
    if not ssh_pub.exists() and not args.into and (not args.target or login == facts["username"]):
        command = ["ssh", args.target, "--", SSH_KEY] if args.target else ["sh", "-c", SSH_KEY]
        result = subprocess.run(command, stdout=subprocess.PIPE, text=True)
        if result.returncode == 0 and result.stdout.strip():
            ssh_pub.write_text(result.stdout)
            repo.touched.append(ssh_pub)
            note(f"{args.host}: SSH public key recorded")

    subprocess.run(["git", "add", "--", *map(str, repo.touched[1:])], cwd=repo.root, check=True)
    note("Next: `just secret-rekey`, then switch the host.")


def main():
    parser = argparse.ArgumentParser(prog="age-secrets", description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)

    write = commands.add_parser("write", help="replace a secret with stdin")
    write.add_argument("file")
    write.add_argument("--force", action="store_true", help="overwrite an existing secret")
    write.set_defaults(run=cmd_write)

    edit = commands.add_parser("edit", help="edit a secret in $EDITOR")
    edit.add_argument("file")
    edit.set_defaults(run=cmd_edit)

    decrypt = commands.add_parser("decrypt", help="print a secret")
    decrypt.add_argument("file")
    decrypt.set_defaults(run=cmd_decrypt)

    rotate = commands.add_parser("rotate", help="give secrets that declare `generate` a new value")
    rotate.add_argument("files", nargs="+")
    rotate.set_defaults(run=cmd_rotate)

    rekey = commands.add_parser("rekey", help="re-encrypt the files whose audience changed, and create generated ones")
    rekey.add_argument("--all", action="store_true", help="re-encrypt every file, changed or not")
    rekey.add_argument("--check", action="store_true", help="only report; exit 1 when something needs doing")
    rekey.set_defaults(run=cmd_rekey)

    status = commands.add_parser("status", help="every secret, who reads it and whether it is current")
    status.set_defaults(run=cmd_status)

    enrol = commands.add_parser("enrol", help="give a host fresh age identities")
    enrol.add_argument("host")
    enrol.add_argument("target", nargs="?", help="user@host to reach it over ssh; this machine when omitted")
    enrol.add_argument("--rotate", action="store_true", help="replace the identities of an enrolled host")
    enrol.add_argument("--into", metavar="DIR", help="write the identities into an installer's file tree instead")
    enrol.set_defaults(run=cmd_enrol)

    args = parser.parse_args()
    try:
        args.run(Repo(), args)
    except Fail as error:
        sys.exit(f"age-secrets: {error}")
    except subprocess.CalledProcessError as error:
        sys.exit(f"age-secrets: {error.cmd[0]} failed ({error.returncode})")


if __name__ == "__main__":
    main()
