#!/usr/bin/env python3
"""Scan one local AMD64 image; preserve all findings without decoding image config."""
import collections
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import signal
import subprocess
import sys
import tempfile
import time

MAX_REPORT_BYTES = 64 * 1024 * 1024
REPOSITORY = Path(__file__).resolve().parents[2]


def object_fields(blob):
    # Locate JSON value spans lexically. Never decode opaque image-config values.
    def whitespace(i):
        while i < len(blob) and blob[i] in b" \r\n\t":
            i += 1
        return i

    def string_end(i):
        assert blob[i] == 34
        i += 1
        while i < len(blob):
            if blob[i] == 92:
                i += 2
            elif blob[i] == 34:
                return i + 1
            else:
                i += 1
        raise AssertionError("Unterminated JSON string")

    def value_end(i):
        if blob[i] == 34:
            return string_end(i)
        if blob[i] in b"{[":
            depth = 1
            i += 1
            while depth:
                assert i < len(blob), "Unterminated JSON value"
                if blob[i] == 34:
                    i = string_end(i)
                    continue
                if blob[i] in b"{[":
                    depth += 1
                elif blob[i] in b"}]":
                    depth -= 1
                i += 1
            return i
        while i < len(blob) and blob[i] not in b",} \r\n\t":
            i += 1
        return i

    i = whitespace(0)
    assert blob[i] == 123
    i = whitespace(i + 1)
    fields = {}
    while blob[i] != 125:
        end = string_end(i)
        key = json.loads(blob[i:end])
        assert key not in fields, "Duplicate report key"
        i = whitespace(end)
        assert blob[i] == 58
        start = whitespace(i + 1)
        end = value_end(start)
        fields[key] = blob[start:end]
        i = whitespace(end)
        if blob[i] == 44:
            i = whitespace(i + 1)
        else:
            assert blob[i] == 125
    return fields


def sanitize(raw):
    fields = object_fields(raw)
    assert "Results" in fields and "Metadata" in fields
    metadata = object_fields(fields.pop("Metadata"))
    # ImageConfig includes Env/history and is deliberately neither decoded nor retained.
    allowed = ["OS", "Size", "ImageID", "DiffIDs", "RepoTags", "Reference"]
    safe_metadata = {key: json.loads(metadata[key]) for key in allowed if key in metadata}
    result = {key: json.loads(value) for key, value in fields.items()}
    result["Metadata"] = safe_metadata
    result["ReportSanitization"] = {"removed_opaque_field": "Metadata.ImageConfig",
                                     "other_metadata_not_retained": [key for key in metadata if key not in allowed and key != "ImageConfig"],
                                     "vulnerability_and_package_results_preserved": True}
    return result


def validate_report(report, image_id, scanner_exit):
    if scanner_exit not in (0, 1):
        raise ValueError("Unexpected scanner exit")
    metadata = report.get("Metadata", {})
    if (not isinstance(metadata, dict) or not isinstance(metadata.get("OS"), dict)
            or metadata.get("ImageID") != image_id or metadata["OS"].get("Family") != "alpine"):
        raise ValueError("Report image identity or Alpine inventory mismatch")
    results = report.get("Results")
    if not isinstance(results, list):
        raise ValueError("Missing result inventory")
    inventories, severities = collections.Counter(), collections.Counter()
    occurrences = 0
    for result in results:
        if not isinstance(result, dict):
            raise ValueError("Malformed result")
        packages = result.get("Packages", [])
        vulnerabilities = result.get("Vulnerabilities", [])
        packages = [] if packages is None else packages
        vulnerabilities = [] if vulnerabilities is None else vulnerabilities
        if not isinstance(packages, list) or not all(isinstance(p, dict) for p in packages):
            raise ValueError("Malformed package inventory")
        if not isinstance(vulnerabilities, list) or not all(isinstance(v, dict) for v in vulnerabilities):
            raise ValueError("Malformed vulnerabilities")
        inventories[result.get("Type", "unknown")] += len(packages)
        for item in vulnerabilities:
            if not item.get("VulnerabilityID"):
                raise ValueError("Missing vulnerability identity")
            severities[item.get("Severity", "UNKNOWN")] += 1
            occurrences += 1
    if not inventories["alpine"] or not (inventories["gemspec"] + inventories["bundler"]):
        raise ValueError("Alpine or Ruby gem inventory is empty")
    if (scanner_exit == 1) != bool(occurrences):
        raise ValueError("Scanner exit and vulnerability findings disagree")
    return {"vulnerability_occurrences": occurrences, "severity_counts": dict(severities),
            "inventory_counts": dict(inventories)}


