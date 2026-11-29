"""Fixture-only checks: no Docker, Trivy, network or candidate-native execution."""
import copy
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import scan_runtime_image as scan


IMAGE = "sha256:" + "a" * 64


def report_with(findings=True):
    return {"SchemaVersion": 2, "ArtifactName": IMAGE, "Metadata": {
        "ImageID": IMAGE, "OS": {"Family": "alpine", "Name": "3.24"},
        "ImageConfig": {"Env": ["NEVER_DECODE_OPAQUE_SECRET"], "History": [{"created_by": "opaque"}]}},
        "Results": [
            {"Target": "os", "Type": "alpine", "Packages": [{"Name": "libxml2", "Version": "2.13.9-r5"}],
             "Vulnerabilities": [{"VulnerabilityID": "CVE-fixture", "PkgName": "libxml2", "Severity": "LOW",
                                   "Status": "will_not_fix", "FixedVersion": "", "Layer": {"Digest": "layer"}}] if findings else []},
            {"Target": "gems", "Type": "gemspec", "Packages": [{"Name": "nokogiri", "Version": "1.19.7"}]}]}


class LexicalFilterTests(unittest.TestCase):
    def test_preserves_complete_results_and_drops_opaque_config_without_decoding(self):
        original = report_with()
        raw = json.dumps(original).encode()
        loads = json.loads

        def guarded_loads(value, *args, **kwargs):
            self.assertNotIn("NEVER_DECODE_OPAQUE_SECRET", str(value))
            return loads(value, *args, **kwargs)

        with patch.object(scan.json, "loads", side_effect=guarded_loads):
            result = scan.sanitize(raw)
        self.assertEqual(result["Results"], original["Results"])
        self.assertNotIn("ImageConfig", result["Metadata"])
        self.assertNotIn("NEVER_DECODE_OPAQUE_SECRET", json.dumps(result))

    def test_opaque_invalid_utf8_is_neither_decoded_nor_retained(self):
        raw = json.dumps(report_with()).encode().replace(b"NEVER_DECODE_OPAQUE_SECRET", b"\xffOPAQUE")
        with self.assertRaises(UnicodeDecodeError):
            json.loads(raw)
        result = scan.sanitize(raw)
        self.assertNotIn("OPAQUE", json.dumps(result))
        self.assertEqual(result["Results"], report_with()["Results"])

    def test_escaped_quotes_braces_and_unknown_metadata_do_not_leak(self):
        fixture = report_with()
        fixture["Metadata"]["ImageConfig"] = {"opaque": 'brace ] } quote " slash \\'}
        fixture["Metadata"]["OpaqueExtra"] = {"private": "not retained"}
        result = scan.sanitize(json.dumps(fixture).encode())
        self.assertEqual(result["Results"], fixture["Results"])
        self.assertNotIn("not retained", json.dumps(result))

    def test_duplicate_top_level_or_metadata_keys_are_rejected(self):
        for raw in (b'{"Metadata":{},"Results":[],"Results":[]}',
                    b'{"Metadata":{"ImageID":"a","ImageID":"b"},"Results":[]}'):
            with self.subTest(raw=raw), self.assertRaises(AssertionError):
                scan.sanitize(raw)

    def test_missing_fields_and_truncation_fail_closed(self):
        for raw in (b'{}', b'{"Results":[]}', b'{"Metadata":{"ImageConfig":[', b'{"Results":'):
            with self.subTest(raw=raw), self.assertRaises((AssertionError, IndexError, ValueError)):
                scan.sanitize(raw)


class ResultValidationTests(unittest.TestCase):
    def test_unfixed_low_severity_findings_remain_a_nonzero_scan(self):
        report = scan.sanitize(json.dumps(report_with()).encode())
        before = copy.deepcopy(report)
        summary = scan.validate_report(report, IMAGE, 1)
        self.assertEqual(summary["vulnerability_occurrences"], 1)
        self.assertEqual(summary["severity_counts"], {"LOW": 1})
        self.assertEqual(report, before)

    def test_zero_findings_requires_success_and_both_inventories(self):
        summary = scan.validate_report(report_with(False), IMAGE, 0)
        self.assertEqual(summary["vulnerability_occurrences"], 0)
        self.assertEqual(summary["inventory_counts"], {"alpine": 1, "gemspec": 1})

    def test_exit_findings_disagreement_and_operational_exit_are_rejected(self):
        for findings, code in ((True, 0), (False, 1), (False, 2)):
            with self.subTest(findings=findings, code=code), self.assertRaises(ValueError):
                scan.validate_report(report_with(findings), IMAGE, code)

    def test_wrong_image_or_non_alpine_is_rejected(self):
        for metadata in ({"ImageID": "other", "OS": {"Family": "alpine"}},
                         {"ImageID": IMAGE, "OS": {"Family": "debian"}}, {"ImageID": IMAGE, "OS": None}):
            fixture = report_with(False)
            fixture["Metadata"] = metadata
            with self.subTest(metadata=metadata), self.assertRaises(ValueError):
                scan.validate_report(fixture, IMAGE, 0)

    def test_empty_alpine_or_gem_inventory_is_rejected(self):
        for index in (0, 1):
            fixture = report_with(False)
            fixture["Results"][index]["Packages"] = []
            with self.subTest(index=index), self.assertRaises(ValueError):
                scan.validate_report(fixture, IMAGE, 0)

    def test_malformed_results_packages_and_vulnerabilities_are_rejected(self):
        for field, value in (("Packages", ""), ("Packages", ["bad"]), ("Vulnerabilities", ""),
                             ("Vulnerabilities", [{}])):
            fixture = report_with(False)
            fixture["Results"][0][field] = value
            with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                scan.validate_report(fixture, IMAGE, 0)


class DatabaseAndCaptureTests(unittest.TestCase):
    def test_database_hash_and_freshness_are_bound_and_java_is_optional(self):
        started = datetime.datetime.now(datetime.timezone.utc)
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory)
            (cache / "db").mkdir()
            (cache / "db/trivy.db").write_bytes(b"fake database")
            metadata = {"Version": 2, "DownloadedAt": started.isoformat(), "UpdatedAt": started.isoformat(),
                        "NextUpdate": (started + datetime.timedelta(days=1)).isoformat()}
            (cache / "db/metadata.json").write_text(json.dumps(metadata))
            proof = scan.database_proof(cache, "db", 2, started, required=True)
            self.assertEqual(proof["database_bytes"], len(b"fake database"))
            self.assertEqual(proof["metadata"], metadata)
            self.assertIsNone(scan.database_proof(cache, "java-db", 1, started))
            with self.assertRaises(ValueError):
                scan.database_proof(cache, "db", 2, started + datetime.timedelta(seconds=1), required=True)

    def test_capture_bound_rejects_excess_output_and_reaps_fixture_child(self):
        with tempfile.TemporaryDirectory() as directory, open(os.devnull, "wb") as stderr:
            with patch.object(scan, "MAX_REPORT_BYTES", 4), self.assertRaises(ValueError):
                scan.capture_scan([sys.executable, "-c", "print('exceeds')"], directory, {}, stderr)

    def test_capture_timeout_stops_only_the_owned_fixture_child(self):
        with tempfile.TemporaryDirectory() as directory, open(os.devnull, "wb") as stderr:
            with self.assertRaises(subprocess.TimeoutExpired):
                scan.capture_scan([sys.executable, "-c", "import time;time.sleep(2)"], directory, {}, stderr, timeout=0.01)


if __name__ == "__main__":
    unittest.main()
