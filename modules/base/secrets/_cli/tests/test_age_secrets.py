"""Who can read what: what `Repo` decides from the plan, the keys on disk and the manifest.

Nothing here runs age, nix or git. The plan is handed in where `nix eval` would supply it.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
from typing import cast

import pytest
from age_secrets import (
    Fail,
    Plan,
    Repo,
    cmd_check,
    cmd_list,
    cmd_rekey,
    cmd_rotate,
    find_root,
    fingerprint,
    read_recipient,
    render,
)

MASTER = "age1pq1master"
FIXTURES = Path(os.environ.get("AGE_SECRETS_FIXTURES") or Path(__file__).parents[2] / "_test")
CIPHERTEXT = "ciphertext"


def recipient(reader):
    return f"age1pq1{reader.replace('/', '')}"


def secret(file, generate=None, description="A token"):
    """A declaration as the plan lists it: the name is the file's, as the attribute's would be."""
    return {
        "name": Path(file).stem,
        "file": file,
        "generate": generate,
        "description": description,
        "issuer": None,
        "roll": "manual",
        "flags": ["shared"],
    }


def digest(content=CIPHERTEXT):
    return hashlib.sha256(content.encode()).hexdigest()


@pytest.fixture
def make_repo(tmp_path):
    """A repository holding one master, the given enrolled readers, files and manifest.

    `plan` is {host: {half: [secret(...), ...]}}; every file holds CIPHERTEXT unless `files` says otherwise.
    """
    (tmp_path / "keys" / "masters").mkdir(parents=True)
    (tmp_path / "keys" / "masters" / "yubikey.pub").write_text(f"{MASTER}\n")

    def make(plan, enrolled=(), files=(), manifest=None, tools=()):
        for name in enrolled:
            pub = tmp_path / "keys" / f"{name}.pub"
            pub.parent.mkdir(parents=True, exist_ok=True)
            pub.write_text(f"{recipient(name)}\n")
        files = dict.fromkeys(files, CIPHERTEXT) if not isinstance(files, dict) else files
        for file, content in files.items():
            (tmp_path / file).parent.mkdir(parents=True, exist_ok=True)
            (tmp_path / file).write_text(content)
        if manifest is not None:
            (tmp_path / "manifest.json").write_text(json.dumps(manifest))
        repo = Repo(tmp_path)
        repo.plan = {
            "manifest": "manifest.json",
            "masters": "keys/masters",
            "ignore": ["fixtures"],
            "aliases": {},
            "tools": list(tools),
            "hosts": {
                host: {
                    "username": "user",
                    "readers": {
                        half: {
                            "identity": "/etc/age/x.identity",
                            "recipient": f"keys/{host}/{half}.pub",
                            "secrets": secrets,
                        }
                        for half, secrets in halves.items()
                    },
                }
                for host, halves in plan.items()
            },
        }
        # What git would list.
        repo.on_disk = lambda: {
            str(p.relative_to(tmp_path)) for p in tmp_path.rglob("*.age") if "fixtures" not in p.parts
        }
        return repo

    return make


def recorded(*readers, name="token"):
    """The manifest entry of a file encrypted to the master and these readers."""
    return {
        "name": name,
        "readers": {"master/yubikey": fingerprint(MASTER)}
        | {reader: fingerprint(recipient(reader)) for reader in readers},
    }


def test_find_root_is_the_nearest_flake_upwards(tmp_path, monkeypatch):
    (tmp_path / "flake.nix").touch()
    (tmp_path / "modules" / "app").mkdir(parents=True)
    monkeypatch.chdir(tmp_path / "modules" / "app")
    assert find_root() == tmp_path
    monkeypatch.chdir(tmp_path.parent)
    with pytest.raises(Fail):
        find_root()


def test_resolve_takes_a_name_or_a_path(make_repo, monkeypatch):
    repo = make_repo(
        {"box": {"user": [secret("app/token.age"), secret("app/unwritten.age")]}}, files=["app/token.age", "stray.age"]
    )
    monkeypatch.chdir(repo.root / "app")
    assert repo.resolve("token") == "app/token.age"
    assert repo.resolve("token.age") == "app/token.age"
    assert repo.resolve(str(repo.root / "app" / "token.age")) == "app/token.age"
    # Declared but not written yet, and written but not declared.
    assert repo.resolve("unwritten") == "app/unwritten.age"
    assert repo.resolve("../stray.age") == "stray.age"


@pytest.mark.parametrize("arg", ["nothing", "nothing.age", "notes.txt", "../../outside.age"])
def test_resolve_refuses_what_is_neither(make_repo, monkeypatch, arg):
    repo = make_repo({}, files=["app/notes.txt"])
    monkeypatch.chdir(repo.root / "app")
    with pytest.raises(Fail):
        repo.resolve(arg)


def test_declared_gathers_every_half_of_every_host(make_repo):
    repo = make_repo(
        {
            "box": {"system": [secret("shared.age")], "user": [secret("shared.age"), secret("mine.age")]},
            "pad": {"user": [secret("shared.age")]},
        }
    )
    assert {file: found["readers"] for file, found in repo.declared.items()} == {
        "shared.age": {"box/system", "box/user", "pad/user"},
        "mine.age": {"box/user"},
    }
    assert repo.names == {"shared": "shared.age", "mine": "mine.age"}


def test_declared_refuses_two_templates_for_one_file(make_repo):
    repo = make_repo(
        {
            "box": {"user": [secret("token.age", generate="{password}")]},
            "pad": {"user": [secret("token.age", generate="key={password}")]},
        }
    )
    with pytest.raises(Fail, match="different `generate`"):
        _ = repo.declared


def test_declared_refuses_two_names_for_one_file(make_repo):
    repo = make_repo(
        {"box": {"user": [secret("token.age")]}, "pad": {"user": [secret("token.age") | {"name": "other"}]}}
    )
    with pytest.raises(Fail, match="different `name`"):
        _ = repo.declared


def test_declared_refuses_a_file_not_named_after_its_secret(make_repo):
    repo = make_repo({"box": {"user": [secret("app/env.age") | {"name": "app-env"}]}})
    with pytest.raises(Fail, match="named after its secret, app-env.age"):
        _ = repo.declared


def test_declared_refuses_one_name_for_two_files(make_repo):
    repo = make_repo({"box": {"user": [secret("app/token.age")]}, "pad": {"user": [secret("other/token.age")]}})
    with pytest.raises(Fail, match="two files are declared as token"):
        _ = repo.declared


def test_recipients_are_the_masters_and_the_enrolled_hosts_that_declare_the_file(make_repo):
    repo = make_repo(
        {
            "box": {"system": [secret("token.age")], "user": [secret("other.age")]},
            "pad": {"user": [secret("token.age")]},
        },
        enrolled=["box/system", "box/user"],
    )
    assert repo.recipients("token.age") == {"master/yubikey": MASTER, "box/system": recipient("box/system")}
    assert repo.unenrolled() == ["pad/user"]


def test_recipients_of_a_tool_secret_are_the_masters_only(make_repo):
    repo = make_repo(
        {"box": {"user": [secret("token.age")]}}, enrolled=["box/user"], tools=[secret("luks-password.age")]
    )
    assert repo.recipients("luks-password.age") == {"master/yubikey": MASTER}
    assert repo.declared["luks-password.age"]["readers"] == set()


def test_recipients_need_a_master(make_repo):
    repo = make_repo({})
    (repo.root / "keys" / "masters" / "yubikey.pub").unlink()
    with pytest.raises(Fail, match="no master recipients"):
        repo.recipients("token.age")


def test_read_recipient_skips_the_comments_age_plugin_yubikey_writes(tmp_path):
    pub = tmp_path / "key.pub"
    pub.write_text("#       Serial: 1, Slot: 1\n#    Recipient: age1tagpq1abc\n\nage1tagpq1abc\n")
    assert read_recipient(pub) == "age1tagpq1abc"


def test_state_is_ok_when_the_manifest_lists_exactly_the_recipients(make_repo):
    plan = {"box": {"user": [secret("token.age")]}}
    repo = make_repo(plan, enrolled=["box/user"], files=["token.age"], manifest={digest(): recorded("box/user")})
    assert repo.state("token.age") == "ok"


def test_state_follows_the_content_not_the_path(make_repo):
    """The manifest is keyed by hash: a file that moved is still ok, one replaced by hand is not."""
    plan = {"box": {"user": [secret("moved/token.age")]}}
    repo = make_repo(plan, enrolled=["box/user"], files=["moved/token.age"], manifest={digest(): recorded("box/user")})
    assert repo.state("moved/token.age") == "ok"
    (repo.root / "moved" / "token.age").write_text("replaced by hand")
    assert repo.state("moved/token.age") == "stale"


def test_state_is_missing_until_the_file_is_written(make_repo):
    repo = make_repo({"box": {"user": [secret("token.age")]}}, enrolled=["box/user"])
    assert repo.state("token.age") == "missing"


def test_state_is_undeclared_for_a_file_nothing_declares(make_repo):
    repo = make_repo({}, files=["stray.age"], manifest={digest(): recorded(name="stray")})
    assert repo.state("stray.age") == "undeclared"


@pytest.mark.parametrize(
    "readers",
    [
        None,  # never recorded
        recorded(),  # written before box declared it
        recorded("box/user", "pad/user"),  # pad no longer declares it
        recorded("box/user")
        | {
            "readers": {"master/yubikey": fingerprint("age1pq1old"), "box/user": fingerprint(recipient("box/user"))}
        },  # the master was replaced
    ],
)
def test_state_is_stale_when_the_manifest_differs_from_the_recipients(make_repo, readers):
    plan = {"box": {"user": [secret("token.age")]}, "pad": {"user": []}}
    manifest = {} if readers is None else {digest(): readers}
    repo = make_repo(plan, enrolled=["box/user", "pad/user"], files=["token.age"], manifest=manifest)
    assert repo.state("token.age") == "stale"


def test_files_are_the_declared_ones_and_those_on_disk(make_repo):
    repo = make_repo({"box": {"user": [secret("declared.age")]}}, files=["on-disk.age", "fixtures/sealed.age"])
    assert repo.files() == ["declared.age", "on-disk.age"]


def test_on_disk_leaves_out_what_the_plan_ignores(tmp_path, monkeypatch):
    """The real listing, which make_repo replaces: git's, minus the fixtures and what is deleted but not staged."""
    repo = Repo(tmp_path)
    repo.plan = cast(Plan, {"ignore": ["fixtures"]})  # the one key files() reads
    for file in ("app/token.age", "fixtures/sealed.age"):
        (tmp_path / file).parent.mkdir(parents=True)
        (tmp_path / file).touch()
    listing = argparse.Namespace(stdout="app/token.age\0fixtures/sealed.age\0gone.age\0")
    monkeypatch.setattr("age_secrets.subprocess.run", lambda *_, **__: listing)
    assert repo.on_disk() == {"app/token.age"}


