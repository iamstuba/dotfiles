"""Exercise setup-gcloud and the gcloud launcher offline in disposable homes."""

import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
VALID_SHA_A = "a" * 64
VALID_SHA_B = "b" * 64
VALID_SHA_C = "c" * 64
VALID_SHA_D = "d" * 64
OLD_DATE = (datetime.datetime.now(datetime.timezone.utc).date() - datetime.timedelta(days=10)).isoformat()
RECENT_DATE = (datetime.datetime.now(datetime.timezone.utc).date() - datetime.timedelta(days=6)).isoformat()


def make_pin(version="596.0.1", publisher_sha256=VALID_SHA_A, versioned_sha256=VALID_SHA_B, **overrides):
    pin = {
        "version": version,
        "platform": "darwin-arm",
        "release_date": OLD_DATE,
        "url": f"https://storage.googleapis.com/cloud-sdk-release/google-cloud-cli-{version}-darwin-arm.tar.gz",
        "publisher_sha256": publisher_sha256,
        "versioned_sha256": versioned_sha256,
    }
    pin.update(overrides)
    return pin


STUB_MISE_PY = r'''#!/usr/bin/python3 -IB
import json
import os
from pathlib import Path
import stat
import sys

state_dir = Path(os.environ["STUB_STATE"])
cfg = json.loads((state_dir / "config.json").read_text())
log_path = state_dir / "calls.jsonl"

args = sys.argv[1:]
entry = {"args": args}

if args[:2] == ["where", "python@3.14"]:
    with log_path.open("a") as f:
        f.write(json.dumps(entry) + "\n")
    py_dir = cfg.get("python_dir")
    if not py_dir:
        sys.stderr.write("mise ERROR python@3.14 is not installed\n")
        sys.exit(1)
    print(py_dir)
    sys.exit(0)

if args[:2] == ["install-into", "--yes"] and len(args) == 4:
    spec, stage_str = args[2], args[3]
    stage = Path(stage_str)
    home = Path(os.environ["HOME"]).resolve()
    sdk_root = (home / ".local/share/gcloud").resolve()
    entry["stage_exists"] = stage.is_dir()
    entry["stage_empty"] = stage.is_dir() and not any(stage.iterdir())
    entry["stage_under_sdk_root"] = stage.resolve().is_relative_to(sdk_root)
    entry["stage_is_current"] = stage.resolve() == (sdk_root / "current")
    entry["stage_in_versions"] = stage.resolve().is_relative_to(sdk_root / "versions")
    with log_path.open("a") as f:
        f.write(json.dumps(entry) + "\n")

    mode = cfg.get("install_mode", "ok")
    if mode == "checksum_fail":
        sys.stderr.write("mise ERROR Checksum mismatch for http:gcloud\n")
        sys.exit(1)
    if mode == "tls_fail":
        sys.stderr.write("mise ERROR TLS certificate verify failed\n")
        sys.exit(1)

    version = spec.rsplit("@", 1)[-1]
    staged_version = cfg.get("staged_version", version)
    stage.mkdir(parents=True, exist_ok=True)
    if staged_version is not None:
        (stage / "VERSION").write_text(f"{staged_version}\n")
    bin_dir = stage / "bin"
    bin_dir.mkdir(exist_ok=True)
    for extra in ("bq", "gsutil"):
        p = bin_dir / extra
        p.write_text("#!/bin/sh\necho extra\n")
        p.chmod(0o755)
    if cfg.get("include_gcloud", True):
        launch_exit = cfg.get("launch_exit", 0)
        launch_log = state_dir / "launch.jsonl"
        gcloud = bin_dir / "gcloud"
        gcloud.write_text(
            "#!/usr/bin/python3 -IB\n"
            "import json, os, pathlib, sys\n"
            f"log = pathlib.Path({str(launch_log)!r})\n"
            "cfg_dir = os.environ.get('CLOUDSDK_CONFIG', '')\n"
            "entry = {\n"
            "  'argv': sys.argv[1:],\n"
            "  'python': os.environ.get('CLOUDSDK_PYTHON'),\n"
            "  'config': cfg_dir,\n"
            "  'config_empty': bool(cfg_dir) and pathlib.Path(cfg_dir).is_dir() and not any(pathlib.Path(cfg_dir).iterdir()),\n"
            "  'disable_usage': os.environ.get('CLOUDSDK_CORE_DISABLE_USAGE_REPORTING'),\n"
            "  'disable_surveys': os.environ.get('CLOUDSDK_SURVEY_DISABLE_PROMPTS'),\n"
            "  'disable_update': os.environ.get('CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK'),\n"
            f"  'version': {staged_version!r},\n"
            "}\n"
            "with log.open('a') as f:\n"
            "  f.write(json.dumps(entry) + '\\n')\n"
            f"if {launch_exit} != 0:\n"
            "  sys.stderr.write('simulated gcloud launch failure\\n')\n"
            f"  sys.exit({launch_exit})\n"
            f"print('Google Cloud SDK ' + {str(staged_version)!r})\n"
        )
        gcloud.chmod(0o755)
    if cfg.get("lock_versions_dir"):
        (sdk_root / "versions").chmod(0o555)
    sys.exit(0)

with log_path.open("a") as f:
    f.write(json.dumps(entry) + "\n")
sys.stderr.write(f"unexpected mise invocation: {args}\n")
sys.exit(99)
'''


