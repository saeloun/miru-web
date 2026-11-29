"""Offline source/argument tests; never invoke apk, signing, Docker or Cargo."""
import importlib.util
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("scan_guard", ROOT / "check_scan.py")
scan = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scan)


class Guards(unittest.TestCase):
    def test_workflow_exports_only_approved_public_evidence(self):
        workflow = ROOT.parents[2] / ".github/workflows/alpine-runtime-evaluation.yml"
        result = subprocess.run(["ruby", "-rjson", "-ryaml", "-e",
            'puts JSON.generate(YAML.load_file(ARGV[0]).fetch("jobs").fetch("native-runtime").fetch("steps"))',
            str(workflow)], capture_output=True, text=True, timeout=5, check=True)
        steps = json.loads(result.stdout)
        elf = next(step for step in steps if step.get("name") == "Inventory exact native ELF objects")
        self.assertEqual("bash", elf["shell"])
        self.assertEqual("set -euo pipefail", elf["run"].splitlines()[0])
        uploads = [step for step in steps if step.get("uses", "").startswith("actions/upload-artifact@")]
        self.assertEqual(1, len(uploads))
        upload = uploads[0]
        self.assertEqual("actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a", upload["uses"])
        self.assertEqual("${{ always() && steps.package.outcome == 'success' }}", upload["if"])
        self.assertTrue(any(step.get("id") == "package" for step in steps))
        self.assertEqual(1, upload["with"]["retention-days"])
        self.assertEqual("error", upload["with"]["if-no-files-found"])
        expected = ["${{ runner.temp }}/rav1e-artifacts/" + name for name in [
            "rav1e-libs-0.8.1_p20261129-r0.apk", "miru-rav1e.rsa.pub", "provenance.json", "qualification.json"]]
        expected += ["runtime-scan-results.json", "runtime-scan-proof.json", "runtime-elf-inventory.jsonl"]
        self.assertEqual(expected, upload["with"]["path"].splitlines())

    def test_upstream_marker_cannot_mask_failed_cargo_check(self):
        body = re.search(r"^check\(\) \{.*?^\}", (ROOT / "APKBUILD").read_text(), re.M | re.S).group()
        for status in [0, 13]:
            code = f"set -e; cargo() {{ return {status}; }};\n{body}\nif check; then exit 0; else exit $?; fi"
            result = subprocess.run(["bash", "-c", code], capture_output=True, text=True, timeout=5)
            self.assertEqual(status, result.returncode)
            self.assertEqual(status == 0, "RAV1E_UPSTREAM_WORKSPACE_TESTS_PASSED" in result.stdout)

    def test_qualification_is_bound_and_rejects_missing_or_changed_evidence(self):
        inventory = "rav1e-libs-0.8.1-r0\nruby-4.0.10-r0\n"
        proof = {"upstream_workspace_tests": "passed", "soname": "librav1e.so.0.8",
                 "headers": "identical", "dynamic_exports": "identical", "encoded_codec": "av1",
                 "decoded_frames": 2, "decoded_bytes": 12288, "complete_abi_or_dlopen_coverage": "UNKNOWN",
                 "local_library_sha256": "a" * 64,
                 "runtime_apk_inventory_sha256": hashlib.sha256(inventory.encode()).hexdigest()}

        def check(data, actual_inventory=inventory, manifest=None):
            blob = json.dumps(data)
            if manifest is None:
                manifest = {"qualification_sha256": hashlib.sha256(blob.encode()).hexdigest()}
            return self.ruby("Rav1eVendor.qualification(JSON.parse(ARGV[0]), ARGV[1], ARGV[2])",
                             json.dumps(manifest), blob, actual_inventory)

        self.assertEqual(0, check(proof))
        self.assertNotEqual(0, check(proof, manifest={}))
        self.assertNotEqual(0, check(proof, manifest={"qualification_sha256": "b" * 64}))
        self.assertNotEqual(0, check(proof, actual_inventory=inventory + "extra-1.0-r0\n"))
        for changes in [{"upstream_workspace_tests": "skipped"}, {"decoded_frames": 0},
                        {"headers": "changed"}, {"local_library_sha256": "invalid"}]:
            self.assertNotEqual(0, check(proof | changes))

    def test_key_mount_requires_executable_scoped_tmpfs(self):
        valid = "tmpfs /run/miru-rav1e-keys tmpfs rw,nosuid,nodev,relatime 0 0\n"
        self.assertEqual(0, self.ruby("Rav1eVendor.key_mount(ARGV[0])", valid))
        for invalid in ["", valid * 2, valid.replace("rw,", "rw,noexec,"), valid.replace(" tmpfs rw", " ext4 rw")]:
            self.assertNotEqual(0, self.ruby("Rav1eVendor.key_mount(ARGV[0])", invalid))

    def test_apk_metadata_is_offline_and_versions_use_installed_predicate(self):
        metadata = []
        for path in ROOT.glob("*.sh"):
            for line in path.read_text().splitlines():
                if re.search(r"\bapk\b.*\binfo\b", line):
                    metadata.append(line)
                    self.assertTrue(any(form in line for form in [
                        "apk --no-network --repositories-file /dev/null info",
                        'IO.popen(["apk", "--no-network", "--repositories-file", "/dev/null", "info", "-v"]'
                    ]), line)
        self.assertTrue(metadata)
        for name in ["build.sh", "fixture.sh"]:
            self.assertIn("info --installed apk-tools=3.0.9-r0 abuild=3.17.0-r0 >/dev/null", (ROOT / name).read_text())

    def ruby(self, expression, *values):
        return subprocess.run(["ruby", "-r", str(ROOT / "guard.rb"), "-e", expression, *values],
                              capture_output=True, text=True, timeout=5).returncode

    def test_vendor_current(self):
        self.assertEqual(0, self.ruby("Rav1eVendor.vendor(*ARGV)", "rav1e-libs-0.8.1-r0\n",
            "rav1e-libs policy:\n  0.8.1-r0:\n    https://dl-cdn.alpinelinux.org/alpine/v3.24/community\n"))

    def test_vendor_new_release_rejected(self):
        self.assertNotEqual(0, self.ruby("Rav1eVendor.vendor(*ARGV)", "rav1e-libs-0.8.1-r0\n",
            "  0.8.1-r1:\n    https://dl-cdn.alpinelinux.org/alpine/v3.24/community\n"))

    def test_vendor_missing_offer_rejected(self):
        self.assertNotEqual(0, self.ruby("Rav1eVendor.vendor(*ARGV)", "rav1e-libs-0.8.1-r0\n", ""))

    def test_vendor_unexpected_repository_rejected(self):
        self.assertNotEqual(0, self.ruby("Rav1eVendor.vendor(*ARGV)", "rav1e-libs-0.8.1-r0\n",
            "  0.8.1-r0:\n    https://untrusted.invalid/community\n"))

    def test_package_freeze(self):
        self.assertEqual(0, self.ruby("Rav1eVendor.freeze_packages(*ARGV)",
            "ruby-4.0.10-r0\nrav1e-libs-0.8.1-r0\n", "rav1e-libs-0.8.1_p20261129-r0\nruby-4.0.10-r0\n"))

    def test_unrelated_package_rejected(self):
        self.assertNotEqual(0, self.ruby("Rav1eVendor.freeze_packages(*ARGV)",
            "ruby-4.0.10-r0\nrav1e-libs-0.8.1-r0\n", "rav1e-libs-0.8.1_p20261129-r0\nruby-4.0.11-r0\n"))

    def test_duplicate_inventory_rejected(self):
        self.assertNotEqual(0, self.ruby("Rav1eVendor.inventory(ARGV[0])", "ruby-4.0.10-r0\nruby-4.0.10-r0\n"))

    def test_signing_exact_arguments_and_rejections(self):
        qualification = (ROOT / "qualify.sh").read_text()
        assertion = "tar -tzf \"$package\" | grep -Fx '.SIGN.RSA256.miru-rav1e.rsa.pub'"
        self.assertLess(qualification.index(assertion), qualification.index('sh "$recipe/offline_install.sh"'))
        with tempfile.TemporaryDirectory() as directory:
            temporary = Path(directory)
            signer = temporary / "signer"
            signer.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
            signer.chmod(0o700)
            adapter = temporary / "adapter"
            source = (ROOT / "abuild-sign").read_text()
            self.assertEqual(1, source.count("/usr/bin/abuild-sign"))
            adapter.write_text(source.replace("/usr/bin/abuild-sign", str(signer)))
            for arguments in [["--installed"], ["-q", "control.tar.gz"], ["-q", "APKINDEX.tar.gz.123"]]:
                result = subprocess.run(["sh", str(adapter), *arguments], capture_output=True, text=True, timeout=5)
                self.assertEqual(0, result.returncode)
                self.assertEqual(["--type", "RSA256", *arguments], result.stdout.splitlines())
                self.assertIn("RSA256 adapter:", result.stderr)
            for arguments in [["--allow-untrusted"], ["-q", "../control.tar.gz"], ["-q", "APKINDEX.tar.gz.x"], ["-q", "control.tar.gz", "extra"]]:
                result = subprocess.run(["sh", str(adapter), *arguments], capture_output=True, timeout=5)
                self.assertEqual(2, result.returncode)
                self.assertEqual(b"", result.stdout)

    def test_vendor_header_download_requires_bounded_https_hash_and_signature(self):
        qualification = (ROOT / "qualify.sh").read_text()
        verification = 'apk --no-network --repositories-file /dev/null verify "$vendor_dev"'
        self.assertLess(qualification.index(verification), qualification.index('tar -xOf "$vendor_dev"'))
        download = qualification[qualification.index("vendor_dev="):qualification.index("cp /usr/lib/librav1e")]
        with tempfile.TemporaryDirectory() as directory:
            temporary = Path(directory)
            payload = temporary / "payload"
            payload.write_bytes(b"synthetic public package bytes")
            (temporary / "curl").write_text('#!/bin/sh\nset -eu\nprintf "%s\\n" "$@" > "$CURL_ARGS"\n'
                'while test "$#" -gt 0; do if test "$1" = --output; then shift; target=$1; fi; shift; done\n'
                'cp "$PAYLOAD" "$target"\n')
            (temporary / "apk").write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$APK_ARGS"\nexit "$APK_EXIT"\n')
            for name in ["curl", "apk"]:
                (temporary / name).chmod(0o700)
            marker = temporary / "header-consumer"
            apk_args = temporary / "apk-args"
            env = {"PATH": str(temporary) + ":" + os.environ["PATH"], "HOME": directory,
                   "scratch": directory, "recipe": directory, "PAYLOAD": str(payload),
                   "CURL_ARGS": str(temporary / "curl-args"), "APK_ARGS": str(apk_args), "MARKER": str(marker)}
            for valid_hash, signature_exit in [(True, "0"), (False, "0"), (True, "3")]:
                with self.subTest(valid_hash=valid_hash, signature_exit=signature_exit):
                    for path in [marker, apk_args, temporary / "curl-args", temporary / "rav1e-dev-0.8.1-r0.apk"]:
                        path.unlink(missing_ok=True)
                    (temporary / "inputs.json").write_text(json.dumps({"vendor_dev_sha256":
                        hashlib.sha256(payload.read_bytes()).hexdigest() if valid_hash else "0" * 64}))
                    result = subprocess.run(["bash", "-c", 'set -euo pipefail\n' + download + '\nprintf verified > "$MARKER"\n'],
                        env={**env, "APK_EXIT": signature_exit}, capture_output=True, text=True, timeout=5)
                    passed = valid_hash and signature_exit == "0"
                    self.assertEqual(passed, result.returncode == 0)
                    self.assertEqual(passed, marker.exists())
                    self.assertEqual(valid_hash, apk_args.exists())
                    if valid_hash:
                        self.assertEqual(["--no-network", "--repositories-file", "/dev/null", "verify",
                            str(temporary / "rav1e-dev-0.8.1-r0.apk")], apk_args.read_text().splitlines())
                    arguments = (temporary / "curl-args").read_text().splitlines()
                    self.assertEqual("https://dl-cdn.alpinelinux.org/alpine/v3.24/community/x86_64/rav1e-dev-0.8.1-r0.apk", arguments[-1])
                    for flag, value in {"--proto": "=https", "--proto-redir": "=https",
                                        "--connect-timeout": "10", "--max-time": "30"}.items():
                        self.assertEqual(value, arguments[arguments.index(flag) + 1])
                    self.assertIn("--fail", arguments)
                    self.assertIn("--location", arguments)

    def report(self, version="0.9.3"):
        return {"Results": [{"Target": "usr/lib/librav1e.so.0.8.1", "Type": "rustbinary",
                             "Packages": [{"Name": "rand", "Version": version}]}]}

    def test_abuild_apk_scopes_trust_to_index_and_preserves_other_calls(self):
        with tempfile.TemporaryDirectory() as directory:
            temporary = Path(directory)
            apk = temporary / "apk"
            apk.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
            apk.chmod(0o700)
            adapter = temporary / "adapter"
            source = (ROOT / "abuild-apk-index").read_text()
            self.assertEqual(2, source.count("/sbin/apk"))
            adapter.write_text(source.replace("/sbin/apk", str(apk)))
            for arguments in [["info", "--installed", "rav1e-libs=0.8.1-r0"],
                              ["--root", "/fixture", "info"],
                              ["index", "--output", "APKINDEX.tar.gz.123", "fixture.apk"]]:
                result = subprocess.run(["sh", str(adapter), *arguments], capture_output=True,
                                        text=True, timeout=5, check=True)
                expected = arguments
                if arguments[0] == "index":
                    expected = ["--no-network", "--repositories-file", "/dev/null", "--keys-dir",
                                "/run/miru-rav1e-keys/index-keys", *arguments]
                self.assertEqual(expected, result.stdout.splitlines())

    def test_root_command_lookup_rejects_builder_path_poisoning(self):
        setup = (ROOT / "signing_setup.sh").read_text().split("key_root=", 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            temporary = Path(directory)
            for name in ["grep", "apk"]:
                command = temporary / name
                command.write_text("#!/bin/sh\nprintf 'BUILDER_POISON_EXECUTED\\n'\n")
                command.chmod(0o700)
            result = subprocess.run(["/bin/sh", "-c", setup +
                "printf 'trusted\\n' | grep -x trusted\nif command -v apk >/dev/null; then apk --version; fi\n"],
                env={"PATH": directory + ":" + os.environ["PATH"], "HOME": directory, "LANG": "C"},
                capture_output=True, text=True, timeout=5)
            self.assertEqual(0, result.returncode)
            self.assertIn("trusted", result.stdout)
            self.assertNotIn("BUILDER_POISON_EXECUTED", result.stdout + result.stderr)

    def test_positive_rand_inventory(self):
        scan.verify(self.report())

    def test_old_or_missing_rand_inventory_rejected(self):
        for report in [self.report("0.9.1"), {"Results": []}, {"Results": self.report()["Results"] * 2}]:
            with self.assertRaises(ValueError):
                scan.verify(report)


if __name__ == "__main__":
    unittest.main()