def test_check_fails_while_a_declaring_host_is_not_enrolled(make_repo):
    plan = {"box": {"user": [secret("token.age")]}}
    repo = make_repo(plan, files=["token.age"], manifest={digest(): recorded()})
    with pytest.raises(Fail, match="box/user: not enrolled"):
        cmd_check(repo, argparse.Namespace())


def test_check_names_every_file_that_is_not_ok(make_repo):
    plan = {"box": {"user": [secret("token.age"), secret("unwritten.age")]}}
    repo = make_repo(plan, enrolled=["box/user"], files=["token.age", "stray.age"])
    with pytest.raises(Fail) as stop:
        cmd_check(repo, argparse.Namespace())
    message = str(stop.value)
    assert "token: its readers changed" in message
    assert "unwritten: declared but never written" in message
    assert "stray.age: nothing declares it" in message


def test_check_passes_when_every_file_is_ok_and_every_reader_enrolled(make_repo, capsys):
    plan = {"box": {"user": [secret("token.age")]}}
    repo = make_repo(plan, enrolled=["box/user"], files=["token.age"], manifest={digest(): recorded("box/user")})
    cmd_check(repo, argparse.Namespace())
    assert capsys.readouterr().out == ""


def test_list_is_the_catalogue(make_repo, capsys):
    plan = {"box": {"user": [secret("token.age")]}}
    repo = make_repo(
        plan, enrolled=["box/user"], files=["token.age", "stray.age"], manifest={digest(): recorded("box/user")}
    )
    cmd_list(repo, argparse.Namespace())
    assert capsys.readouterr().out.splitlines() == [
        "STATE       NAME       WHAT     ISSUER  ROLL            HOSTS",
        "undeclared  stray.age  -        -       -               the masters only",
        "ok          token      A token  -       manual, shared  box",
    ]


