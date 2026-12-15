import tempfile
import unittest
from pathlib import Path

from scripts import lint_meta_config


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

    def test_missing_config_is_a_warning_by_default(self):
        (self.component / "meta.yml").write_text("args: []\n")

        self.assertEqual(
            [("warning", "no nextflow.config (component not migrated yet)")],
            lint_meta_config.lint_component(self.component, set()),
        )

    def test_missing_config_is_an_error_with_require_config(self):
        (self.component / "meta.yml").write_text("args: []\n")

        self.assertEqual(
            [("error", "no nextflow.config")],
            lint_meta_config.lint_component(self.component, set(), require_config=True),
        )

    def test_mandatory_option_without_default_that_main_stops_on_is_accepted(self):
        (self.component / "main.nf").write_text(
            'process TEST {\n    if ( !task.ext.datatype ) error "Set ext.datatype"\n}\n'
        )
        self.write_component(
            "ext.datatype = null\n",
            "args:\n  - datatype:\n      type: string\n      mandatory: true\n",
        )

        self.assertEqual([], lint_meta_config.lint_component(self.component, set()))

    def test_mandatory_option_checked_by_assert_is_accepted(self):
        (self.component / "main.nf").write_text(
            "process TEST {\n    assert task.ext.operation in ['m'] : 'bad operation'\n}\n"
        )
        self.write_component(
            "ext.operation = null\n",
            "args:\n  - operation:\n      type: string\n      mandatory: true\n",
        )

        self.assertEqual([], lint_meta_config.lint_component(self.component, set()))

    def test_mandatory_option_checked_in_a_multi_line_if_block_is_accepted(self):
        (self.component / "main.nf").write_text(
            "process TEST {\n"
            "    if ( !task.ext.datatype ) {\n"
            '        error "missing required option"\n'
            "    }\n"
            "}\n"
        )
        self.write_component(
            "ext.datatype = null\n",
            "args:\n  - datatype:\n      type: string\n      mandatory: true\n",
        )

        self.assertEqual([], lint_meta_config.lint_component(self.component, set()))

    def test_error_in_a_closed_if_block_does_not_count_for_a_later_option(self):
        main = (
            "process TEST {\n"
            "    if ( !task.ext.other ) {\n"
            "        x = 1\n"
            "    }\n"
            '    error "missing required option"\n'
            "}\n"
        )
        self.assertFalse(lint_meta_config.stops_on(main, "other"))

    def test_shell_script_comment_does_not_count_as_a_check(self):
        (self.component / "main.nf").write_text(
            "process TEST {\n"
            "    script:\n"
            '    """\n'
            "    # error if datatype is wrong\n"
            '    """\n'
            "}\n"
        )
        self.write_component(
            "ext.datatype = null\n",
            "args:\n  - datatype:\n      type: string\n      mandatory: true\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["warning"], [level for level, _ in issues])

    def test_mandatory_option_with_a_default_is_an_error(self):
        (self.component / "main.nf").write_text('process TEST {\n    error "Set ext.datatype"\n}\n')
        self.write_component(
            'ext.datatype = "uint8"\n',
            "args:\n  - datatype:\n      type: string\n      default: uint8\n      mandatory: true\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error", "error"], [level for level, _ in issues])
        self.assertIn("meta.yml gives a default", issues[0][1])
        self.assertIn("nextflow.config gives a default", issues[1][1])

    def test_mandatory_option_main_does_not_stop_on_is_a_warning(self):
        self.write_component(
            "ext.datatype = null\n",
            "args:\n  - datatype:\n      type: string\n      mandatory: true\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["warning"], [level for level, _ in issues])
        self.assertIn("no `error` or `assert`", issues[0][1])

    def test_mandatory_false_is_a_warning(self):
        self.write_component(
            "ext.count = 2\n",
            "args:\n  - count:\n      type: integer\n      default: 2\n      mandatory: false\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["warning"], [level for level, _ in issues])
        self.assertIn("`mandatory: false` is implied", issues[0][1])

    def test_mandatory_with_a_non_boolean_value_is_an_error(self):
        self.write_component(
            "ext.count = null\n",
            "args:\n  - count:\n      type: integer\n      mandatory: yes please\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error"], [level for level, _ in issues])
        self.assertIn("`mandatory` must be `true`", issues[0][1])

    def test_empty_mandatory_is_reported_as_null(self):
        self.write_component(
            "ext.count = null\n",
            "args:\n  - count:\n      type: integer\n      mandatory:\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error"], [level for level, _ in issues])
        self.assertIn("got null", issues[0][1])

    def test_non_mapping_meta_is_reported(self):
        self.write_component("ext.value = 1\n", "- not-a-mapping\n")

        self.assertEqual(
            [("error", "meta.yml must contain a mapping at its top level")],
            lint_meta_config.lint_component(self.component, set()),
        )


class ParserTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.config = Path(self.temp_dir.name) / "nextflow.config"

    def test_block_comment_markers_inside_strings_are_kept(self):
        text = 'ext.a = "*/*"\next.b = "*/foo"\n'
        self.assertEqual(text, lint_meta_config.strip_block_comments(text))

    def test_block_comments_are_removed_keeping_line_count(self):
        self.assertEqual(
            'ext.a = 1 \n\next.b = 2\n',
            lint_meta_config.strip_block_comments('ext.a = 1 /* x\ny */\next.b = 2\n'),
        )

    def test_block_comment_markers_inside_line_comments_are_kept(self):
        text = "// don't /* touch\next.a = 1 // */\n"
        self.assertEqual(text, lint_meta_config.strip_block_comments(text))

    def test_escaped_backslash_closes_string(self):
        self.assertEqual(['"a\\\\"', ' "b"'], lint_meta_config.split_items('"a\\\\", "b"'))
        self.assertTrue(lint_meta_config.is_balanced('"a\\\\"'))
        self.assertEqual(["a\\\\", "b"], lint_meta_config.parse_value('["a\\\\", "b"]'))

    def test_escaped_quote_does_not_close_string(self):
        self.assertEqual(['"a\\", b"'], lint_meta_config.split_items('"a\\", b"'))
        self.assertFalse(lint_meta_config.is_balanced('"a\\"'))

    def test_commented_line_after_active_line_is_ignored(self):
        self.config.write_text("ext.foo = 2\n// ext.foo = 1\n")
        self.assertEqual(
            ({"foo": 2}, [], [], set()),
            lint_meta_config.module_config_defaults(self.config),
        )

    def test_active_line_after_commented_line_wins(self):
        self.config.write_text("// ext.foo = null // default: 1\next.foo = 2\n")
        self.assertEqual(
            ({"foo": 2}, [], [], set()),
            lint_meta_config.module_config_defaults(self.config),
        )

    def test_active_lines_defined_twice_are_duplicates(self):
        self.config.write_text("ext.foo = 1\next.foo = 2\n")
        self.assertEqual(
            ({"foo": 2}, ["foo"], [], set()),
            lint_meta_config.module_config_defaults(self.config),
        )

    def test_nested_blocks_in_params_are_not_params(self):
        self.config.write_text(
            "params {\n"
            "    real_param = 1\n"
            "    nested {\n"
            "        inner = 2\n"
            "    }\n"
            "    closure = { x ->\n"
            "        hidden = 3\n"
            "    }\n"
            "    after = 4 // } not a brace\n"
            "}\n"
        )
        defaults, duplicates, commented = lint_meta_config.subworkflow_config_defaults(self.config)
        self.assertEqual({"real_param", "closure", "after"}, set(defaults))
        self.assertEqual(4, defaults["after"])


if __name__ == "__main__":
    unittest.main()