class Fixture:
    def __init__(self, tmp, with_python=True):
        self.tmp = Path(tmp)
        self.home = self.tmp / "home"
        self.repo = self.tmp / "repo"
        self.stubs = self.tmp / "stubs"
        self.state = self.tmp / "state"
        self.sdk_root = self.home / ".local/share/gcloud"
        for d in (self.home / ".local/bin", self.repo / "bin", self.repo / "config", self.stubs, self.state):
            d.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / "bin/setup-gcloud", self.repo / "bin/setup-gcloud")

        self.py_dir = self.tmp / "python-3.14.8"
        (self.py_dir / "bin").mkdir(parents=True)
        self.py_bin = self.py_dir / "bin/python3"
        self.py_bin.write_text("#!/bin/sh\nexec /usr/bin/python3 -IB \"$@\"\n")
        self.py_bin.chmod(0o755)

        stub_mise = self.stubs / "mise"
        stub_mise.write_text(STUB_MISE_PY)
        stub_mise.chmod(0o755)

        self.set_stub_config(python_dir=str(self.py_dir) if with_python else None)

    def set_stub_config(self, **kwargs):
        cfg_path = self.state / "config.json"
        cfg = json.loads(cfg_path.read_text()) if cfg_path.exists() else {}
        cfg.update(kwargs)
        cfg_path.write_text(json.dumps(cfg))

    def write_pin(self, payload):
        (self.repo / "config/gcloud.json").write_text(json.dumps(payload, indent=2) + "\n")

    def env(self, extra_path=""):
        path_parts = [p for p in (extra_path, str(self.home / ".local/bin"), str(self.stubs), "/usr/bin", "/bin") if p]
        return {
            "HOME": str(self.home),
            "PATH": ":".join(path_parts),
            "DOTFILES": str(self.repo),
            "STUB_STATE": str(self.state),
        }

    def run_setup(self, *args, extra_path=""):
        return subprocess.run(
            ["/usr/bin/python3", "-IB", str(self.repo / "bin/setup-gcloud"), *args],
            env=self.env(extra_path=extra_path),
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )

    def mise_calls(self):
        log_path = self.state / "calls.jsonl"
        if not log_path.exists():
            return []
        return [json.loads(line) for line in log_path.read_text().splitlines() if line]

    def clear_logs(self):
        for name in ("calls.jsonl", "launch.jsonl"):
            p = self.state / name
            if p.exists():
                p.unlink()

    def launch_calls(self):
        log_path = self.state / "launch.jsonl"
        if not log_path.exists():
            return []
        return [json.loads(line) for line in log_path.read_text().splitlines() if line]


def test_real_pin_file():
    pin_path = ROOT / "config/gcloud.json"
    assert pin_path.is_file(), "config/gcloud.json is missing"
    data = json.loads(pin_path.read_text())
    assert set(data.keys()) == {
        "version",
        "platform",
        "release_date",
        "url",
        "publisher_sha256",
        "versioned_sha256",
    }
    assert data["version"] == "596.0.1"
    assert data["platform"] == "darwin-arm"
    assert data["release_date"] == "2026-12-18"
    assert data["url"].startswith("https://")
    assert len(data["publisher_sha256"]) == 64
    assert len(data["versioned_sha256"]) == 64


