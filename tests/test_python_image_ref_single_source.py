#!/usr/bin/env python3
"""The container image reference must be stated exactly once (#395).

`Justfile:image_ref` is the single source; every tests/*.sh consumer must
take IMAGE from the environment (exported by just) instead of restating the
literal, and the no-restated-image-ref pre-commit hook enforces it. There is
no default fallback in the tests: direct invocation without just fails fast
with the reason instead of silently testing the wrong image.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def _image_ref() -> str:
    """Read the ref from its single source instead of restating it here
    (this file is itself under the no-restated-image-ref hook)."""
    match = re.search(r'image_ref := "([^"]+)"', (ROOT / "Justfile").read_text(encoding="utf-8"))
    if match is None:
        raise AssertionError("Justfile must declare image_ref")
    return match.group(1)


class ImageRefSingleSourceTests(unittest.TestCase):
    def test_justfile_declares_the_ref_once_and_exports_it(self) -> None:
        justfile = (ROOT / "Justfile").read_text(encoding="utf-8")
        self.assertEqual(justfile.count(_image_ref()), 1, "image_ref must be stated exactly once")
        self.assertIn("export IMAGE := image_ref", justfile)

    def test_no_test_script_restates_the_ref(self) -> None:
        ref = _image_ref()
        for script in sorted((ROOT / "tests").glob("*.sh")):
            text = script.read_text(encoding="utf-8")
            self.assertNotIn(ref, text, f"{script.name} restates the image ref")
            if "image=" in text or "IMAGE" in text:
                self.assertIn("${IMAGE:?", text, f"{script.name} must require IMAGE from the environment")

    def test_precommit_hook_blocks_restatement(self) -> None:
        config = (ROOT / ".pre-commit-config.yaml").read_text(encoding="utf-8")
        self.assertIn("no-restated-image-ref", config)
        self.assertIn("ghostscript-printer-app:build", config)


if __name__ == "__main__":
    unittest.main()
