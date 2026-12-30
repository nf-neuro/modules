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
            "process.ext.enabled = true\nprocess.ext.count = 2\n",
            "args:\n  - enabled:\n      type: boolean\n      default: true\n"
            "  - count:\n      type: integer\n      default: 2\n",
        )

        self.assertEqual([], lint_meta_config.lint_component(self.component, set()))

    def test_module_default_mismatch_is_an_error(self):
        self.write_component(
            "process.ext.count = 3\n",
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
        self.write_component("process.ext.value = 1\n", "args: []\n")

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
            "process.ext.datatype = null\n",
            "args:\n  - datatype:\n      type: string\n      mandatory: true\n",
        )

        self.assertEqual([], lint_meta_config.lint_component(self.component, set()))

    def test_mandatory_option_checked_by_assert_is_accepted(self):
        (self.component / "main.nf").write_text(
            "process TEST {\n    assert task.ext.operation in ['m'] : 'bad operation'\n}\n"
        )
        self.write_component(
            "process.ext.operation = null\n",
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
            "process.ext.datatype = null\n",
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
            "process.ext.datatype = null\n",
            "args:\n  - datatype:\n      type: string\n      mandatory: true\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["warning"], [level for level, _ in issues])

    def test_mandatory_option_with_a_default_is_an_error(self):
        (self.component / "main.nf").write_text(
            'process TEST {\n    error "Set ext.datatype"\n}\n'
        )
        self.write_component(
            'process.ext.datatype = "uint8"\n',
            "args:\n  - datatype:\n      type: string\n      default: uint8\n      mandatory: true\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error", "error"], [level for level, _ in issues])
        self.assertIn("meta.yml gives a default", issues[0][1])
        self.assertIn("nextflow.config gives a default", issues[1][1])

    def test_mandatory_option_main_does_not_stop_on_is_a_warning(self):
        self.write_component(
            "process.ext.datatype = null\n",
            "args:\n  - datatype:\n      type: string\n      mandatory: true\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["warning"], [level for level, _ in issues])
        self.assertIn("no `error` or `assert`", issues[0][1])

    def test_mandatory_false_is_a_warning(self):
        self.write_component(
            "process.ext.count = 2\n",
            "args:\n  - count:\n      type: integer\n      default: 2\n      mandatory: false\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["warning"], [level for level, _ in issues])
        self.assertIn("`mandatory: false` is implied", issues[0][1])

    def test_mandatory_with_a_non_boolean_value_is_an_error(self):
        self.write_component(
            "process.ext.count = null\n",
            "args:\n  - count:\n      type: integer\n      mandatory: yes please\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error"], [level for level, _ in issues])
        self.assertIn("`mandatory` must be `true`", issues[0][1])

    def test_empty_mandatory_is_reported_as_null(self):
        self.write_component(
            "process.ext.count = null\n",
            "args:\n  - count:\n      type: integer\n      mandatory:\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(["error"], [level for level, _ in issues])
        self.assertIn("got null", issues[0][1])

    def test_non_mapping_meta_is_reported(self):
        self.write_component("process.ext.value = 1\n", "- not-a-mapping\n")

        self.assertEqual(
            [("error", "meta.yml must contain a mapping at its top level")],
            lint_meta_config.lint_component(self.component, set()),
        )

    def test_malformed_section_is_reported_on_meta(self):
        self.write_component("process.ext.value = 1\n", "args: not-a-list\n")

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(
            [("error", "meta.yml `args:` must be a list or mapping")], issues
        )
        self.assertEqual(self.component / "meta.yml", issues[0][1].path)

    def test_config_issues_are_located_on_their_line(self):
        self.write_component(
            "process.ext.count = 2\nprocess.ext.count = 3\n"
            "// process.ext.items = null // default: ['a'\n",
            "args:\n  - count:\n      type: integer\n      default: 3\n"
            "  - items:\n      type: list\n",
        )

        issues = lint_meta_config.lint_component(self.component, set())
        self.assertEqual(
            [("warning", 2), ("error", 3), ("warning", 3)],
            [(level, msg.line) for level, msg in issues],
        )

    def test_folders_above_the_scanned_path_do_not_change_discovery(self):
        checkout = Path(self.temp_dir.name) / "subworkflows" / "tests" / "checkout"
        module = checkout / "modules" / "nf-neuro" / "tool"
        (module / "tests" / "fixture").mkdir(parents=True)
        for folder in (module, module / "tests" / "fixture"):
            (folder / "meta.yml").write_text("args: []\n")

        subworkflow = checkout / "subworkflows" / "nf-neuro" / "x"
        self.assertEqual([module], lint_meta_config.find_components([checkout]))
        self.assertFalse(lint_meta_config.is_subworkflow(module))
        self.assertTrue(lint_meta_config.is_subworkflow(subworkflow))


class ParserTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.config = Path(self.temp_dir.name) / "nextflow.config"

    def read(self, config):
        self.config.write_text(config)
        report = lint_meta_config.Report()

        return lint_meta_config.read_config(self.config, report), report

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
        self.assertEqual(["a\\", "b"], lint_meta_config.parse_value('["a\\\\", "b"]'))

    def test_escaped_quote_does_not_close_string(self):
        self.assertEqual('a", b', lint_meta_config.parse_value('"a\\", b"'))
        self.assertIsInstance(
            lint_meta_config.parse_value('"a\\"'), lint_meta_config.Computed
        )

    def test_groovy_escapes_in_triple_quoted_defaults(self):
        defaults, *_ = self.fold(
            'process.ext.value = """\\\n\\u0061\\142c"""\n'
            r"process.ext.literal = '''\\u0061'''"
        )
        self.assertEqual({"value": "abc", "literal": r"\u0061"}, defaults)

    def fold(self, config, kind="ext"):
        """(defaults, duplicate names, inactive, malformed names) of one kind of assignment."""
        assignments, report = self.read(config)
        self.assertEqual([], report)
        used, duplicates, inactive, malformed = lint_meta_config.fold(
            a for a in assignments if a.kind == kind
        )

        return (
            {name: a.default for name, a in used.items()},
            [a.name for a in duplicates],
            inactive,
            [a.name for a in malformed],
        )

    def test_commented_line_after_active_line_is_ignored(self):
        self.assertEqual(
            ({"foo": 2}, [], set(), []),
            self.fold("process.ext.foo = 2\n// process.ext.foo = 1\n"),
        )

    def test_active_line_after_commented_line_wins(self):
        self.assertEqual(
            ({"foo": 2}, [], set(), []),
            self.fold("// process.ext.foo = null // default: 1\nprocess.ext.foo = 2\n"),
        )

    def test_active_lines_defined_twice_are_duplicates(self):
        self.assertEqual(
            ({"foo": 2}, ["foo"], set(), []),
            self.fold("process.ext.foo = 1\nprocess.ext.foo = 2\n"),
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
            "// process.ext.items = null // default: ['a', 'b']\n"
            "// process.ext.broken = null // default: ['a'\n"
            'process.ext.url = "https://example.org" // default: [ignored\n'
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
        assignments, report = self.read(
            "profiles { test { params.hidden = 1 } }\n"
            "process { withLabel: 'big' { ext.cpus = 2 } }\n"
            "process { withLabel: 'small' { cpus = 1; memory = '2 GB' } }\n"
        )
        self.assertEqual([], assignments)
        self.assertEqual(
            ["config block \"withLabel:'big'\" cannot be checked statically"],
            [message for _, message in report],
        )

    def test_conditional_and_keyword_blocks_are_reported_not_flattened(self):
        assignments, report = self.read(
            "process {\n"
            "    if (params.mode == 'fast') { ext.required = 1 }\n"
            "    else { ext.required = 2 }\n"
            "}\n"
        )
        self.assertEqual([], assignments)
        self.assertEqual(
            2, sum("cannot be checked statically" in message for _, message in report)
        )

    def test_conditional_blocks_with_implicit_config_keys_are_reported(self):
        for start, end in (("params {", "}"), ("process { ext {", "} }")):
            with self.subTest(scope=start):
                assignments, report = self.read(
                    f"{start}\n"
                    "    if (env == 'prod') { mode = 'fast' }\n"
                    "    else { mode = 'slow' }\n"
                    "    if (env) { mode == 'slow' }\n"
                    f"{end}\n"
                )
                self.assertEqual([], assignments)
                self.assertEqual(
                    [("warning", 2), ("warning", 3)],
                    [(level, msg.line) for level, msg in report],
                )

    def test_declarations_comparisons_and_prose_are_not_assignments(self):
        assignments, report = self.read(
            "params {\n"
            "    def helper = 1\n"
            "    // set this = that before running\n"
            "}\n"
            "process.ext.foo == 1\n"
        )
        self.assertEqual([], assignments)
        self.assertEqual([], report)

    def test_selectors_are_read_as_groovy_literals(self):
        assignments, report = self.read(
            "process {\n"
            "    withName: /.*:FIRST/ { ext.a = 1 }\n"
            "    withName: 'PARENT:FIRS\\\\w' { ext.b = 1 }\n"
            "    withName: '''PARENT:SECOND''' { ext.c = 1 }\n"
            '    withName: "${prefix}:FIRST" { ext.d = 1 }\n'
            "}\n"
        )
        self.assertEqual(
            [("a", ".*:FIRST"), ("b", "PARENT:FIRS\\w"), ("c", "PARENT:SECOND")],
            [(a.name, a.selector) for a in assignments],
        )
        self.assertEqual(
            ["dynamic process selector cannot be checked statically"],
            [message for _, message in report],
        )

    def test_parenthesized_include_config_is_followed(self):
        (self.config.parent / "settings.config").write_text("process.ext.foo = 1\n")
        assignments, report = self.read("includeConfig('settings.config')\n")
        self.assertEqual(["foo"], [a.name for a in assignments])
        self.assertEqual([], report)

    def test_parameter_references_are_read_as_groovy(self):
        def analyze(source):
            items = lint_meta_config.code(lint_meta_config.lex(source))
            return lint_meta_config.analyze_expression(items)[:2]

        self.assertEqual(({"a"}, True), analyze("\"${params.a ?: '}'}\""))
        self.assertEqual(({"x"}, True), analyze('"${params.x ? "it\'s" : ""}"'))
        self.assertEqual((set(), True), analyze('"\\$params.foo"'))
        self.assertEqual(({"scale"}, True), analyze("params.scale * 1e-5"))
        self.assertEqual(set(), analyze("meta.params.foo")[0])
        self.assertEqual(({"count"}, True), analyze("1..params.count"))
        self.assertEqual(({"key"}, False), analyze("params[params.key]"))
        self.assertEqual((set(), False), analyze("params.get(variable)"))
        self.assertEqual(({"mode"}, True), analyze("\"${params['mode']}\""))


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

    def issues(self, config=None, ignore=()):
        if config is not None:
            (self.workflow / "nextflow.config").write_text(config)

        return lint_meta_config.lint_component(self.workflow, set(ignore))

    def assertIssueCount(self, expected, issues, text, level=None):
        count = sum(text in msg and (not level or lvl == level) for lvl, msg in issues)
        self.assertEqual(expected, count, f"{text!r} in {issues}")

    def test_aliases_constants_and_different_parameter_name(self):
        issues = self.issues(
            "params { value = null }\n"
            "process {\n"
            "  withName: 'PARENT:FIRST' { ext.required = false }\n"
            "  withName: 'PARENT:SECOND' { ext.required = params.value }\n"
            "}\n"
        )
        self.assertIssueCount(0, issues, "ext.required", "error")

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
        self.assertIssueCount(1, issues, "SECOND: mandatory ext.required", "error")
        self.assertIssueCount(1, issues, "undefined ext.not_real", "warning")
        self.assertIssueCount(0, issues, "FIRST: mandatory")
        self.assertIssueCount(0, issues, "image")

    def test_missing_config_still_checks_mandatory(self):
        issues = self.issues()
        self.assertIssueCount(1, issues, "no nextflow.config", "warning")
        self.assertIssueCount(2, issues, "mandatory ext.required", "error")

    def test_newline_separated_includes_and_dangling_alias(self):
        (self.workflow / "main.nf").write_text(
            "include {\n  EXAMPLE as FIRST\n  EXAMPLE as SECOND\n}"
            " from '../../modules/example/main'\n"
            "include { EXAMPLE as } from '../../modules/example/main'\n"
            "workflow PARENT {}\n"
        )
        issues = self.issues("process {}\n")
        self.assertIssueCount(1, issues, "FIRST: mandatory ext.required")
        self.assertIssueCount(1, issues, "SECOND: mandatory ext.required")
        self.assertIssueCount(1, issues, "malformed include declaration")

    def test_process_scope_ext_binds_every_process_but_root_ext_does_not(self):
        self.assertEqual([], self.issues("process.ext.required = 1\n"))
        issues = self.issues("ext.required = 1\n")
        self.assertIssueCount(2, issues, "mandatory ext.required")

    def test_included_configs_regex_and_undefined_parameter(self):
        (self.workflow / "settings.config").write_text(
            "process {\n"
            " withName: '.*:FIRST' { ext.required = params.absent }\n"
            " withName: '.*:SECOND' { ext.required = 'ok' }\n"
            "}\n"
        )
        issues = self.issues('includeConfig "settings.config"\n')
        self.assertIssueCount(1, issues, "undefined params.absent", "error")
        self.assertIssueCount(1, issues, "FIRST: mandatory ext.required", "error")
        self.assertIssueCount(0, issues, "SECOND: mandatory")

    def test_included_config_params_can_satisfy_a_binding(self):
        (self.workflow / "settings.config").write_text(
            "params { value = 'provided' }\n"
            "process { withName: '.*' { ext.required = params.value } }\n"
        )
        self.assertEqual([], self.issues('includeConfig "settings.config"\n'))

    def test_only_closures_can_use_later_parameter_declarations(self):
        (self.workflow / "settings.config").write_text("params.mode = 'blur'\n")
        bindings = (
            "process {\n"
            " ext.optional = { params.mode }()\n"
            " withName: FIRST { ext.required = params.mode }\n"
            " withName: SECOND { ext.required = ({ params.mode }) }\n"
            "}\n"
        )
        include = "includeConfig 'settings.config'\n"
        issues = self.issues(bindings + include)
        self.assertIssueCount(2, issues, "params.mode before", "error")
        self.assertIssueCount(1, issues, "FIRST: mandatory ext.required")
        self.assertIssueCount(0, issues, "SECOND")
        self.assertEqual([], self.issues(include + bindings))

    def test_literal_parameter_lookups_resolve_the_key_not_the_method(self):
        (self.workflow / "meta.yml").write_text("params: {mode: {default: blur}}\n")
        for lookup in ('params["{}"]', "params.get('{}')"):
            with self.subTest(lookup=lookup):
                config = "params.mode = 'blur'\nprocess.ext.required = " + lookup
                self.assertEqual([], self.issues(config.format("mode")))
                issues = self.issues(config.format("typo"))
                self.assertIssueCount(1, issues, "undefined params.typo", "error")
                self.assertIssueCount(2, issues, "mandatory ext.required")

    def test_included_config_defaults_are_not_compared_as_local_params(self):
        (self.workflow / "settings.config").write_text("params { inherited = 1 }\n")
        issues = self.issues('includeConfig "settings.config"\n')
        self.assertIssueCount(0, issues, "inherited:")

    def test_multiline_closure_with_declared_parameter(self):
        (self.workflow / "meta.yml").write_text("params: [value]\n")
        config = "params.value = null\nprocess.ext.required = {\n    params.value\n}\n"
        self.assertEqual([], self.issues(config))

    def test_assignment_can_continue_on_the_next_line(self):
        (self.workflow / "meta.yml").write_text("params: [value]\n")
        config = "params.value = null\nprocess.ext.required =\n    params.value\n"
        self.assertEqual([], self.issues(config))

    def test_multiline_operators_keep_the_right_operand(self):
        (self.workflow / "meta.yml").write_text("params: {mode: {default: 3}}\n")
        for operator in (">", "<", "%"):
            with self.subTest(operator=operator):
                issues = self.issues(
                    "params.mode = 3\n"
                    f"process.ext.required = params.mode {operator} // continued\n"
                    "    params.typo ? 1 : 2\n"
                )
                self.assertIssueCount(1, issues, "undefined params.typo")
                self.assertIssueCount(2, issues, "mandatory ext.required")

    def test_opening_brace_can_follow_a_header_and_comments(self):
        (self.workflow / "meta.yml").write_text("params: {mode: {default: blur}}\n")
        issues = self.issues(
            "params\n{ mode = 'blur' }\n"
            "process\n// process options\n{\n"
            " withName: '.*' // both processes\n"
            " { ext.required = params.mode }\n"
            "}\n"
        )
        self.assertEqual([], issues)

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
        self.assertIssueCount(1, issues, "includeConfig cycle", "error")
        self.assertIssueCount(0, issues, "mandatory ext.required")

    def test_parameter_text_in_literal_does_not_become_a_binding(self):
        issues = self.issues("process.ext.required = 'params.not_a_binding'\n")
        self.assertEqual([], issues)

    def test_interpolated_parameter_reference_is_checked(self):
        issues = self.issues('process.ext.required = "${params.missing}"\n')
        self.assertIssueCount(1, issues, "undefined params.missing")

    def test_selector_precedence_beats_later_generic_assignment(self):
        issues = self.issues(
            "process {\n"
            " withName: 'PARENT:FIRST' { ext.required = 1 }\n"
            " withName: 'EXAMPLE' { ext.required = null }\n"
            " withName: 'PARENT:SECOND' { ext.required = 2 }\n"
            "}\n"
        )
        self.assertEqual([], issues)

    def test_repeated_selector_blocks_merge_in_first_selector_order(self):
        issues = self.issues(
            "process {\n"
            " withName: 'PARENT:.*' { cpus = 2 }\n"
            " withName: 'PARENT:FIRST' { ext.required = null }\n"
            " withName: 'PARENT:.*' { ext.required = 2 }\n"
            "}\n"
        )
        self.assertIssueCount(1, issues, "FIRST: mandatory ext.required")
        self.assertIssueCount(0, issues, "SECOND: mandatory ext.required")

    def test_inactive_and_empty_blocks_do_not_set_selector_order(self):
        for prefix in (
            "profiles { off { process { withName: 'PARENT:.*' { cpus = 2 } } } }",
            "process { withName: 'PARENT:.*' {\n // ext.required = 2\n} }",
        ):
            with self.subTest(prefix=prefix):
                issues = self.issues(
                    prefix + "\nprocess {\n"
                    " withName: 'PARENT:FIRST' { ext.required = 1 }\n"
                    " withName: 'PARENT:.*' { ext.required = null }\n"
                    "}\n"
                )
                self.assertIssueCount(2, issues, "mandatory ext.required")

    def test_java_character_class_in_slashy_selector(self):
        issues = self.issues(
            r"process { withName: /PARENT:\p{Upper}+/ { ext.required = 1 } }"
        )
        self.assertEqual([], issues)

    def test_unsupported_java_selector_is_not_a_malformed_regex(self):
        issues = self.issues(
            "process {\n"
            " ext.required = 1\n"
            " withName: /PARENT:\\p{IsLatin}+/ { ext.optional = 1 }\n"
            " withName: /PARENT:[/ { ext.optional = 2 }\n"
            "}\n"
        )
        self.assertEqual(["warning", "error"], [level for level, _ in issues])
        self.assertIn("cannot be checked statically", issues[0][1])
        self.assertIn("invalid process selector", issues[1][1])

    def test_slashy_interpolation_checks_references_and_keeps_regex_anchors(self):
        issues = self.issues(
            "process {\n"
            " ext.required = /end$/\n"
            " ext.optional = /file_${params.typo}_\\$params.other/\n"
            "}\n"
        )
        self.assertEqual(
            [
                "ext.optional binds undefined params.other",
                "ext.optional binds undefined params.typo",
            ],
            [msg for _, msg in issues],
        )

    def test_missing_dependency_is_reported_with_other_errors(self):
        with (self.workflow / "main.nf").open("a") as main:
            main.write("include { MISSING } from '../../modules/missing/main'\n")
        issues = self.issues("process { withName: 'PARENT:MISSING' { ext.x = 1 } }\n")
        self.assertIssueCount(1, issues, "included main.nf does not exist")
        self.assertIssueCount(2, issues, "mandatory ext.required")
        self.assertIssueCount(0, issues, "matches no included process")

    def test_dynamic_mandatory_expression_is_not_assumed_covered(self):
        issues = self.issues("process.ext.required = task.value\n")
        self.assertIssueCount(2, issues, "cannot be checked statically", "warning")
        self.assertIssueCount(2, issues, "mandatory ext.required", "error")

    def test_unknown_expression_with_declared_param_is_not_assumed_covered(self):
        issues = self.issues(
            "params { value = null }\n"
            "process { withName: '.*' { ext.required = task.value + params.value } }\n"
        )
        self.assertIssueCount(2, issues, "cannot be checked statically")
        self.assertIssueCount(2, issues, "mandatory ext.required")

    def test_negated_selector_applies_through_other_names_as_in_nextflow(self):
        for selector in ("!PARENT:FIRST", "!FIRST", "!EXAMPLE"):
            with self.subTest(selector=selector):
                config = f"process {{ withName: '{selector}' {{ ext.required = 1 }} }}"
                self.assertEqual([], self.issues(config))

        # Only FIRST has all three names excluded by this pattern.
        issues = self.issues(
            "process { withName: '!(PARENT:FIRST|FIRST|EXAMPLE)' { ext.required = 1 } }\n"
        )
        self.assertEqual(1, len(issues))
        self.assertIn("PARENT:FIRST: mandatory ext.required", issues[0][1])

    def test_ignored_options_need_no_documentation_but_are_still_analyzed(self):
        issues = self.issues(
            "process.ext.required = 1\n"
            "process.ext.prefix = 'out'\n"
            "process.ext.when = params.typo\n",
            ignore=lint_meta_config.DEFAULT_IGNORE,
        )
        self.assertEqual([("error", "ext.when binds undefined params.typo")], issues)

    def test_comments_do_not_end_a_continued_line(self):
        issues = self.issues(
            "params { flag = true }\n"
            "process {\n"
            " withName: 'PARENT:FIRST' {\n"
            "   ext.required = params.flag ? // note\n"
            "     params.MISSING : 'x'\n"
            " }\n"
            " withName: 'PARENT:SECOND' {\n"
            "   ext.required = // note\n"
            "     'ok'\n"
            " }\n"
            "}\n"
        )
        self.assertIssueCount(1, issues, "undefined params.MISSING")
        self.assertIssueCount(0, issues, "SECOND")

    def test_constant_expressions_bind_a_mandatory_option(self):
        issues = self.issues(
            "process {\n"
            ' withName: \'PARENT:FIRST\' { ext.required = "a" + "b" }\n'
            ' withName: \'PARENT:SECOND\' { ext.required = """hello""" }\n'
            "}\n"
        )
        self.assertEqual([], issues)
        self.assertEqual([], self.issues("process.ext.required = { 2 + 3 * 4 }\n"))

    def test_unset_constant_expressions_do_not_bind_a_mandatory_option(self):
        for value in ("(null)", "false ? 1 : null", "('')", '"" + ""'):
            with self.subTest(value=value):
                issues = self.issues(f"process.ext.required = {value}\n")
                self.assertIssueCount(2, issues, "mandatory ext.required")

    def test_only_top_level_include_statements_are_imports(self):
        (self.workflow / "main.nf").write_text(
            "include { EXAMPLE as FIRST; EXAMPLE as SECOND } from '../../modules/example/main'\n"
            "params.include = false\n"
            "workflow PARENT {\n"
            "    def include = params.include\n"
            "    if (include) { ch.include { it } }\n"
            "}\n"
        )
        self.assertEqual([], self.issues("process.ext.required = 1\n"))

    def test_unmatched_selector_is_reported_once_at_its_first_binding(self):
        issues = self.issues(
            "process {\n"
            " withName: '.*' { ext.required = 1 }\n"
            " withName: 'NOPE' {\n"
            "   ext.required = 2\n"
            "   ext.optional = 'x'\n"
            " }\n"
            "}\n"
        )
        self.assertEqual(
            [("warning", "process selector 'NOPE' matches no included process", 4)],
            [(level, msg, msg.line) for level, msg in issues],
        )

    def test_unreadable_module_metadata_leaves_selectors_matched(self):
        (self.module / "meta.yml").write_text("- not a mapping\n")
        issues = self.issues(
            "process { withName: 'PARENT:FIRST' { ext.required = 1 } }\n"
        )
        reason = "meta.yml must contain a mapping at its top level"
        self.assertEqual([("error", f"cannot read module metadata: {reason}")], issues)

    def test_overridden_binding_is_still_checked(self):
        issues = self.issues(
            "process {\n"
            " withName: '.*' { ext.required = params.typo }\n"
            " withName: 'PARENT:.*' { ext.required = 1 }\n"
            "}\n"
        )
        self.assertEqual(
            [("error", "ext.required binds undefined params.typo")], issues
        )


class CliTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.root = Path(self.temp_dir.name)
        self.good = self.root / "good"
        self.good.mkdir()
        (self.good / "main.nf").write_text("process TEST {}\n")
        (self.good / "meta.yml").write_text("args: []\n")
        (self.good / "nextflow.config").write_text(
            "process.ext.surprise = 1\nprocess.ext.other = 2\n"
        )
        self.script = Path(lint_meta_config.__file__).resolve()

    def run_lint(self, *args):
        return subprocess.run(
            [sys.executable, self.script, *args],
            text=True,
            capture_output=True,
            cwd=self.root,
            check=False,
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
        self.assertIn("path errors: 1", result.stdout)
        tap = report.read_text()
        self.assertIn("1..2", tap)
        self.assertEqual(2, tap.count("not ok "))
        self.assertEqual(
            2, len(yaml.safe_load(tap.split("  ---\n")[1].split("  ...")[0])["issues"])
        )

    def test_absolute_inputs_have_relative_names_in_console_and_tap(self):
        (self.good / "nextflow.config").write_text("includeConfig('missing.config')\n")
        report = self.root / "report.tap"
        paths = self.good, self.root / "missing", "good"
        result = self.run_lint("--tap", report, "--github-actions", *paths)
        self.assertEqual(1, result.returncode)
        tap = report.read_text()
        self.assertNotIn(str(self.root), result.stdout + tap)
        self.assertIn("✗ good\n", result.stdout)
        self.assertIn("✗ missing\n", result.stdout)
        self.assertIn("::error file=good/missing.config::", result.stdout)
        self.assertIn("1..2\nnot ok 1 - good\n", tap)
        self.assertIn("not ok 2 - missing\n", tap)
        self.assertIn("1 components checked, 1 with issues", result.stdout)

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
        self.assertIn("cannot write TAP report missing/report.tap", result.stderr)

    def test_console_entry_point_propagates_lint_error(self):
        code = "import sys; from scripts.lint_meta_config import main; sys.exit(main())"
        result = subprocess.run(
            [sys.executable, "-c", code, self.good],
            text=True,
            capture_output=True,
            cwd=self.root,
            env={**os.environ, "PYTHONPATH": str(self.script.parent.parent)},
            check=False,
        )
        self.assertEqual(1, result.returncode)
        self.assertIn("surprise", result.stdout)

    def test_github_command_escaping(self):
        message = lint_meta_config.Message("bad%\nvalue", Path("one,two:name"))

        with StringIO() as output, redirect_stdout(output):
            lint_meta_config.github_annotation("error", message)
            self.assertIn("one%2Ctwo%3Aname", output.getvalue())
            self.assertIn("bad%25%0Avalue", output.getvalue())

    def test_missing_metadata_is_an_error_for_explicit_and_discovered_components(self):
        (self.good / "meta.yml").unlink()
        for path in (self.good, self.root):
            with self.subTest(path=path):
                result = self.run_lint(path)
                self.assertEqual(1, result.returncode)
                self.assertIn("no meta.yml", result.stdout)


if __name__ == "__main__":
    unittest.main()