def test_pin_validation_rejections():
    with tempfile.TemporaryDirectory() as td:
        fx = Fixture(td)

        # Missing pin file
        res = fx.run_setup()
        assert res.returncode != 0 and "pin" in res.stdout.lower(), res.stdout
        assert fx.mise_calls() == [], f"mise called despite missing pin: {fx.mise_calls()}"

        cases = [
            ("missing field", {k: v for k, v in make_pin().items() if k != "publisher_sha256"}),
            ("invalid publisher sha256", make_pin(publisher_sha256="not-a-sha")),
            ("uppercase sha256", make_pin(versioned_sha256="A" * 64)),
            ("short sha256", make_pin(versioned_sha256="a" * 63)),
            ("floating latest version", make_pin(version="latest")),
            ("non-https url", make_pin(url="http://storage.googleapis.com/cloud-sdk-release/foo.tar.gz")),
            ("release under 7 days", make_pin(release_date=RECENT_DATE)),
            ("malformed release date", make_pin(release_date="2026/12/18")),
            ("wrong platform", make_pin(platform="linux-x86_64")),
        ]
        for label, payload in cases:
            fx.write_pin(payload)
            res = fx.run_setup()
            assert res.returncode != 0, f"{label}: expected failure, got {res.stdout}"
            assert "pin" in res.stdout.lower(), f"{label}: missing step name in {res.stdout}"
            assert fx.mise_calls() == [], f"{label}: mise called despite invalid pin: {fx.mise_calls()}"


def test_first_install_and_staging():
    with tempfile.TemporaryDirectory() as td:
        fx = Fixture(td)
        pin = make_pin("596.0.1")
        fx.write_pin(pin)

        res = fx.run_setup()
        assert res.returncode == 0, res.stdout

        installs = [c for c in fx.mise_calls() if c["args"][:2] == ["install-into", "--yes"]]
        assert len(installs) == 1, installs
        call = installs[0]
        expected_spec = (
            f"http:gcloud[url={pin['url']},checksum=sha256:{pin['versioned_sha256']}]@596.0.1"
        )
        assert call["args"][2] == expected_spec, call["args"]
        assert call["stage_exists"] and call["stage_empty"], call
        assert call["stage_under_sdk_root"], call
        assert not call["stage_is_current"] and not call["stage_in_versions"], call

        current = fx.sdk_root / "current"
        assert current.is_symlink()
        assert current.resolve() == (fx.sdk_root / "versions/596.0.1").resolve()
        assert (current / "VERSION").read_text().strip() == "596.0.1"

        # Staging directory cleaned up
        leftover_stage = [p for p in fx.sdk_root.iterdir() if p.name.startswith(".stage-")]
        assert leftover_stage == [], leftover_stage

        # Launch check ran with mise's Python 3.14 and an empty temp CLOUDSDK_CONFIG
        launches = fx.launch_calls()
        assert len(launches) == 1, launches
        assert launches[0]["argv"] == ["version"]
        assert launches[0]["python"] == str(fx.py_bin)
        assert launches[0]["config_empty"] is True
        assert not Path(launches[0]["config"]).exists(), "temp CLOUDSDK_CONFIG was not cleaned up"


def test_ensure_upgrade_and_rollback():
    with tempfile.TemporaryDirectory() as td:
        fx = Fixture(td)
        fx.write_pin(make_pin("596.0.1", VALID_SHA_A, VALID_SHA_B))

        # Initial install
        res = fx.run_setup()
        assert res.returncode == 0, res.stdout
        assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.1").resolve()

        # Rollback with only one version fails clearly and leaves current untouched
        res = fx.run_setup("--rollback")
        assert res.returncode != 0 and "rollback" in res.stdout.lower(), res.stdout
        assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.1").resolve()

        # Advance pin to 596.0.2; ensure mode (bootstrap rerun) does NOT upgrade
        fx.write_pin(make_pin("596.0.2", VALID_SHA_C, VALID_SHA_D))
        fx.clear_logs()
        res = fx.run_setup()
        assert res.returncode == 0, res.stdout
        installs = [c for c in fx.mise_calls() if c["args"][:2] == ["install-into", "--yes"]]
        assert installs == [], f"ensure mode should not upgrade: {installs}"
        assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.1").resolve()
        assert len(fx.launch_calls()) == 1

        # --upgrade installs 596.0.2, switches current atomically, retains 596.0.1
        fx.clear_logs()
        res = fx.run_setup("--upgrade")
        assert res.returncode == 0, res.stdout
        installs = [c for c in fx.mise_calls() if c["args"][:2] == ["install-into", "--yes"]]
        assert len(installs) == 1 and installs[0]["args"][2].endswith("@596.0.2"), installs
        assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.2").resolve()
        assert (fx.sdk_root / "versions/596.0.1/VERSION").read_text().strip() == "596.0.1"

        # --upgrade rerun at same version does not reinstall
        fx.clear_logs()
        res = fx.run_setup("--upgrade")
        assert res.returncode == 0, res.stdout
        installs = [c for c in fx.mise_calls() if c["args"][:2] == ["install-into", "--yes"]]
        assert installs == [], f"upgrade rerun should not reinstall: {installs}"
        assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.2").resolve()

        # --rollback restores 596.0.1
        fx.clear_logs()
        res = fx.run_setup("--rollback")
        assert res.returncode == 0, res.stdout
        installs = [c for c in fx.mise_calls() if c["args"][:2] == ["install-into", "--yes"]]
        assert installs == [], f"rollback should not download: {installs}"
        assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.1").resolve()