def database_proof(cache, name, schema, started, required=False):
    metadata_path = cache / name / "metadata.json"
    database_path = cache / name / ("trivy.db" if name == "db" else "trivy-java.db")
    if not required and not metadata_path.exists() and not database_path.exists():
        return None
    if not all(path.is_file() and not path.is_symlink() for path in (metadata_path, database_path)):
        raise ValueError("Database files missing or unsafe")
    metadata_bytes = metadata_path.read_bytes()
    metadata = json.loads(metadata_bytes)
    downloaded = datetime.datetime.fromisoformat(metadata["DownloadedAt"].replace("Z", "+00:00"))
    if metadata["Version"] != schema or downloaded < started or not database_path.stat().st_size:
        raise ValueError("Database was not freshly downloaded with the required schema")
    with database_path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {"metadata": metadata, "metadata_sha256": hashlib.sha256(metadata_bytes).hexdigest(),
            "database_sha256": digest, "database_bytes": database_path.stat().st_size,
            "oci_manifest_digest_independently_verified": False}


def capture_scan(command, directory, environment, stderr, timeout=960):
    process = subprocess.Popen(command, cwd=directory, env=environment, stdout=subprocess.PIPE,
                               stderr=stderr, start_new_session=True)
    raw = bytearray()
    deadline = time.monotonic() + timeout
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not selector.select(remaining):
                    raise subprocess.TimeoutExpired(command, timeout)
                chunk = os.read(process.stdout.fileno(), 65536)
                if not chunk:
                    break
                raw.extend(chunk)
                if len(raw) > MAX_REPORT_BYTES:
                    raise ValueError("Scanner report exceeds 64 MiB")
        return bytes(raw), process.wait(timeout=max(0, deadline - time.monotonic()))
    finally:
        if process.poll() is None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
        process.stdout.close()


