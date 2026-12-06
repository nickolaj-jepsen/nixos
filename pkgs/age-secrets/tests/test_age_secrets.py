"""Who can read what: what `Repo` decides from the plan, the keys on disk and the manifest.

Nothing here runs age, nix or git. The plan is handed in where `nix eval` would supply it.
"""

import argparse
import json
import os
from pathlib import Path

import pytest

from age_secrets import Fail, Repo, cmd_rotate, cmd_status, fingerprint, read_recipient, render

MASTER = "age1pq1master"
FIXTURES = Path(os.environ.get("AGE_SECRETS_FIXTURES") or Path(__file__).parents[3] / "modules/base/secrets/_test")


def recipient(reader):
    return f"age1pq1{reader.replace('/', '')}"


def reader(*files, generate=None):
    return {"identity": "/etc/age/x.identity", "secrets": [{"file": file, "generate": generate} for file in files]}


@pytest.fixture
def make_repo(tmp_path, monkeypatch):
    """A repository root holding one master, the given enrolled readers, files and manifest."""
    secrets = tmp_path / "secrets"
    (secrets / "masters").mkdir(parents=True)
    (secrets / "masters" / "yubikey.pub").write_text(f"{MASTER}\n")
    monkeypatch.chdir(tmp_path)

    def make(plan, enrolled=(), files=(), manifest=None):
        for name in enrolled:
            pub = secrets / "hosts" / f"{name}.pub"
            pub.parent.mkdir(parents=True, exist_ok=True)
            pub.write_text(f"{recipient(name)}\n")
        for file in files:
            (secrets / file).parent.mkdir(parents=True, exist_ok=True)
            (secrets / file).write_text("ciphertext")
        if manifest is not None:
            (secrets / "manifest.json").write_text(json.dumps(manifest))
        repo = Repo()
        repo.hosts = {host: {"username": "user", "readers": readers} for host, readers in plan.items()}
        return repo

    return make


def entry(*readers):
    """The manifest entry of a file encrypted to the master and these readers."""
    return {"master/yubikey": fingerprint(MASTER)} | {name: fingerprint(recipient(name)) for name in readers}


def test_rel_names_a_file_relative_to_secrets(make_repo):
    repo = make_repo({})
    assert repo.rel("secrets/hosts/box/token.age") == "hosts/box/token.age"
    assert repo.rel(str(Path.cwd() / "secrets" / "token.age")) == "token.age"


@pytest.mark.parametrize("arg", ["secrets/token.txt", "token.age", "secrets/../token.age"])
def test_rel_refuses_anything_but_an_age_file_under_secrets(make_repo, arg):
    with pytest.raises(Fail):
        make_repo({}).rel(arg)


def test_declared_gathers_every_half_of_every_host(make_repo):
    repo = make_repo(
        {
            "box": {"system": reader("shared.age"), "user": reader("shared.age", "mine.age")},
            "pad": {"user": reader("shared.age")},
        }
    )
    assert {file: found["readers"] for file, found in repo.declared.items()} == {
        "shared.age": {"box/system", "box/user", "pad/user"},
        "mine.age": {"box/user"},
    }


def test_declared_refuses_two_templates_for_one_file(make_repo):
    repo = make_repo(
        {
            "box": {"user": reader("token.age", generate="{password}")},
            "pad": {"user": reader("token.age", generate="key={password}")},
        }
    )
    with pytest.raises(Fail, match="two different"):
        _ = repo.declared


def test_recipients_are_the_masters_and_the_enrolled_hosts_that_declare_the_file(make_repo):
    repo = make_repo(
        {
            "box": {"system": reader("token.age"), "user": reader("other.age")},
            "pad": {"user": reader("token.age")},
        },
        enrolled=["box/system", "box/user"],
    )
    assert repo.recipients("token.age") == {"master/yubikey": MASTER, "box/system": recipient("box/system")}
    assert repo.unenrolled() == ["pad/user"]


def test_recipients_of_an_undeclared_file_are_the_masters_only(make_repo):
    repo = make_repo({"box": {"user": reader("token.age")}}, enrolled=["box/user"])
    assert repo.recipients("luks-password.age") == {"master/yubikey": MASTER}


def test_recipients_need_a_master(make_repo):
    repo = make_repo({})
    (Path.cwd() / "secrets" / "masters" / "yubikey.pub").unlink()
    with pytest.raises(Fail, match="no master recipients"):
        repo.recipients("token.age")


