import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import lint_meta_config


class LintComponentTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.component = Path(self.temp_dir.name) / "component"
        self.component.mkdir()
        (self.component / "main.nf").write_text("process TEST {}\n")

    def write_component(self, config, meta, subworkflow=False):
        if subworkflow:
            self.component = Path(self.temp_dir.name) / "subworkflows" / "component"
            self.component.mkdir(parents=True)
            (self.component / "main.nf").write_text("workflow TEST {}\n")
        (self.component / "nextflow.config").write_text(config)
        (self.component / "meta.yml").write_text(meta)

    def test_module_config_defaults_match_meta(self):
        self.write_component(
            "ext.enabled = true\next.count = 2\n",
            "args:\n  - enabled:\n      type: boolean\n      default: true\n"
            "  - count:\n      type: integer\n      default: 2\n",
        )

        self.assertEqual([], lint_meta_config.lint_component(self.component, set()))

    def test_module_default_mismatch_is_an_error(self):
        self.write_component(
            "ext.count = 3\n",
            "args:\n  - count:\n      type: integer\n      default: 2\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error"], [level for level, _ in issues])
        self.assertIn("default differs", issues[0][1])

    def test_subworkflow_params_match_meta(self):
        self.write_component(
            "params {\n    enabled = false\n}\n",
            "params:\n  - enabled:\n      type: boolean\n      default: false\n",
            subworkflow=True,
        )

        self.assertEqual([], lint_meta_config.lint_component(self.component, set()))

    def test_missing_main_file_is_an_error(self):
        (self.component / "main.nf").unlink()
        self.write_component("ext.value = 1\n", "args: []\n")

        self.assertEqual(
            [("error", "no main.nf")],
            lint_meta_config.lint_component(self.component, set()),
        )

    def test_missing_config_is_an_error_for_explicit_component(self):
        (self.component / "meta.yml").write_text("args: []\n")

        self.assertEqual(
            [("error", "no nextflow.config")],
            lint_meta_config.lint_component(self.component, set()),
        )

    def test_non_mapping_meta_is_reported(self):
        self.write_component("ext.value = 1\n", "- not-a-mapping\n")

        self.assertEqual(
            [("error", "meta.yml must contain a mapping at its top level")],
            lint_meta_config.lint_component(self.component, set()),
        )


if __name__ == "__main__":
    unittest.main()