def test_failure_modes_and_retry():
    # First-install failures must leave no current link, clean up staging, and succeed on retry.
    first_install_cases = [
        ("tls", {"install_mode": "tls_fail"}),
        ("checksum", {"install_mode": "checksum_fail"}),
        ("version", {"staged_version": "595.0.0"}),
        ("launch", {"include_gcloud": False}),
        ("launch", {"launch_exit": 1}),
        ("python", {"python_dir": None}),
        ("staging", {"lock_versions_dir": True}),
    ]
    for expected_step, overrides in first_install_cases:
        with tempfile.TemporaryDirectory() as td:
            fx = Fixture(td)
            fx.write_pin(make_pin("596.0.1"))
            fx.set_stub_config(**overrides)

            res = fx.run_setup()
            assert res.returncode != 0, f"first-install {expected_step}: expected failure"
            assert f"setup-gcloud: {expected_step}:" in res.stdout, (
                f"first-install {expected_step}: wrong error output: {res.stdout}"
            )
            assert not os.path.lexists(fx.sdk_root / "current"), (
                f"first-install {expected_step}: current should be absent"
            )
            if fx.sdk_root.exists():
                leftover = [p for p in fx.sdk_root.iterdir() if p.name.startswith(".stage-")]
                assert leftover == [], f"first-install {expected_step}: leftover stage {leftover}"

            # Retry after fixing the failure condition
            if (fx.sdk_root / "versions").exists():
                (fx.sdk_root / "versions").chmod(0o755)
            fx.set_stub_config(
                python_dir=str(fx.py_dir),
                install_mode="ok",
                staged_version="596.0.1",
                include_gcloud=True,
                launch_exit=0,
                lock_versions_dir=False,
            )
            res = fx.run_setup()
            assert res.returncode == 0, f"first-install retry after {expected_step}: {res.stdout}"
            assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.1").resolve()

    # Upgrade failures must leave current pointing at 596.0.1 and succeed on retry.
    for expected_step, overrides in first_install_cases:
        with tempfile.TemporaryDirectory() as td:
            fx = Fixture(td)
            fx.write_pin(make_pin("596.0.1", VALID_SHA_A, VALID_SHA_B))
            res = fx.run_setup()
            assert res.returncode == 0, res.stdout
            before_target = (fx.sdk_root / "current").resolve()

            fx.write_pin(make_pin("596.0.2", VALID_SHA_C, VALID_SHA_D))
            fx.set_stub_config(**overrides)
            res = fx.run_setup("--upgrade")
            assert res.returncode != 0, f"upgrade {expected_step}: expected failure"
            assert f"setup-gcloud: {expected_step}:" in res.stdout, (
                f"upgrade {expected_step}: wrong error output: {res.stdout}"
            )
            assert (fx.sdk_root / "current").resolve() == before_target, (
                f"upgrade {expected_step}: current link changed"
            )
            leftover = [p for p in fx.sdk_root.iterdir() if p.name.startswith(".stage-")]
            assert leftover == [], f"upgrade {expected_step}: leftover stage {leftover}"

            if (fx.sdk_root / "versions").exists():
                (fx.sdk_root / "versions").chmod(0o755)
            fx.set_stub_config(
                python_dir=str(fx.py_dir),
                install_mode="ok",
                staged_version="596.0.2",
                include_gcloud=True,
                launch_exit=0,
                lock_versions_dir=False,
            )
            res = fx.run_setup("--upgrade")
            assert res.returncode == 0, f"upgrade retry after {expected_step}: {res.stdout}"
            assert (fx.sdk_root / "current").resolve() == (fx.sdk_root / "versions/596.0.2").resolve()


