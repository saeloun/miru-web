"""Require positive Rust package evidence; never replace the unsuppressed scan."""
import json
import sys


def verify(report):
    results = [row for row in report.get("Results", [])
               if row.get("Target") == "usr/lib/librav1e.so.0.8.1" and row.get("Type") == "rustbinary"]
    if len(results) != 1:
        raise ValueError("Auditable rav1e Rust inventory is required")
    rand = [row for row in results[0].get("Packages", []) if row.get("Name") == "rand"]
    if len(rand) != 1 or rand[0].get("Version") != "0.9.3":
        raise ValueError("Actual embedded rand 0.9.3 is required")


if __name__ == "__main__":
    with open(sys.argv[1]) as stream:
        verify(json.load(stream))
