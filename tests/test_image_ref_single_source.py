"""Guard the single source for the local build image reference (#395).

The Justfile defines the local build image reference once (``image_ref``)
and exports it to recipes and to the test scripts they invoke as
``IMAGE``. Test scripts must consume that variable (and fail closed when
it is unset) instead of restating the literal: a restated copy does not
follow a rename and can silently make a test inspect the wrong image.

Scope: executable entry points -- every ``.sh``/``.py`` file in the tree
(the same scope as the ``no-restated-image-ref`` pre-commit pygrep hook)
plus the Justfile recipes outside the ``image_ref`` definition line.
Documentation and examples are out of scope: they describe published or
manual use (often with ``:stable`` or a version tag), not the local
``:build`` image the tests exercise. The one other place the literal
must appear is the pre-commit hook entry that blocks it, which is a
YAML file outside this scan.

This file deliberately does not contain the literal reference either:
it parses the value out of the Justfile, so the gate cannot flag itself.
"""

from __future__ import annotations

import re
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
JUSTFILE = ROOT / "Justfile"

IMAGE_REF_RE = re.compile(r'^image_ref\s*:=\s*"([^"]+)"', re.MULTILINE)
IMAGE_VAR_RE = re.compile(r"\$image(?![A-Za-z0-9_])")
IMAGE_GUARD = "${IMAGE:?"

# Scripts known to consume the locally built image. Every one must keep
# its fail-closed IMAGE guard; a newly added image-consuming script is
# picked up by the generic guard check below without editing this list.
EXPECTED_IMAGE_SCRIPTS = {
    "tests/appliance-parity.sh",
    "tests/core-appliance.sh",
    "tests/core-payload.sh",
    "tests/discovery-default-port.sh",
    "tests/discovery-no-competition.sh",
    "tests/driver-autoselect.sh",
    "tests/ghostscript-romfs.sh",
    "tests/packaged-drivers.sh",
    "tests/service-advertisements.sh",
    "tests/standalone-raster-drivers.sh",
    "tests/stateful-drivers.sh",
}

SCAN_SUFFIXES = {".sh", ".py"}


def parse_image_ref(justfile_text: str) -> str:
    """Return the single image_ref value defined in the Justfile."""
    matches = IMAGE_REF_RE.findall(justfile_text)
    if len(matches) != 1:
        raise AssertionError(
            f"expected exactly one image_ref definition in the Justfile, "
            f"found {len(matches)}"
        )
    return matches[0]


def find_restatements(root: Path) -> list[str]:
    """Return ``path:line`` sites restating the Justfile image reference.

    The definition line in the Justfile itself is allowed; any other
    occurrence in a ``.sh``/``.py`` file, or a second occurrence in the
    Justfile recipes, is a restatement.
    """
    justfile = root / "Justfile"
    text = justfile.read_text()
    image_ref = parse_image_ref(text)
    findings: list[str] = []

    for lineno, line in enumerate(text.splitlines(), start=1):
        if image_ref in line and not IMAGE_REF_RE.match(line):
            findings.append(f"Justfile:{lineno}")

    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix not in SCAN_SUFFIXES:
            continue
        if ".git" in path.relative_to(root).parts:
            continue
        if "__pycache__" in path.relative_to(root).parts:
            continue
        for lineno, line in enumerate(
            path.read_text(errors="ignore").splitlines(), start=1
        ):
            if image_ref in line:
                rel = path.relative_to(root)
                findings.append(f"{rel}:{lineno}")
    return findings


def image_consuming_scripts(root: Path) -> dict[str, str]:
    """Map each tests/*.sh that uses $image to its text."""
    scripts = {}
    for path in sorted((root / "tests").glob("*.sh")):
        text = path.read_text(errors="ignore")
        if IMAGE_VAR_RE.search(text):
            scripts[path.relative_to(root).as_posix()] = text
    return scripts


class ImageRefSingleSourceTests(unittest.TestCase):
    def test_justfile_defines_image_ref_once_and_exports_image(self):
        text = JUSTFILE.read_text()
        parse_image_ref(text)  # exactly one definition
        self.assertIn(
            "export IMAGE := image_ref",
            text,
            "Justfile must export image_ref as IMAGE for recipes/tests",
        )

    def test_no_entry_point_restates_image_ref(self):
        self.assertEqual(
            find_restatements(ROOT),
            [],
            "local build image reference restated outside the Justfile "
            "image_ref definition; consume $IMAGE instead (#395)",
        )

    def test_image_scripts_require_image_env(self):
        scripts = image_consuming_scripts(ROOT)
        missing = EXPECTED_IMAGE_SCRIPTS - scripts.keys()
        self.assertEqual(
            missing,
            set(),
            "expected image-consuming scripts are gone or no longer use "
            "$image; update EXPECTED_IMAGE_SCRIPTS deliberately",
        )
        for name, text in scripts.items():
            self.assertIn(
                IMAGE_GUARD,
                text,
                f"{name} uses $image but does not require $IMAGE "
                f"fail-closed ({IMAGE_GUARD}...}})",
            )

    def test_gate_catches_reintroduced_literal(self):
        # Negative case on a throwaway tree: a script (or a Justfile
        # recipe) restating the reference must be reported, while the
        # single Justfile definition line must not be.
        dummy_ref = "example.invalid/ghostscript-printer-app:build"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "tests").mkdir()
            (root / "Justfile").write_text(
                f'image_ref := "{dummy_ref}"\nexport IMAGE := image_ref\n'
            )
            self.assertEqual(find_restatements(root), [])

            bad = root / "tests" / "bad.sh"
            bad.write_text(f'image="{dummy_ref}"\n')
            self.assertEqual(find_restatements(root), ["tests/bad.sh:1"])

            bad.unlink()
            (root / "Justfile").write_text(
                f'image_ref := "{dummy_ref}"\n'
                f'export IMAGE := image_ref\n'
                f'check:\n    podman inspect "{dummy_ref}"\n'
            )
            self.assertEqual(find_restatements(root), ["Justfile:4"])


if __name__ == "__main__":
    unittest.main()