def test_declared_refuses_two_descriptions_for_one_file(make_repo):
    repo = make_repo(
        {"box": {"user": [secret("token.age")]}, "pad": {"user": [secret("token.age", description="Another")]}}
    )
    with pytest.raises(Fail, match="different `description`"):
        _ = repo.declared


def test_save_keeps_the_entries_of_the_files_that_exist_and_names_them(make_repo, monkeypatch):
    plan = {"box": {"user": [secret("app/token.age")]}}
    manifest = {digest(): recorded("box/user", name="old-label"), digest("gone"): recorded(name="gone")}
    repo = make_repo(plan, enrolled=["box/user"], files=["app/token.age"], manifest=manifest)
    staged = []
    monkeypatch.setattr("age_secrets.subprocess.run", lambda command, **_: staged.append(command))
    repo.save()
    assert json.loads((repo.root / "manifest.json").read_text()) == {digest(): recorded("box/user", name="token")}
    assert staged == [["git", "add", "--", "manifest.json", "app/token.age"]]


def test_rotate_refuses_a_secret_without_a_template(make_repo):
    repo = make_repo({"box": {"user": [secret("passphrase.age")]}}, enrolled=["box/user"], files=["passphrase.age"])
    with pytest.raises(Fail, match="declares no `generate`"):
        cmd_rotate(repo, argparse.Namespace(secrets=["passphrase"]))
    assert (repo.root / "passphrase.age").read_text() == CIPHERTEXT