def test_incomplete_remnant_replaced_not_adopted():
    with tempfile.TemporaryDirectory() as td:
        fx = Fixture(td)
        # First install with a pre-existing incomplete versions/596.0.1 remnant
        remnant = fx.sdk_root / "versions/596.0.1"
        remnant.mkdir(parents=True)
        (remnant / "VERSION").write_text("596.0.1\n")
        (remnant / "incomplete-marker").write_text("leftover\n")

        fx.write_pin(make_pin("596.0.1", VALID_SHA_A, VALID_SHA_B))
        res = fx.run_setup()
        assert res.returncode == 0, res.stdout
        assert (fx.sdk_root / "current").resolve() == remnant.resolve()
        assert not (remnant / "incomplete-marker").exists(), "incomplete first-install remnant was adopted"

        # Upgrade with a pre-existing incomplete versions/596.0.2 remnant
        remnant2 = fx.sdk_root / "versions/596.0.2"
        remnant2.mkdir(parents=True)
        (remnant2 / "incomplete-marker").write_text("leftover\n")

        fx.write_pin(make_pin("596.0.2", VALID_SHA_C, VALID_SHA_D))
        res = fx.run_setup("--upgrade")
        assert res.returncode == 0, res.stdout
        assert (fx.sdk_root / "current").resolve() == remnant2.resolve()
        assert not (remnant2 / "incomplete-marker").exists(), "incomplete upgrade remnant was adopted"


def test_shadowing_detection():
    with tempfile.TemporaryDirectory() as td:
        fx = Fixture(td)
        fx.write_pin(make_pin("596.0.1", VALID_SHA_A, VALID_SHA_B))
        shadow_dir = fx.tmp / "shadow"
        shadow_dir.mkdir()
        shadow_bin = shadow_dir / "gcloud"
        shadow_bin.write_text("#!/bin/sh\necho shadow\n")
        shadow_bin.chmod(0o755)

        # First install fails on shadowing and leaves no current link
        res = fx.run_setup(extra_path=str(shadow_dir))
        assert res.returncode != 0 and "setup-gcloud: shadowing:" in res.stdout, res.stdout
        assert not os.path.lexists(fx.sdk_root / "current")

        # Install succeeds without shadowing
        res = fx.run_setup()
        assert res.returncode == 0, res.stdout

        # Ensure mode rerun detects shadowing
        res = fx.run_setup(extra_path=str(shadow_dir))
        assert res.returncode != 0 and "setup-gcloud: shadowing:" in res.stdout, res.stdout

        # Upgrade mode already-at-pin detects shadowing
        res = fx.run_setup("--upgrade", extra_path=str(shadow_dir))
        assert res.returncode != 0 and "setup-gcloud: shadowing:" in res.stdout, res.stdout