def test_read_recipient_skips_the_comments_age_plugin_yubikey_writes(tmp_path):
    pub = tmp_path / "key.pub"
    pub.write_text("#       Serial: 1, Slot: 1\n#    Recipient: age1tagpq1abc\n\nage1tagpq1abc\n")
    assert read_recipient(pub) == "age1tagpq1abc"


def test_state_is_ok_when_the_manifest_lists_exactly_the_recipients(make_repo):
    plan = {"box": {"user": reader("token.age")}}
    repo = make_repo(plan, enrolled=["box/user"], files=["token.age"], manifest={"token.age": entry("box/user")})
    assert repo.state("token.age") == "ok"


def test_state_is_missing_until_the_file_is_written(make_repo):
    repo = make_repo({"box": {"user": reader("token.age")}}, enrolled=["box/user"])
    assert repo.state("token.age") == "missing"


@pytest.mark.parametrize(
    "manifest",
    [
        {},  # never recorded
        {"token.age": entry()},  # written before box declared it
        {"token.age": entry("box/user", "pad/user")},  # pad no longer declares it
        {"token.age": entry("box/user") | {"master/yubikey": fingerprint("age1pq1old")}},  # the master was replaced
    ],
)
def test_state_is_stale_when_the_manifest_differs_from_the_recipients(make_repo, manifest):
    plan = {"box": {"user": reader("token.age")}, "pad": {"user": reader()}}
    repo = make_repo(plan, enrolled=["box/user", "pad/user"], files=["token.age"], manifest=manifest)
    assert repo.state("token.age") == "stale"


def test_files_are_the_declared_ones_and_those_on_disk_but_not_a_passphrase_sealed_one(make_repo):
    repo = make_repo({"box": {"user": reader("declared.age")}}, files=["on-disk.age"])
    (Path.cwd() / "secrets" / "by-hand.age").write_bytes(b"age-encryption.org/v1\n-> scrypt abc 18\n")
    assert repo.files() == ["declared.age", "on-disk.age"]


def test_status_fails_while_a_declaring_host_is_not_enrolled(make_repo, capsys):
    plan = {"box": {"user": reader("token.age")}}
    repo = make_repo(plan, files=["token.age"], manifest={"token.age": entry()})
    with pytest.raises(SystemExit) as stop:
        cmd_status(repo, argparse.Namespace())
    assert stop.value.code == 1
    assert "not enrolled: box/user" in capsys.readouterr().out


def test_status_passes_when_every_file_is_ok_and_every_reader_enrolled(make_repo, capsys):
    plan = {"box": {"user": reader("token.age")}}
    repo = make_repo(plan, enrolled=["box/user"], files=["token.age"], manifest={"token.age": entry("box/user")})
    cmd_status(repo, argparse.Namespace())
    assert capsys.readouterr().out.split() == ["ok", "token.age", "box"]


def test_rotate_refuses_a_secret_without_a_template(make_repo):
    repo = make_repo({"box": {"user": reader("passphrase.age")}}, enrolled=["box/user"], files=["passphrase.age"])
    with pytest.raises(Fail, match="declares no `generate`"):
        cmd_rotate(repo, argparse.Namespace(files=["secrets/passphrase.age"]))
    assert (Path.cwd() / "secrets" / "passphrase.age").read_text() == "ciphertext"


def test_encrypt_refuses_a_classic_recipient(make_repo):
    repo = make_repo({"box": {"user": reader("token.age")}})
    pub = Path.cwd() / "secrets" / "hosts" / "box" / "user.pub"
    pub.parent.mkdir(parents=True)
    pub.write_text("age1classicx25519\n")
    with pytest.raises(Fail, match="not post-quantum.*box/user"):
        repo.encrypt("token.age", b"value")
    assert not (Path.cwd() / "secrets" / "token.age").exists()


def test_render_gives_each_placeholder_its_own_value():
    first, second = render("a={password}\nb={password}\n").decode().splitlines()
    assert first.startswith("a=") and second.startswith("b=")
    assert first[2:] != second[2:]
    assert all(len(value) == 48 and value.isalnum() for value in (first[2:], second[2:]))


def test_fingerprint_is_the_one_the_nix_module_accepts():
    """The VM test's manifest is what modules/base/secrets/_lib.nix compares its own fingerprint to."""
    manifest = json.loads((FIXTURES / "manifest.json").read_text())
    readers = {name for file in manifest.values() for name in file}
    assert readers == {"vmtest/system", "vmtest/user"}
    for file, recorded in manifest.items():
        for name, value in recorded.items():
            assert value == fingerprint(read_recipient(FIXTURES / "hosts" / f"{name}.pub")), file