def main(arguments):
    if len(arguments) != 2 or not re.fullmatch(r"sha256:[0-9a-f]{64}", arguments[1]):
        raise ValueError("Expected scanner path and exact sha256 image ID")
    scanner = Path(arguments[0])
    if not scanner.is_file() or scanner.is_symlink():
        raise ValueError("Scanner must be a regular file")
    scanner = scanner.resolve()
    image_id = arguments[1]
    output = Path.cwd()
    result_path, proof_path, stderr_path = [output / name for name in
        ("runtime-scan-results.json", "runtime-scan-proof.json", "runtime-scan-stderr.log")]
    if any(path.exists() or path.is_symlink() for path in (result_path, proof_path, stderr_path)):
        raise ValueError("Scan output already exists; preserve the previous attempt")
    proof = {"status": "error", "image_id": image_id, "scanner": "Trivy 0.76.2",
             "run_id": os.environ.get("GITHUB_RUN_ID"), "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT"),
             "job": os.environ.get("GITHUB_JOB"), "nested_c_library_coverage": "UNKNOWN",
             "complete_elf_or_dlopen_coverage": "UNKNOWN"}
    with scanner.open("rb") as stream:
        proof["scanner_binary_sha256"] = hashlib.file_digest(stream, "sha256").hexdigest()
    try:
        with tempfile.TemporaryDirectory(prefix="runtime-scan-", dir=output) as folder:
            scratch = Path(folder)
            home, cache, temporary = [scratch / name for name in ("home", "cache", "tmp")]
            for path in (home, cache, temporary):
                path.mkdir(mode=0o700)
            environment = {"PATH": os.environ["PATH"], "HOME": str(home), "TMPDIR": str(temporary), "LANG": "C.UTF-8"}
            version = subprocess.check_output([str(scanner), "--version"], env=environment,
                                              cwd=scratch, timeout=20).decode().splitlines()[0]
            if version != "Version: 0.76.2":
                raise ValueError("Unexpected scanner version")
            proof["actual_scanner_version"] = version
            source = subprocess.check_output(["git", "rev-parse", "HEAD", "HEAD^{tree}"],
                                             cwd=REPOSITORY, env=environment, text=True, timeout=20).splitlines()
            proof.update(source_head=source[0], source_tree=source[1])
            image = json.loads(subprocess.check_output(["docker", "image", "inspect", "--format",
                '{"id":{{json .Id}},"os":{{json .Os}},"architecture":{{json .Architecture}}}', image_id],
                env=environment, cwd=scratch, text=True, timeout=20))
            if image != {"id": image_id, "os": "linux", "architecture": "amd64"}:
                raise ValueError("Local image identity or architecture mismatch")
            command = [str(scanner), "image", "--image-src", "docker", "--config", "/dev/null",
                "--cache-dir", str(cache), "--db-repository", "ghcr.io/aquasecurity/trivy-db:2",
                "--java-db-repository", "ghcr.io/aquasecurity/trivy-java-db:1",
                "--scanners", "vuln", "--image-config-scanners", "", "--pkg-types", "os,library",
                "--detection-priority", "comprehensive", "--severity", "UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL",
                "--ignorefile", "", "--ignore-unfixed=false", "--list-all-pkgs",
                "--disable-telemetry", "--skip-version-check", "--no-progress", "--timeout", "15m",
                "--format", "json", "--exit-code", "1", image_id]
            started = datetime.datetime.now(datetime.timezone.utc)
            proof.update(command=command, start_utc=started.isoformat(), environment_keys=sorted(environment),
                         database_cache_initially_empty=not any(cache.iterdir()), suppressions=False,
                         all_severities_included=True, offline_dependency_analysis=False)
            with stderr_path.open("xb") as stderr:
                try:
                    raw, scanner_exit = capture_scan(command, scratch, environment, stderr)
                finally:
                    stderr.flush()
                    with stderr_path.open("r", errors="replace") as warnings:
                        for line in warnings:
                            print(line, file=sys.stderr, end="")
            proof["scanner_exit"] = scanner_exit
            proof["raw_report_sha256_not_retained"] = hashlib.sha256(raw).hexdigest()
            report = sanitize(raw)
            del raw
            with result_path.open("x") as stream:
                json.dump(report, stream, indent=2)
                stream.write("\n")
            print("RUNTIME_SCAN_RESULTS_BEGIN", flush=True)
            with result_path.open() as stream:
                for line in stream:
                    print(line, end="")
            print("RUNTIME_SCAN_RESULTS_END", flush=True)
            proof.update(validate_report(report, image_id, scanner_exit))
            proof["databases"] = {"db": database_proof(cache, "db", 2, started, required=True)}
            java = database_proof(cache, "java-db", 1, started)
            if java:
                proof["databases"]["java-db"] = java
            proof.update(status="findings" if scanner_exit else "no_detected_findings",
                         results_sha256=hashlib.sha256(result_path.read_bytes()).hexdigest(),
                         image_config_env_history_decoded_or_retained=False)
            return scanner_exit
    finally:
        proof["finish_utc"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
        if stderr_path.exists():
            proof["stderr_sha256"] = hashlib.sha256(stderr_path.read_bytes()).hexdigest()
        with proof_path.open("x") as stream:
            json.dump(proof, stream, indent=2)
            stream.write("\n")
        print("RUNTIME_SCAN_PROOF " + json.dumps(proof), flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    sys.exit(main(sys.argv[1:]))

