"""Tests for .github/scripts/jre_versions.py."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import tempfile
import unittest
import urllib.error
from unittest import mock

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT_PATH = os.path.join(ROOT, ".github", "scripts", "jre_versions.py")


def _load_module():
    spec = importlib.util.spec_from_file_location("jre_versions", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


jre_versions = _load_module()


def _sample_dockerfile() -> str:
    lines = ["FROM ubuntu:24.04 AS jre"]
    for major in jre_versions.MAJORS:
        lines.append(f"ARG JRE{major}_RELEASE=jdk-{major}.0.1+1")
        lines.append(f"ARG JRE{major}_SHA256_AMD64={'a' * 64}")
        lines.append(f"ARG JRE{major}_SHA256_ARM64={'b' * 64}")
    return "\n".join(lines) + "\n"


class JreVersionsTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dockerfile = os.path.join(tmp.name, "Dockerfile")
        with open(self.dockerfile, "w", encoding="utf-8") as handle:
            handle.write(_sample_dockerfile())
        patcher = mock.patch.object(jre_versions, "DOCKERFILE", self.dockerfile)
        patcher.start()
        self.addCleanup(patcher.stop)

    def _run(self, argv: list[str], fake_latest) -> tuple[int, str, str]:
        out = io.StringIO()
        err = io.StringIO()
        with (
            mock.patch.object(jre_versions, "latest", side_effect=fake_latest),
            contextlib.redirect_stdout(out),
            contextlib.redirect_stderr(err),
        ):
            code = jre_versions.main(argv)
        return code, out.getvalue(), err.getvalue()

    def test_up_to_date_exits_zero(self) -> None:
        def fake(major: int, arch: str) -> tuple[str, str]:
            return f"jdk-{major}.0.1+1", ("a" if arch == "x64" else "b") * 64

        code, out, err = self._run([], fake)
        self.assertEqual(code, 0)
        self.assertIn("latest GA releases", out)
        self.assertEqual(err, "")

    def test_strict_mode_exits_two_on_arch_lag(self) -> None:
        def fake(major: int, arch: str) -> tuple[str, str]:
            if major == 21 and arch == "aarch64":
                return "jdk-21.0.2+1", "c" * 64
            return f"jdk-{major}.0.1+1", ("a" if arch == "x64" else "b") * 64

        code, out, err = self._run([], fake)
        self.assertEqual(code, 2)
        self.assertEqual(out, "")
        self.assertIn("Java 21: amd64 and arm64 differ", err)

    def test_allow_arch_lag_warns_and_skips_when_others_current(self) -> None:
        def fake(major: int, arch: str) -> tuple[str, str]:
            if major == 21 and arch == "aarch64":
                return "jdk-21.0.2+1", "c" * 64
            return f"jdk-{major}.0.1+1", ("a" if arch == "x64" else "b") * 64

        code, out, err = self._run(["--allow-arch-lag"], fake)
        self.assertEqual(code, 0)
        self.assertIn("No complete multi-arch Temurin JRE updates are ready yet.", out)
        self.assertIn("Warning: Java 21: amd64 and arm64 differ", err)

    def test_allow_arch_lag_still_reports_ready_updates_for_other_majors(self) -> None:
        def fake(major: int, arch: str) -> tuple[str, str]:
            if major == 21 and arch == "aarch64":
                return "jdk-21.0.2+1", "c" * 64
            if major == 17:
                return "jdk-17.0.2+1", ("d" if arch == "x64" else "e") * 64
            return f"jdk-{major}.0.1+1", ("a" if arch == "x64" else "b") * 64

        code, out, err = self._run(["--allow-arch-lag"], fake)
        self.assertEqual(code, 1)
        self.assertIn("| 17 | `jdk-17.0.1+1` | `jdk-17.0.2+1` |", out)
        self.assertNotIn("| 21 |", out)
        self.assertIn("Warning: Java 21: amd64 and arm64 differ", err)

    def test_allow_arch_lag_still_fails_two_on_api_error(self) -> None:
        def fake(major: int, arch: str) -> tuple[str, str]:
            raise urllib.error.URLError("adoptium down")

        code, out, err = self._run(["--allow-arch-lag"], fake)
        self.assertEqual(code, 2)
        self.assertEqual(out, "")
        self.assertIn("Could not query the Adoptium API", err)