def test_launcher_and_project_python():
    real_mise = os.environ.get("REAL_MISE") or shutil.which("mise")
    assert real_mise and Path(real_mise).is_file(), f"mise not found: {real_mise}"
    launcher_src = ROOT / "home/.local/bin/gcloud"
    assert launcher_src.is_file() and os.access(launcher_src, os.X_OK), "home/.local/bin/gcloud missing or not executable"

    # home/.local/bin exposes only gcloud, never bq or gsutil
    exposed = sorted(p.name for p in (ROOT / "home/.local/bin").iterdir())
    assert exposed == ["gcloud"], f"unexpected binaries in home/.local/bin: {exposed}"

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td).resolve()
        home = tmp / "home"
        project = tmp / "project"
        mise_dir = tmp / "mise-bin"
        installs = home / ".local/share/mise/installs"
        local_bin = home / ".local/bin"
        for d in (
            home / ".config/mise",
            project,
            mise_dir,
            local_bin,
            installs / "python/3.14.8/bin",
            installs / "python/3.12.0/bin",
            home / ".local/share/gcloud/versions/596.0.1/bin",
        ):
            d.mkdir(parents=True, exist_ok=True)

        shutil.copy(ROOT / "config/mise/config.toml", home / ".config/mise/config.toml")
        (mise_dir / "mise").symlink_to(real_mise)
        (local_bin / "gcloud").symlink_to(launcher_src)

        py314 = installs / "python/3.14.8/bin/python3"
        py312 = installs / "python/3.12.0/bin/python3"
        for p, label in ((py314, "3.14.8"), (py312, "3.12.0")):
            p.write_text(f"#!/bin/sh\necho python-{label}\n")
            p.chmod(0o755)
        (installs / "python/3.12.0/bin/python").symlink_to("python3")
        (installs / "python/3.14.8/bin/python").symlink_to("python3")

        sdk_dir = home / ".local/share/gcloud/versions/596.0.1"
        (sdk_dir / "VERSION").write_text("596.0.1\n")
        for extra in ("bq", "gsutil"):
            eb = sdk_dir / "bin" / extra
            eb.write_text("#!/bin/sh\necho extra\n")
            eb.chmod(0o755)
        sdk_gcloud = sdk_dir / "bin/gcloud"
        sdk_gcloud.write_text(
            "#!/bin/sh\n"
            'printf "CLOUDSDK_PYTHON=%s\\nARGS=%s\\n" "${CLOUDSDK_PYTHON:-}" "$*"\n'
        )
        sdk_gcloud.chmod(0o755)

        (project / "mise.toml").write_text('[tools]\npython = "3.12.0"\n')

        base_env = {
            "HOME": str(home),
            "PATH": f"{local_bin}:{mise_dir}:/usr/bin:/bin",
            "TERM": "xterm-256color",
            "MISE_DATA_DIR": str(home / ".local/share/mise"),
            "MISE_CEILING_PATHS": str(tmp),
            "MISE_TRUSTED_CONFIG_PATHS": str(project),
            "MISE_OFFLINE": "1",
            "MISE_AUTO_INSTALL": "false",
            "MISE_TASK_RUN_AUTO_INSTALL": "false",
        }

        # Missing active SDK fails clearly
        res = subprocess.run(
            [str(local_bin / "gcloud"), "version"],
            cwd=project,
            env=base_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        assert res.returncode != 0 and "active SDK" in res.stdout, res.stdout

        # Activate SDK
        (home / ".local/share/gcloud/current").symlink_to("versions/596.0.1")

        # Inside a project pinning Python 3.12.0, gcloud uses mise's Python 3.14 while
        # the project's interpreter remains 3.12.0
        proj_py = subprocess.run(
            [real_mise, "where", "python"],
            cwd=project,
            env=base_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=True,
        ).stdout.strip()
        assert Path(proj_py).resolve() == (installs / "python/3.12.0").resolve(), proj_py

        res = subprocess.run(
            ["gcloud", "version", "--format=json"],
            cwd=project,
            env=base_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        assert res.returncode == 0, res.stdout
        assert f"CLOUDSDK_PYTHON={py314}" in res.stdout, res.stdout
        assert "ARGS=version --format=json" in res.stdout, res.stdout

        # Project interpreter stayed unchanged
        proj_py_after = subprocess.run(
            [real_mise, "where", "python"],
            cwd=project,
            env=base_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=True,
        ).stdout.strip()
        assert Path(proj_py_after).resolve() == (installs / "python/3.12.0").resolve(), proj_py_after

        # Only gcloud is on PATH from ~/.local/bin; neither bq nor gsutil appears there
        assert not (local_bin / "bq").exists() and not (local_bin / "gsutil").exists()

        # Real setup-gcloud accepts ~/.local/bin/gcloud itself on PATH without false shadowing
        res = subprocess.run(
            ["/usr/bin/python3", "-IB", str(ROOT / "bin/setup-gcloud")],
            cwd=project,
            env=base_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        assert res.returncode == 0, res.stdout

        # Removing Python 3.14 makes the launcher fail without falling back to PATH python3
        shutil.rmtree(installs / "python/3.14.8")
        res = subprocess.run(
            [str(local_bin / "gcloud"), "version"],
            cwd=project,
            env=base_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        assert res.returncode != 0 and "python@3.14" in res.stdout, res.stdout
        assert "CLOUDSDK_PYTHON=" not in res.stdout, res.stdout


if __name__ == "__main__":
    test_real_pin_file()
    test_pin_validation_rejections()
    test_first_install_and_staging()
    test_ensure_upgrade_and_rollback()
    test_failure_modes_and_retry()
    test_incomplete_remnant_replaced_not_adopted()
    test_shadowing_detection()
    test_launcher_and_project_python()
