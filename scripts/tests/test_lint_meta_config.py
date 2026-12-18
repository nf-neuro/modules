import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path

import yaml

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

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error", "error"], [level for level, _ in issues])
        self.assertEqual("no main.nf", issues[0][1])
        self.assertIn("missing from meta.yml", issues[1][1])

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
        items = lint_meta_config.lex(main)
        self.assertFalse(
            lint_meta_config.stops_on(
                items, lint_meta_config.bracket_pairs(items), "other"
            )
        )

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
        (self.component / "main.nf").write_text(
            'process TEST {\n    error "Set ext.datatype"\n}\n'
        )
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

    def test_block_comment_markers_inside_strings_are_lexed_as_strings(self):
        text = 'ext.a = "*/*"\next.b = "*/foo"\n'
        strings = [t.value for t in lint_meta_config.lex(text) if t.string]
        self.assertEqual(['"*/*"', '"*/foo"'], strings)

    def test_block_comments_are_skipped_keeping_newline_tokens(self):
        tokens = lint_meta_config.lex("ext.a = 1 /* x\ny */\next.b = 2\n")
        self.assertEqual(3, sum(t.value == "\n" for t in tokens))
        self.assertEqual(2, sum(t.value == "ext" for t in tokens))

    def test_slashy_regex_literals_do_not_unbalance_brackets(self):
        tokens = lint_meta_config.lex("(value =~ /[)]/).replaceAll(/\\s+/, ' ')")
        self.assertEqual(2, len(lint_meta_config.bracket_pairs(tokens)))

    def test_block_comment_markers_inside_line_comments_are_not_reparsed(self):
        text = "// don't /* touch\next.a = 1 // */\n"
        comments = [t.value for t in lint_meta_config.lex(text) if t.comment]
        self.assertEqual(["// don't /* touch", "// */"], comments)

    def test_escaped_backslash_closes_string(self):
        self.assertEqual(["a\\\\", "b"], lint_meta_config.parse_value('["a\\\\", "b"]'))

    def test_escaped_quote_does_not_close_string(self):
        self.assertEqual('a", b', lint_meta_config.parse_value('"a\\", b"'))
        self.assertIsInstance(
            lint_meta_config.parse_value('"a\\"'), lint_meta_config.Computed
        )

    def fold(self, config, kind="ext"):
        """(defaults, duplicates, inactive, malformed) of one kind of assignment."""
        self.config.write_text(config)
        assignments = lint_meta_config.read_config(
            self.config, lint_meta_config.Report()
        )
        return lint_meta_config.fold(a for a in assignments if a.kind == kind)

    def test_commented_line_after_active_line_is_ignored(self):
        self.assertEqual(
            ({"foo": 2}, [], set(), []), self.fold("ext.foo = 2\n// ext.foo = 1\n")
        )

    def test_active_line_after_commented_line_wins(self):
        self.assertEqual(
            ({"foo": 2}, [], set(), []),
            self.fold("// ext.foo = null // default: 1\next.foo = 2\n"),
        )

    def test_active_lines_defined_twice_are_duplicates(self):
        self.assertEqual(
            ({"foo": 2}, ["foo"], set(), []), self.fold("ext.foo = 1\next.foo = 2\n")
        )

    def test_module_defaults_are_found_inside_process_selector_blocks(self):
        defaults, *_ = self.fold(
            "process {\n"
            '    withName: "BETCROP_ANTSBET" {\n'
            "        ext.single_thread = false\n"
            "        ext.ants_rng_seed = 1234\n"
            "    }\n"
            "}\n"
        )
        self.assertEqual({"single_thread": False, "ants_rng_seed": 1234}, defaults)

    def test_module_default_notes_share_comment_tokens(self):
        defaults, _, inactive, malformed = self.fold(
            "// ext.items = null // default: ['a', 'b']\n"
            "// ext.broken = null // default: ['a'\n"
            'ext.url = "https://example.org" // default: [ignored\n'
        )
        self.assertEqual(["a", "b"], defaults["items"])
        self.assertEqual("https://example.org", defaults["url"])
        self.assertEqual(["broken"], malformed)
        self.assertEqual({"items", "broken"}, inactive)

    def test_nested_blocks_in_params_are_not_params(self):
        defaults, *_ = self.fold(
            "params {\n"
            "    real_param = 1\n"
            "    nested {\n"
            "        inner = 2\n"
            "    }\n"
            "    closure = { x ->\n"
            "        hidden = 3\n"
            "    }\n"
            "    after = 4 // } not a brace\n"
            "}\n",
            kind="param",
        )
        self.assertEqual({"real_param", "closure", "after"}, set(defaults))
        self.assertEqual(4, defaults["after"])

    def test_params_track_duplicates_and_commented_lines_like_modules(self):
        defaults, duplicates, inactive, _ = self.fold(
            "params {\n"
            "  active = 1\n"
            "  // inactive = 2 // default: 7\n"
            "  // active = 3\n"
            "}\n"
            "params.extra = 4\n"
            "params.extra = 5\n"
            "// params.disabled = 6\n"
            "// params.disabled = 8\n",
            kind="param",
        )
        self.assertEqual(
            {"active": 1, "extra": 5, "inactive": 7, "disabled": None}, defaults
        )
        self.assertEqual(["extra", "disabled"], duplicates)
        self.assertEqual({"inactive", "disabled"}, inactive)

    def test_word_blocks_are_flattened_and_other_blocks_are_reported(self):
        report = lint_meta_config.Report()
        self.config.write_text(
            "profiles { test { params.hidden = 1 } }\n"
            "process { withLabel: 'big' { ext.cpus = 2 } }\n"
        )
        self.assertEqual([], lint_meta_config.read_config(self.config, report))
        self.assertEqual(
            ["config block \"withLabel:'big'\" cannot be checked statically"],
            [message for _, message in report],
        )


class SubworkflowBindingTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        root = Path(self.temp_dir.name)
        self.module = root / "modules" / "example"
        self.module.mkdir(parents=True)
        (self.module / "main.nf").write_text("this is not parsed as process metadata\n")
        (self.module / "meta.yml").write_text(
            "input:\n  - image:\n      mandatory: true\n"
            "args:\n  - required:\n      mandatory: true\n  - optional:\n      type: string\n"
        )
        self.workflow = root / "subworkflows" / "parent"
        self.workflow.mkdir(parents=True)
        (self.workflow / "meta.yml").write_text("params: []\n")
        (self.workflow / "main.nf").write_text(
            "include { EXAMPLE as FIRST; EXAMPLE as SECOND } from '../../modules/example/main'\n"
            "workflow PARENT {}\n"
        )

    def issues(self, config=None):
        if config is not None:
            (self.workflow / "nextflow.config").write_text(config)
        return lint_meta_config.lint_component(self.workflow, set())

    def test_aliases_constants_and_different_parameter_name(self):
        issues = self.issues(
            "params { value = null }\n"
            "process {\n"
            "  withName: 'PARENT:FIRST' { ext.required = false }\n"
            "  withName: 'PARENT:SECOND' { ext.required = params.value }\n"
            "}\n"
        )
        binding_errors = [
            msg for level, msg in issues if level == "error" and "ext.required" in msg
        ]
        self.assertEqual([], binding_errors)

    def test_one_alias_does_not_cover_another_and_comments_do_not_count(self):
        issues = self.issues(
            "process {\n"
            "  withName: FIRST { ext.required = 0 }\n"
            "  withName: SECOND {\n"
            "    // ext.required = 'ignored'\n"
            "    ext.not_real = 4\n"
            "  }\n"
            "}\n"
        )
        self.assertTrue(
            any(
                level == "error" and "SECOND: mandatory ext.required" in msg
                for level, msg in issues
            )
        )
        self.assertTrue(
            any(
                level == "warning" and "undefined ext.not_real" in msg
                for level, msg in issues
            )
        )
        self.assertFalse(any("FIRST: mandatory" in msg for _, msg in issues))
        self.assertFalse(any("image" in msg for _, msg in issues))

    def test_missing_config_still_checks_mandatory(self):
        issues = self.issues()
        self.assertTrue(
            any(
                level == "warning" and "no nextflow.config" in msg
                for level, msg in issues
            )
        )
        self.assertEqual(
            2,
            sum(
                level == "error" and "mandatory ext.required" in msg
                for level, msg in issues
            ),
        )

    def test_newline_separated_includes_and_dangling_alias(self):
        (self.workflow / "main.nf").write_text(
            "include {\n  EXAMPLE as FIRST\n  EXAMPLE as SECOND\n}"
            " from '../../modules/example/main'\n"
            "include { EXAMPLE as } from '../../modules/example/main'\n"
            "workflow PARENT {}\n"
        )
        issues = self.issues("process {}\n")
        self.assertTrue(any("FIRST: mandatory ext.required" in m for _, m in issues))
        self.assertTrue(any("SECOND: mandatory ext.required" in m for _, m in issues))
        self.assertEqual(
            1, sum("malformed include declaration" in msg for _, msg in issues)
        )

    def test_root_ext_assignment_binds_every_process(self):
        issues = self.issues("ext.required = 1\n")
        self.assertFalse(any("mandatory ext.required" in msg for _, msg in issues))

    def test_included_configs_regex_and_undefined_parameter(self):
        (self.workflow / "settings.config").write_text(
            "process {\n"
            " withName: '.*:FIRST' { ext.required = params.absent }\n"
            " withName: '.*:SECOND' { ext.required = 'ok' }\n"
            "}\n"
        )
        issues = self.issues('includeConfig "settings.config"\n')
        self.assertTrue(
            any(
                level == "error" and "undefined params.absent" in msg
                for level, msg in issues
            )
        )
        self.assertTrue(
            any(
                level == "error" and "FIRST: mandatory ext.required" in msg
                for level, msg in issues
            )
        )
        self.assertFalse(any("SECOND: mandatory" in msg for _, msg in issues))

    def test_included_config_params_can_satisfy_a_binding(self):
        (self.workflow / "settings.config").write_text(
            "params { value = 'provided' }\n"
            "process { withName: '.*' { ext.required = params.value } }\n"
        )
        issues = self.issues('includeConfig "settings.config"\n')
        self.assertFalse(any("undefined params.value" in msg for _, msg in issues))
        self.assertFalse(any("mandatory ext.required" in msg for _, msg in issues))

    def test_included_config_defaults_are_not_compared_as_local_params(self):
        (self.workflow / "settings.config").write_text("params { inherited = 1 }\n")
        issues = self.issues('includeConfig "settings.config"\n')
        self.assertFalse(any("inherited:" in msg for _, msg in issues))

    def test_multiline_closure_with_declared_parameter(self):
        issues = self.issues(
            "params { value = null }\n"
            "process {\n"
            " withName: '.*' {\n"
            "   ext.required = {\n"
            "     params.value\n"
            "   }\n"
            " }\n"
            "}\n"
        )
        self.assertFalse(any("ext.required" in msg for _, msg in issues))

    def test_assignment_can_continue_on_the_next_line(self):
        issues = self.issues(
            "params { value = null }\n"
            "process {\n"
            " withName: '.*' {\n"
            "   ext.required =\n"
            "     params.value\n"
            " }\n"
            "}\n"
        )
        self.assertFalse(any("ext.required" in msg for _, msg in issues))

    def test_nested_workflow_alias_and_include_cycle(self):
        nested = self.workflow.parent / "nested"
        nested.mkdir()
        (nested / "main.nf").write_text(
            "include { EXAMPLE as CHILD } from '../../modules/example/main.nf'\nworkflow NESTED {}\n"
        )
        (self.workflow / "main.nf").write_text(
            "include { NESTED as INNER } from '../nested/main'\nworkflow PARENT {}\n"
        )
        (self.workflow / "extra.config").write_text('includeConfig "nextflow.config"\n')
        issues = self.issues(
            'includeConfig "extra.config"\n'
            "process { withName: 'PARENT:INNER:CHILD' { ext.required = 1 } }\n"
        )
        self.assertTrue(
            any(
                level == "error" and "includeConfig cycle" in msg
                for level, msg in issues
            )
        )
        self.assertFalse(any("mandatory ext.required" in msg for _, msg in issues))

    def test_parameter_text_in_literal_does_not_become_a_binding(self):
        issues = self.issues(
            "process { withName: '.*' { ext.required = 'params.not_a_binding' } }\n"
        )
        self.assertFalse(
            any(
                "undefined params." in msg or "mandatory ext.required" in msg
                for _, msg in issues
            )
        )

    def test_interpolated_parameter_reference_is_checked(self):
        issues = self.issues(
            "process { withName: '.*' { ext.required = \"${params.missing}\" } }\n"
        )
        self.assertEqual(2, sum("undefined params.missing" in msg for _, msg in issues))

    def test_selector_precedence_beats_later_generic_assignment(self):
        issues = self.issues(
            "process {\n"
            " withName: 'PARENT:FIRST' { ext.required = 1 }\n"
            " withName: 'EXAMPLE' { ext.required = null }\n"
            " withName: 'PARENT:SECOND' { ext.required = 2 }\n"
            "}\n"
        )
        self.assertFalse(any("mandatory ext.required" in msg for _, msg in issues))

    def test_repeated_selector_blocks_merge_in_first_selector_order(self):
        issues = self.issues(
            "process {\n"
            " withName: 'PARENT:.*' { ext.required = 1 }\n"
            " withName: 'PARENT:FIRST' { ext.required = null }\n"
            " withName: 'PARENT:.*' { ext.required = 2 }\n"
            "}\n"
        )
        self.assertTrue(
            any("FIRST: mandatory ext.required" in msg for _, msg in issues)
        )
        self.assertFalse(
            any("SECOND: mandatory ext.required" in msg for _, msg in issues)
        )

    def test_missing_dependency_is_reported_with_other_errors(self):
        with (self.workflow / "main.nf").open("a") as main:
            main.write("include { MISSING } from '../../modules/missing/main'\n")
        issues = self.issues("process {}\n")
        self.assertTrue(
            any("included main.nf does not exist" in msg for _, msg in issues)
        )
        self.assertEqual(2, sum("mandatory ext.required" in msg for _, msg in issues))

    def test_dynamic_mandatory_expression_is_not_assumed_covered(self):
        issues = self.issues(
            "process { withName: '.*' { ext.required = task.value } }\n"
        )
        self.assertTrue(
            any(
                level == "warning" and "cannot be checked statically" in msg
                for level, msg in issues
            )
        )
        self.assertEqual(
            2,
            sum(
                level == "error" and "mandatory ext.required" in msg
                for level, msg in issues
            ),
        )

    def test_unknown_expression_with_declared_param_is_not_assumed_covered(self):
        issues = self.issues(
            "params { value = null }\n"
            "process { withName: '.*' { ext.required = task.value + params.value } }\n"
        )
        self.assertEqual(
            2, sum("cannot be checked statically" in msg for _, msg in issues)
        )
        self.assertEqual(2, sum("mandatory ext.required" in msg for _, msg in issues))


class CliTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.root = Path(self.temp_dir.name)
        self.good = self.root / "good"
        self.good.mkdir()
        (self.good / "main.nf").write_text("process TEST {}\n")
        (self.good / "meta.yml").write_text("args: []\n")
        (self.good / "nextflow.config").write_text("ext.surprise = 1\next.other = 2\n")
        self.script = Path(lint_meta_config.__file__).resolve()

    def run_lint(self, *args):
        return subprocess.run(
            [sys.executable, str(self.script), *map(str, args)],
            text=True,
            capture_output=True,
            cwd=self.root,
            env=os.environ.copy(),
        )

    def test_multiple_errors_and_bad_path_are_all_reported_in_tap(self):
        report = self.root / "report.tap"
        result = self.run_lint(
            "--tap", report, "--github-actions", self.good, self.root / "missing"
        )
        self.assertEqual(1, result.returncode)
        self.assertIn("surprise", result.stdout)
        self.assertIn("other", result.stdout)
        self.assertIn("not an existing directory", result.stdout)
        self.assertIn("::error", result.stdout)
        tap = report.read_text()
        self.assertIn("1..2", tap)
        self.assertEqual(2, tap.count("not ok "))
        self.assertEqual(
            2, len(yaml.safe_load(tap.split("  ---\n")[2].split("  ...")[0])["issues"])
        )

    def test_warning_exit_and_strict_tap(self):
        (self.good / "nextflow.config").unlink()
        report = self.root / "report.tap"
        normal = self.run_lint("--tap", report, self.good)
        self.assertEqual(0, normal.returncode)
        self.assertIn("ok 1 - ", report.read_text())
        strict = self.run_lint("--strict", "--tap", report, self.good)
        self.assertEqual(1, strict.returncode)
        self.assertIn("not ok 1 - ", report.read_text())

    def test_recursive_discovery_includes_missing_configs(self):
        (self.good / "nextflow.config").unlink()
        result = self.run_lint("--require-config", self.root)
        self.assertEqual(1, result.returncode)
        self.assertIn("no nextflow.config", result.stdout)

    def test_report_write_failure_is_nonzero(self):
        result = self.run_lint("--tap", self.root / "missing" / "report.tap", self.good)
        self.assertEqual(1, result.returncode)
        self.assertIn("cannot write TAP report", result.stderr)

    def test_console_entry_point_propagates_lint_error(self):
        root = str(self.script.parent.parent)
        env = os.environ.copy()
        env["PYTHONPATH"] = root
        result = subprocess.run(
            [
                sys.executable,
                "-c",
                "import sys; from scripts.lint_meta_config import main; sys.exit(main())",
                str(self.good),
            ],
            text=True,
            capture_output=True,
            cwd=self.root,
            env=env,
        )
        self.assertEqual(1, result.returncode)
        self.assertIn("surprise", result.stdout)

    def test_github_command_escaping(self):
        message = lint_meta_config.Message("bad%\nvalue", Path("one,two:name"))

        with StringIO() as output, redirect_stdout(output):
            lint_meta_config.github_annotation("error", message)
            self.assertIn("one%2Ctwo%3Aname", output.getvalue())
            self.assertIn("bad%25%0Avalue", output.getvalue())

    def test_explicit_component_missing_metadata_is_an_error(self):
        (self.good / "meta.yml").unlink()
        result = self.run_lint(self.good)
        self.assertEqual(1, result.returncode)
        self.assertIn("no meta.yml", result.stdout)


if __name__ == "__main__":
    unittest.main()