def test_encrypt_refuses_a_classic_recipient(make_repo):
    repo = make_repo({"box": {"user": [secret("token.age")]}})
    pub = repo.root / "keys" / "box" / "user.pub"
    pub.parent.mkdir(parents=True)
    pub.write_text("age1classicx25519\n")
    with pytest.raises(Fail, match="not post-quantum.*box/user"):
        repo.encrypt("token.age", b"value")
    assert not (repo.root / "token.age").exists()


def test_render_gives_each_placeholder_its_own_value():
    first, second = render("a={password}\nb={password}\n").decode().splitlines()
    assert first.startswith("a=") and second.startswith("b=")
    assert first[2:] != second[2:]
    assert all(len(value) == 48 and value.isalnum() for value in (first[2:], second[2:]))


def test_render_key32_is_32_letters_and_digits():
    value = render("{key32}").decode()
    assert len(value) == 32 and value.isalnum()


def test_manifest_is_the_one_the_nix_module_accepts():
    """The VM test's manifest is what modules/base/secrets/_lib.nix reads: each file's sha256, and its readers' fingerprints."""
    manifest = json.loads((FIXTURES / "manifest.json").read_text())
    files = {hashlib.sha256(path.read_bytes()).hexdigest(): path for path in FIXTURES.rglob("*.age")}
    assert set(manifest) == set(files)
    assert {reader for entry in manifest.values() for reader in entry["readers"]} == {"vmtest/system", "vmtest/user"}
    for entry in manifest.values():
        for reader, value in entry["readers"].items():
            assert value == fingerprint(read_recipient(FIXTURES / "hosts" / f"{reader}.pub")), entry["name"]


def test_rekey_noop_does_not_save(make_repo, monkeypatch, capsys):
    plan = {"box": {"user": [secret("token.age")]}}
    repo = make_repo(plan, enrolled=["box/user"], files=["token.age"], manifest={digest(): recorded("box/user")})
    monkeypatch.setattr(repo, "save", lambda: pytest.fail("save() should not run when nothing is stale"))
    cmd_rekey(repo, argparse.Namespace())
    assert "Nothing to rekey." in capsys.readouterr().err


def test_read_recipient_strips_comments(tmp_path):
    pub = tmp_path / "key.pub"
    pub.write_text("# comment\n\n  age1pq1example  \n# trailing\n")
    assert read_recipient(pub) == "age1pq1example"
