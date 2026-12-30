#!/usr/bin/env python3
"""Check that the meta.yml and the nextflow.config of nf-neuro components declare the same parameters
with the same default values.

Modules
    meta.yml `args:`  <->  `process.ext.<name>` assignments of the module nextflow.config.
    The config default of an option is the value of its active line (`ext.name = value`). A commented
    line (`// ext.name = null`) has no default, unless its note gives the value the module uses when
    the option is unset (`// default: value`).

Subworkflows
    meta.yml `params:` (or `args:` if there is no `params:` section)  <->  `params` of the subworkflow
    nextflow.config. Params inherited from included configs are not checked here: each component
    documents its own nextflow.config. Mandatory process `args` in included module metadata must be
    bound to a constant or an already declared parameter; closures may use later declarations.
    Only `process.ext` settings reach processes. Undocumented `ext` bindings are warnings unless
    ignored; their parameter references are always checked. Local config includes and nested
    subworkflows are followed.

Config reading
    Blocks are flattened to dotted keys as Nextflow does: `params { a = 1 }` is `params.a`, and
    `process { withName: 'X' { ext.b = 2 } }` is `process.ext.b` bound to the `X` selector. Unsupported
    blocks, such as conditionals, are not evaluated and warn if they may set `params` or `process.ext`
    keys. Modules and subworkflows share the same rules: an active line wins over a commented one,
    and a name defined twice (both active or both commented) is reported as a duplicate.

Rules
    - every parameter of the config is documented in the meta.yml, and the other way around;
    - the default of the meta.yml (absent = no default) equals the default of the config;
    - no default, null, "" and "None" are equivalent; for a boolean, so is `false`;
    - numbers are compared by value (1 == 1.0 == "1"), lists element by element;
    - a default computed at runtime (closure, interpolated string) cannot be compared: it is reported as
        a warning when the meta.yml announces a value, and accepted when the meta.yml has no default;
    - a component without a nextflow.config is a warning, while existing components are migrated;
        --require-config turns it into an error;
    - a truncated `// default:` note in a config is an error;
    - an option documented in the meta.yml but only commented in the nextflow.config is a warning (an
        error if its default also differs, with the line marked as commented); --no-commented-warning
        turns this warning off;
    - `mandatory: true` marks an option the component cannot run without: it has no default in the
        meta.yml nor in the nextflow.config (an error otherwise), and a module main.nf stops with an
        `error` or `assert` naming it when it is unset (a warning otherwise, the check is textual);
        omitting the key means optional, so `mandatory: false` is a warning and any other value an error.

usage
    nf-neuro-lint-meta-config [PATH ...]      components or folders to scan (default: modules subworkflows)
                                        each component must contain main.nf and meta.yml, and should
                                        contain a nextflow.config (required with --require-config)
    exit code 1 if an error is found (or a warning, with --strict)
    --tap PATH writes a TAP report; --github-actions also emits GitHub annotations
"""

import argparse
import os
import pathlib
import re
import sys
from dataclasses import dataclass

import yaml

DEFAULT_IGNORE = ["when", "prefix", "args", "args2", "args3"]
COMPONENT_FILES = ("main.nf", "meta.yml")
# sentinel for a key absent from the meta.yml, distinct from `null`
NO_DEFAULT = object()

# Groovy lexing: string literals, one token per match, and slashy regex literals
STRING = (
    r'"""(?:\\[\s\S]|(?!""")[^\\])*"""'
    r"|'''(?:\\[\s\S]|(?!''')[^\\])*'''"
    r'|"(?:\\[\s\S]|[^"\\])*"'
    r"|'(?:\\[\s\S]|[^'\\])*'"
)
IDENTIFIER = r"[A-Za-z_]\w*"
NUMBER = r"\d+(?:\.\d+)?(?:[eE][-+]?\d+)?"
NUMERIC_EXPRESSION = re.compile(rf"[-+]?{NUMBER}(?:(?:[-+*/%]|\.\.<?)[-+]?{NUMBER})+")
TOKEN = re.compile(
    rf"(?P<newline>\n)|[^\S\n]+|(?P<comment>//[^\n]*)|(?P<block>/\*[\s\S]*?\*/)"
    rf"|(?P<string>{STRING})|(?P<unclosed>/\*|\"\"\"|'''|[\"'])"
    rf"|(?P<word>{IDENTIFIER}|{NUMBER})"
    rf"|(?P<operator>\.\.<?|>>>=|<<=|>>=|\*\*=|==~|<=>|===|!==|[=!<>]=|=~|[-+*/%&|^]=|\S)"
)
SLASHY = re.compile(r"/(?:\\.|[^/\\])*/")
# Groovy string escapes; any other escaped character keeps its backslash
ESCAPE = re.compile(r"\\(u+[0-9a-fA-F]{4}|[0-3][0-7]{2}|[0-7]{1,2}|\r?\n|.)")
ESCAPES = dict(zip("bfnrst\\'\"$", "\b\f\n\r \t\\'\"$"))
# Groovy keywords opening a statement block, not a config scope: `else { ... }`
KEYWORDS = ("else", "try", "finally", "do")

# Java POSIX character classes used in withName patterns
JAVA_CLASSES = {
    "Upper": "A-Z",
    "Lower": "a-z",
    "Alpha": "A-Za-z",
    "Digit": "0-9",
    "Alnum": "A-Za-z0-9",
    "XDigit": "0-9A-Fa-f",
}

# flattened config keys checked by the linter; a root `ext.*` does not reach processes
KEY = re.compile(r"process\.ext\.(?P<ext>\w+)|params\.(?P<param>\w+)")


# ----------------------------------------------------------------------------- types
class Message(str):
    """A diagnostic message with an optional source location."""

    def __new__(cls, text, path=None, line=None):
        obj = super().__new__(cls, text)
        obj.path, obj.line = path, line
        return obj


class Report(list):
    """(level, Message) pairs; messages without a location are attached to `path`."""

    def __init__(self, path=None):
        super().__init__()
        self.path = path

    def add(self, level, text, path=None, line=None):
        self.append((level, Message(text, path or self.path, line)))

    def error(self, *args):
        self.add("error", *args)

    def warning(self, *args):
        self.add("warning", *args)

    def unchecked(self, what, path, line):
        self.warning(f"{what} cannot be checked statically", path, line)


@dataclass(frozen=True)
class Token:
    """A Groovy lexeme; a newline is a token of its own, a `//` comment keeps its slashes."""

    value: str
    line: int
    string: bool = False
    comment: bool = False


class Computed(str):
    """A config default that is only known at runtime (closure, interpolated string, expression)."""


@dataclass(frozen=True)
class Assignment:
    """An `ext.*` or `params.*` assignment; `note` is the trailing comment of a commented line."""

    kind: str  # "ext" or "param"
    name: str
    expression: tuple  # code tokens of the assigned value
    selector: str | None  # the enclosing withName pattern
    path: pathlib.Path
    line: int
    note: str | None = None
    block: int = -1  # config order of the first withName block of `selector`

    @property
    def commented(self):
        return self.note is not None

    @property
    def default_note(self):
        return self.commented and re.match(r"default:\s*(.*)$", self.note)

    @property
    def default(self):
        """The assigned value, or the value of the `// default:` note of a commented line."""
        if not self.commented:
            return parse_value(text(self.expression))

        return parse_value(self.default_note.group(1)) if self.default_note else None

    @property
    def malformed(self):
        """True if the `// default:` note of a commented line is truncated."""
        try:
            if self.default_note:
                bracket_pairs(lex(self.default_note[1]))
        except ValueError:
            return True

        return False


@dataclass(frozen=True)
class Process:
    """A module process reached from a subworkflow. `qualified` is the `WORKFLOW:ALIAS` path that
    withName selectors can match, `metadata` the meta.yml of the module."""

    name: str
    alias: str
    qualified: str
    metadata: pathlib.Path


# ----------------------------------------------------------------------------- groovy tokens
def lex(text, tolerant=False):
    """Tokenize Groovy, keeping line comments and newlines. In tolerant mode (used to read the
    content of a comment) unclosed strings run to the end and `/*` opens no block comment.
    """
    out, pos, line = [], 0, 1

    while pos < len(text):
        kind, value = (m := TOKEN.match(text, pos)).lastgroup, m.group()
        # STRING ends a GString at the first quote of a string nested in a `${...}` part
        if value.startswith('"') and (end := gstring_end(text, pos)):
            kind, value = "string", text[pos:end]

        if value == "/":
            # a regex literal where an operand is expected: `x =~ /.../`, `withName: /.../`
            operand = not out or (
                not out[-1].comment and out[-1].value[-1] in "~(:=,[{?!&|"
            )
            if operand and (slashy := SLASHY.match(text, pos)):
                kind, value = "string", slashy.group()

        if tolerant and value.startswith("/*"):
            kind, value = "operator", "/"
        elif kind == "unclosed":
            if not tolerant:
                what = "block comment" if value == "/*" else "string"
                raise ValueError(f"line {line}: unclosed {what}")

            kind, value = "string", text[pos:]

        if kind == "comment":
            out.append(Token(value, line, comment=True))
        elif kind == "block":
            out.extend(Token("\n", line + n) for n in range(value.count("\n")))
        elif kind:
            out.append(Token(value, line, string=kind == "string"))

        pos, line = pos + len(value), line + value.count("\n")

    return out


def gstring_end(source, pos):
    """End of the double-quoted string starting at `pos`, read through its `${...}` parts, which
    can hold braces and nested strings; None if it is not closed."""
    quote = '"""' if source.startswith('"""', pos) else '"'
    i = pos + len(quote)

    while i is not None and i < len(source):
        if source.startswith(quote, i):
            return i + len(quote)

        if source[i] == "\\":
            i += 2
        elif source.startswith("${", i):
            i = interpolation_end(source, i + 2)
        else:
            i += 1

    return None


def interpolation_end(source, pos):
    """End of the `${...}` part whose code starts at `pos`, past its closing brace; None if it is
    not closed."""
    depth = 1

    while depth and pos is not None:
        if source.startswith('"', pos):
            pos = gstring_end(source, pos)
            continue

        m = TOKEN.match(source, pos)
        if m is None or m.lastgroup == "unclosed":
            return None

        if m.lastgroup == "operator":
            depth += (m.group() == "{") - (m.group() == "}")

        pos = m.end()

    return pos


def code(tokens, newlines=False):
    """The tokens without comments, and without newlines unless asked."""
    return [t for t in tokens if not t.comment and (newlines or t.value != "\n")]


def next_code(items, i, end):
    """Index of the next token other than a comment or newline, or `end` if there is none."""
    while i < end and (items[i].comment or items[i].value == "\n"):
        i += 1

    return i


def text(tokens):
    """The source of the tokens, whitespace dropped."""
    return "".join(t.value for t in tokens)


def dotted(tokens):
    """The `a.b.c` key spelled by the tokens, or None if they are not identifiers joined by dots
    (e.g. `def name`)."""
    words = " ".join(t.value for t in tokens)
    if re.fullmatch(rf"{IDENTIFIER}( \. {IDENTIFIER})*", words):
        return words.replace(" ", "")

    return None


def bracket_pairs(items):
    """{index of an opening bracket: index of its closing bracket}; ValueError if unbalanced."""
    opened, pairs = [], {}

    for i, token in enumerate(items):
        if token.string or token.comment:
            continue

        if token.value in ("(", "[", "{"):
            opened.append(i)
        elif token.value in (")", "]", "}"):
            expected = {")": "(", "]": "[", "}": "{"}[token.value]
            if not opened or items[opened[-1]].value != expected:
                raise ValueError(f"line {token.line}: unbalanced brackets")

            pairs[opened.pop()] = i

    if opened:
        raise ValueError(f"line {items[opened[-1]].line}: unbalanced brackets")

    return pairs


def statement_end(items, start, end, pairs):
    """Index of the newline or `;` ending the statement at `start`, across continued lines: a line
    ends with an operator or the next one starts with `?:+&|.`, comments aside."""
    i = start
    after_operator = start > 0 and items[start - 1].value == "="

    while i < end:
        i = pairs.get(i, i)
        token = items[i]
        if token.value == ";":
            break

        if token.value == "\n":
            j = next_code(items, i + 1, end)
            if not after_operator and (j == end or items[j].value[0] not in "?:+&|."):
                break

            i = j
            continue

        if not token.comment:
            after_operator = not token.string and token.value[-1] in "?:+-*/%&|^=.!~<>"

        i += 1

    return i


# ----------------------------------------------------------------------------- values
def decode_escape(match):
    escape = match[1]
    if escape.endswith("\n"):
        return ""
    if escape.startswith("u") and len(escape) > 1:
        return chr(int(escape[-4:], 16))
    if escape[0] in "01234567":
        return chr(int(escape, 8))

    return ESCAPES.get(escape, match[0])


def slashy_value(source):
    """A slashy string only escapes `/`; a trailing `$` can be a regex anchor."""
    body = source[1:-1].replace("\\/", "/")
    return Computed(source) if re.search(r"\$[A-Za-z_{]", body) else body


def parse_value(source):
    """Turn a config literal into a Python value; anything else is returned as Computed."""
    v = source.strip()

    if v.startswith("[") and v.endswith("]"):
        try:
            tokens = code(lex(v[1:-1]))
            bracket_pairs(tokens)
        except ValueError:
            return Computed(v)

        parts, depth = [[]], 0

        for t in tokens:
            if not t.string:
                depth += (t.value in "([{") - (t.value in ")]}")

            if t.value == "," and depth == 0 and not t.string:
                parts.append([])
            else:
                parts[-1].append(t)

        items = [parse_value(text(p)) for p in (parts if parts[-1] else parts[:-1])]
        return Computed(v) if any(isinstance(x, Computed) for x in items) else items

    if v in ("true", "false", "null"):
        return {"true": True, "false": False, "null": None}[v]
    if re.fullmatch(r"[-+]?\d+", v):
        return int(v)
    if re.fullmatch(r"[-+]?(\d+\.\d*|\.\d+|\d+)([eE][-+]?\d+)?", v):
        return float(v)
    if re.fullmatch(STRING, v):
        width = 3 if v[:3] in ('"""', "'''") else 1
        body = v[width:-width]
        if v[0] == '"' and re.search(r"(?<!\\)(?:\\\\)*\$", body):
            return Computed(v)  # an interpolated GString

        return ESCAPE.sub(decode_escape, body)

    return Computed(v)


def as_number(v):
    if isinstance(v, bool):
        return None

    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def show(v):
    if v is NO_DEFAULT or v is None:
        return "no default"
    if isinstance(v, bool):
        return str(v).lower()
    if isinstance(v, Computed):
        return f"{v} (computed)"
    if isinstance(v, str):
        return f'"{v}"'
    if isinstance(v, list):
        return "[" + ", ".join("null" if x is None else show(x) for x in v) + "]"

    return str(v)


def unset(v):
    """True for the values that mean "no default": absent, null, an empty string, or a "None" string."""
    return (
        v is NO_DEFAULT
        or v is None
        or (isinstance(v, str) and v.strip() in ("", "None", "none", "null"))
    )


def same(m, c):
    """True if the meta.yml default `m` and the config default `c` are equal under the rules of the
    module docstring; Computed values are handled by `compare`."""
    if isinstance(m, str) and m.strip().startswith("[") and isinstance(c, list):
        m = parse_value(m)  # a list written as a string in the meta.yml

    if isinstance(m, list) or isinstance(c, list):
        return (
            isinstance(m, list)
            and isinstance(c, list)
            and len(m) == len(c)
            and all(same(a, b) for a, b in zip(m, c))
        )
    if unset(m) or unset(c):
        return unset(m) and unset(c)
    if isinstance(m, bool) or isinstance(c, bool):
        return str(m).lower() == str(c).lower()

    nm, nc = as_number(m), as_number(c)
    if nm is not None and nc is not None:
        return nm == nc

    return str(m) == str(c)


def compare(meta_type, m, c):
    """None if the meta.yml and config defaults agree, 'error' or 'warning' otherwise."""
    if isinstance(c, Computed):
        return None if unset(m) else "warning"

    is_bool = isinstance(m, bool) or isinstance(c, bool)
    is_bool = is_bool or str(meta_type).lower() in ("bool", "boolean")
    if is_bool and (unset(m) or m is False) and (unset(c) or c is False):
        return None

    return None if same(m, c) else "error"


# ----------------------------------------------------------------------------- config
def selector_pattern(tokens):
    """The pattern of the `: selector` tokens that follow `withName`, read from a name, a quoted
    string or a slashy regex literal; Computed when it is only known at runtime."""
    if len(tokens) != 2 or tokens[0].value != ":":
        return Computed(text(tokens))

    token = tokens[1]
    if not token.string:
        return token.value
    if token.value.startswith("/"):
        return slashy_value(token.value)

    return parse_value(token.value)


def selector_regex(selector):
    """(negated, pattern) of a withName selector; a leading `!` negates it, as in Nextflow."""
    negated = selector.startswith("!")
    pattern = selector[1:].strip() if negated else selector
    in_class = False

    def expand(match):
        nonlocal in_class
        if match[0] in ("[", "]"):
            in_class = match[0] == "["

        chars = JAVA_CLASSES.get(match[2])
        if not chars or (in_class and match[1] == "P"):
            return match[0]
        if in_class:
            return chars

        return f"[{'^' if match[1] == 'P' else ''}{chars}]"

    if "\\p{" in pattern or "\\P{" in pattern:
        pattern = re.sub(r"\\([pP])\{(\w+)\}|\\.|\[|\]", expand, pattern)

    return negated, re.compile(pattern)


def read_config(path, report, stack=(), prefix="", selector=None, blocks=None):
    """Every `ext.*` and `params.*` assignment of a config and of its local includes, including the
    commented ones, in file order. `blocks` numbers the withName patterns by their first block,
    across includes."""
    path, blocks = path.resolve(), {} if blocks is None else blocks

    if path in stack:
        report.error("includeConfig cycle", path)
        return []

    try:
        items = lex(path.read_text())
        pairs = bracket_pairs(items)
    except (OSError, UnicodeError, ValueError) as e:
        report.error(f"cannot parse config: {file_error(e)}", path)
        return []

    stack = (*stack, path)
    found = []

    def record(prefix, target, expression, line, selector, note=None):
        """Keep the assignment if its `target` tokens, prefixed, spell a key checked by the
        linter."""
        name = dotted(target)
        if not name:
            return

        key = prefix + name
        # Even a non-ext setting establishes order, but an empty or inactive block does not.
        if selector is not None and note is None and key.startswith("process."):
            blocks.setdefault(selector, len(blocks))

        if match := KEY.fullmatch(key):
            kind = match.lastgroup
            expr, block = tuple(expression), blocks.get(selector, -1)
            found.append(
                Assignment(kind, match[kind], expr, selector, path, line, note, block)
            )

    def scan(start, end, prefix, selector):
        """Record the assignments of items[start:end], descending into blocks with the key of the
        block added to `prefix` (or its pattern as `selector`, for a withName block)."""
        i = start

        while i < end:
            token = items[i]

            if token.comment and (i == 0 or items[i - 1].value == "\n"):
                body = lex(token.value[2:], tolerant=True)
                words = code(body)

                if "=" in (values := [t.value for t in words]):
                    split = values.index("=")
                    note = next((t.value[2:].strip() for t in body if t.comment), "")
                    target, expression = words[:split], words[split + 1 :]
                    record(prefix, target, expression, token.line, selector, note)

            if token.comment or token.value in ("\n", ";"):
                i += 1
                continue

            if token.value == "includeConfig":
                stop = statement_end(items, i + 1, end, pairs)
                value = code(items[i + 1 : stop])
                if len(value) == 3 and (value[0].value, value[2].value) == ("(", ")"):
                    value = value[1:2]  # includeConfig('file.config')

                literal = len(value) == 1 and value[0].string
                target = parse_value(value[0].value) if literal else Computed("")

                if isinstance(target, Computed):
                    report.unchecked("dynamic includeConfig", path, token.line)
                else:
                    child = path.parent / target
                    found.extend(
                        read_config(child, report, stack, prefix, selector, blocks)
                    )

                i = stop
                continue

            head = i
            while i < end and items[i].value not in ("=", "{", "\n", ";"):
                # an `if (a == b)` condition or an `[...]` index is skipped whole
                i = pairs.get(i, i) + 1

            if i == end:
                break

            words = code(items[head:i])
            if items[i].value == "=":
                stop = statement_end(items, i + 1, end, pairs)
                record(prefix, words, code(items[i + 1 : stop]), token.line, selector)
                i = stop
                continue

            brace = next_code(items, i, end)
            if brace == end or items[brace].value != "{":
                i += 1
                continue

            stop, key = pairs[brace], text(words)
            pattern = selector_pattern(words[1:]) if token.value == "withName" else None

            if isinstance(pattern, Computed):
                report.unchecked("dynamic process selector", path, token.line)
            elif pattern is not None:
                try:
                    selector_regex(pattern)
                except re.error as e:
                    if e.msg.startswith(
                        ("bad escape \\p", "bad escape \\P", "bad escape \\Q")
                    ):
                        report.warning(
                            f"Java selector {pattern!r} cannot be checked statically: {e}",
                            path,
                            token.line,
                        )
                    else:
                        report.error(f"invalid process selector: {e}", path, token.line)
                else:
                    scan(brace + 1, stop, prefix, pattern)
            elif re.fullmatch(r"\w+", key) and key not in KEYWORDS:
                scan(brace + 1, stop, f"{prefix}{key}.", selector)
            else:
                markers = {"ext", "params", "includeConfig"}
                if prefix in ("params.", "process.ext."):
                    markers.add("=")
                if any(t.value in markers for t in items[brace + 1 : stop]):
                    report.unchecked(f"config block {key!r}", path, token.line)

            i = stop + 1

    scan(0, len(items), prefix, selector)
    return found


def fold(assignments):
    """({name: assignment used}, duplicate definitions, commented-only names, assignments with a
    truncated note) of assignments in file order: an active line wins over a commented one, and a
    name defined twice in the same state is a duplicate, its last definition used."""
    used, duplicates, malformed = {}, [], []

    for a in assignments:
        if previous := used.get(a.name):
            if a.commented == previous.commented:
                duplicates.append(a)
            elif a.commented:
                continue

        used[a.name] = a
        if a.malformed:
            malformed.append(a)

    inactive = {name for name, a in used.items() if a.commented}
    return used, duplicates, inactive, malformed


# ----------------------------------------------------------------------------- meta.yml
def load_meta(path):
    """The meta.yml as a mapping ({} for an empty file); ValueError for any other top-level type."""
    meta = yaml.safe_load(path.read_text())
    if meta is not None and not isinstance(meta, dict):
        raise ValueError("meta.yml must contain a mapping at its top level")

    return meta or {}


def meta_entries(meta, sections):
    """({name: (type, default, mandatory)}, section) from the first of `sections` in the meta.yml.
    `default` and `mandatory` are NO_DEFAULT when the key is absent."""
    section = next((s for s in sections if s in meta), sections[0])
    entries = meta.get(section)

    if entries is None:
        entries = []
    elif isinstance(entries, dict):
        entries = [entries]
    elif not isinstance(entries, list):
        raise ValueError(f"meta.yml `{section}:` must be a list or mapping")

    out = {}

    for entry in entries:
        if isinstance(entry, str):
            entry = {entry: None}

        if entry is not None and not isinstance(entry, dict):
            raise ValueError(f"meta.yml `{section}:` entries must be names or mappings")

        for name, spec in (entry or {}).items():
            if not isinstance(name, str):
                raise ValueError(f"meta.yml `{section}:` option names must be strings")

            spec = spec if isinstance(spec, dict) else {}
            out[name] = (
                spec.get("type"),
                spec.get("default", NO_DEFAULT),
                spec.get("mandatory", NO_DEFAULT),
            )

    return out, section


# ----------------------------------------------------------------------------- component discovery
def find_components(paths):
    """Folders with a main.nf or meta.yml, excluding tests below each search root."""
    found = set()

    for root in map(pathlib.Path, paths):
        if any((root / f).exists() for f in COMPONENT_FILES):
            found.add(root)
            continue

        for p in root.rglob("*"):
            if p.name in COMPONENT_FILES and "tests" not in p.relative_to(root).parts:
                found.add(p.parent)

    return sorted(found)


def is_subworkflow(component):
    """True if the nearest `modules` or `subworkflows` folder on the component path is
    `subworkflows`; folders above the checkout do not count."""
    kinds = [p for p in component.resolve().parts if p in ("modules", "subworkflows")]
    return kinds[-1:] == ["subworkflows"]


# ----------------------------------------------------------------------------- subworkflow bindings
def included_processes(component, report):
    """(processes a subworkflow main.nf reaches through local includes, nested ones included,
    whether every include could be followed)."""
    processes, issues = [], len(report)

    def walk(path, prefix, stack):
        """Collect the processes included by a main.nf; `prefix` is the qualified name of its
        workflow, read from the file itself at the top level."""
        path = path.resolve()
        if path in stack:
            report.error("subworkflow include cycle", path)
            return

        try:
            items = code(lex(path.read_text()))
            pairs = bracket_pairs(items)
        except (OSError, UnicodeError, ValueError) as e:
            report.error(f"cannot read subworkflow imports: {file_error(e)}", path)
            return

        if not stack:
            names = [
                items[i + 1].value
                for i, t in enumerate(items[:-2])
                if t.value == "workflow" and not t.string and items[i + 2].value == "{"
            ]

            if len(names) != 1:
                report.warning(
                    "expected one named workflow; cannot resolve process paths", path
                )
                return

            prefix = names[0]

        depth = 0
        for i, token in enumerate(items):
            if not token.string:
                depth += (token.value in "([{") - (token.value in ")]}")

            # only a top-level statement imports: not `params.include` nor one in a workflow body
            top_level = not depth and not (i and items[i - 1].value == ".")
            if token.value != "include" or token.string or not top_level:
                continue

            if i + 1 == len(items) or items[i + 1].value != "{":
                report.unchecked("dynamic import", path, token.line)
                continue

            closing = pairs[i + 1]
            body = (
                t.value for t in items[i + 2 : closing] if t.value not in (";", ",")
            )
            names = " ".join(body)
            source = items[closing + 1 : closing + 3]

            if (
                not re.fullmatch(r"((?!as\b)\w+( as \w+)?( |$))*", names)
                or len(source) < 2
                or source[0].value != "from"
                or not source[1].string
            ):
                report.error("malformed include declaration", path, token.line)
                continue

            target = parse_value(source[1].value)
            if isinstance(target, Computed) or not target.startswith((".", "/")):
                report.unchecked("non-local or dynamic import", path, token.line)
                continue

            target = path.parent / target
            if target.is_dir():
                target = target / "main.nf"
            elif target.suffix != ".nf":
                target = target.with_name(target.name + ".nf")

            if not target.is_file():
                report.error(
                    f"included main.nf does not exist: {display(target)}",
                    path,
                    token.line,
                )
                continue

            folder = target.resolve().parent
            for name, alias in re.findall(r"(\w+)(?: as (\w+))?", names):
                alias = alias or name
                if is_subworkflow(folder):
                    walk(target, f"{prefix}:{alias}", (*stack, path))
                else:
                    processes.append(
                        Process(name, alias, f"{prefix}:{alias}", folder / "meta.yml")
                    )

    walk(component / "main.nf", "", ())
    # walk only reports an include it cannot follow
    return processes, len(report) == issues


def binding_body(items):
    """Strip enclosing parentheses and closure braces. Only a whole closure defers the lookup:
    `({ params.x })` is deferred, `{ params.x }()` is not."""
    pairs = bracket_pairs(items)
    start, end, deferred = 0, len(items), False
    while start < end and items[start].value in ("(", "{") and pairs[start] == end - 1:
        deferred |= items[start].value == "{"
        start, end = start + 1, end - 1

    return items[start:end], deferred


def binding_value(items):
    """Fold simple constant bindings without treating the source of an expression as its value."""
    items, _ = binding_body(items)
    if len(items) == 1 and items[0].string and items[0].value.startswith("/"):
        return slashy_value(items[0].value)

    if len(items) >= 3:
        tokens = [t.value for t in items]
        if (
            tokens[0] in ("true", "false")
            and tokens[1] == "?"
            and tokens.count("?") == tokens.count(":") == 1
        ):
            i = tokens.index(":")
            if i > 2:
                branch = items[2:i] if tokens[0] == "true" else items[i + 1 :]
                return binding_value(branch)

        if len(items) % 2 and all(op == "+" for op in tokens[1::2]):
            values = [parse_value(v) for v in tokens[::2]]
            if all(type(v) is str for v in values):
                return "".join(values)

    return parse_value(text(items))


def analyze_expression(items):
    """(referenced params, whether only literals and params are used, parsed constant) of an `ext`
    value. A parameter lookup needs a literal key; other method calls, variables and `task.*` are
    not statically checkable."""

    def interpolations(content, slashy):
        """The sources interpolated in a GString content (`${...}` or `$name.path`), or None if a
        `$` starts neither; ValueError if a `${` is not closed."""
        found, i = [], 0

        while i < len(content):
            if content[i] == "\\" and not slashy:
                i += 2
            elif content[i] != "$":
                i += 1
            elif content.startswith("{", i + 1):
                start, i = i + 2, interpolation_end(content, i + 2)
                if i is None:
                    raise ValueError("unclosed interpolation")

                found.append(content[start : i - 1])
            elif m := re.match(rf"{IDENTIFIER}(\.{IDENTIFIER})*", content[i + 1 :]):
                found.append(m.group())
                i += 1 + m.end()
            elif slashy:
                i += 1
            else:
                return None

        return found

    def inspect(tokens):
        """(params referenced, supported) of tokens, recursing into GString interpolations."""
        refs, supported, i = set(), True, 0

        while i < len(tokens):
            token, previous = tokens[i], tokens[i - 1].value if i else ""
            i += 1

            if token.string and token.value.startswith(('"', "/")):
                width = 3 if token.value.startswith('"""') else 1
                content = token.value[width:-width]
                sources = interpolations(content, token.value[0] == "/")
                supported &= sources is not None

                for source in sources or ():
                    nested_refs, nested_supported = inspect(code(lex(source)))
                    refs |= nested_refs
                    supported &= nested_supported
            elif token.value == "params" and previous != ".":
                match [t.value for t in tokens[i : i + 5]]:
                    case ["[", key, "]", *_]:
                        name, size = parse_value(key), 3
                    case [".", "get", "(", key, ")"]:
                        name, size = parse_value(key), 5
                    case [".", _, "(", *_]:
                        supported = False  # a method name is not a parameter
                        continue
                    case [".", key, *_] if re.fullmatch(IDENTIFIER, key):
                        name, size = key, 2
                    case _:
                        supported = False
                        continue

                if type(name) is str:
                    refs.add(name)
                    i += size
                else:
                    supported = False  # still inspect the dynamic key for references
            elif not (
                token.string
                or token.value in ("true", "false", "null", "..", "..<")
                or re.fullmatch(NUMBER + r"|[()\[\]{}?:+\-*/%<>=!&|,]+", token.value)
            ):
                supported = False

        return refs, supported

    tokens = code(items)
    return (*inspect(tokens), binding_value(tokens))


def selector_rank(selector, process):
    """How specifically a withName selector names the process (3 qualified name, 2 alias, 1 name,
    0 no selector), or -1 if it does not match. As in Nextflow, each name is matched on its own, so
    `!PARENT:FIRST` still applies to PARENT:FIRST through its alias and name."""
    if selector is None:
        return 0

    negated, pattern = selector_regex(selector)
    for rank, name in ((3, process.qualified), (2, process.alias), (1, process.name)):
        if bool(pattern.fullmatch(name)) != negated:
            return rank

    return -1


def lint_bindings(component, report, assignments, ignore):
    """Check the `ext` bindings of a subworkflow config against the modules it includes; options in
    `ignore` need no documentation. As in Nextflow, a process takes its most specific selector;
    among equals, the selector whose first block comes last, then its last binding."""
    processes, resolved = included_processes(component, report)
    active = [a for a in assignments if not a.commented]
    all_params = {a.name for a in active if a.kind == "param"}
    config = component / "nextflow.config"
    fallback = config if config.exists() else component / "main.nf"
    metadata, bindings, unmatched, declared = {}, [], {}, set()

    for path in dict.fromkeys(p.metadata for p in processes):
        try:
            metadata[path] = meta_entries(load_meta(path), ["args"])[0]
        except (OSError, UnicodeError, yaml.YAMLError, ValueError) as e:
            report.error(f"cannot read module metadata: {file_error(e)}", path)

    # Check every binding once in config order, even if a later assignment overrides it.
    for b in active:
        if b.kind == "param":
            declared.add(b.name)
            continue

        if b.selector is not None:
            unmatched.setdefault(b.selector, b)

        try:
            refs, supported, value = analyze_expression(b.expression)
        except ValueError as e:
            report.error(f"ext.{b.name} has malformed expression: {e}", b.path, b.line)
            bindings.append((b, False, False))
            continue

        missing = refs - declared
        if missing:
            _, deferred = binding_body(b.expression)
            if deferred:
                missing -= all_params

        for name in sorted(missing):
            reason = f"undefined params.{name}"
            if name in all_params:
                reason = f"params.{name} before its declaration"

            report.error(f"ext.{b.name} binds {reason}", b.path, b.line)

        if isinstance(value, Computed):
            supported = supported and bool(refs or NUMERIC_EXPRESSION.fullmatch(value))
            covered = supported and not missing
        else:
            covered = not unset(value)

        bindings.append((b, supported, covered))

    for process in processes:
        documented, effective = metadata.get(process.metadata), {}
        ranked = sorted(
            (selector_rank(b.selector, process), b.block, i)
            for i, (b, _, _) in enumerate(bindings)
        )

        for rank, _, i in ranked:
            if rank < 0:
                continue

            b = bindings[i][0]
            effective[b.name] = bindings[i]
            unmatched.pop(b.selector, None)

            if documented is None or b.name in documented or b.name in ignore:
                continue

            report.warning(
                f"{process.qualified}: undefined ext.{b.name} (not in {display(process.metadata)})",
                b.path,
                b.line,
            )

        if documented is None:
            continue  # its meta.yml cannot be read, as already reported

        for name, (_, _, mandatory) in documented.items():
            if mandatory is not True:
                continue

            path, line = fallback, None
            if name in effective:
                b, supported, covered = effective[name]
                if not supported:
                    report.unchecked(f"{process.qualified}: ext.{name}", b.path, b.line)

                if covered:
                    continue

                path, line = b.path, b.line

            report.error(
                f"{process.qualified}: mandatory ext.{name} has no constant or declared-param binding",
                path,
                line,
            )

    if not resolved:
        return  # a selector can name a process of an include that could not be followed

    for selector, b in unmatched.items():
        report.warning(
            f"process selector {selector!r} matches no included process", b.path, b.line
        )


# ----------------------------------------------------------------------------- linting
def stops_on(items, pairs, name):
    """True if Groovy code calls `error` or `assert` naming the option, in the statement itself or in
    the condition of the `if` it belongs to."""
    word = re.compile(rf"\b{re.escape(name)}\b")
    stops = [i for i, t in enumerate(items) if t.value in ("error", "assert")]

    for i in stops:
        statement = items[i : statement_end(items, i + 1, len(items), pairs)]
        if any(
            word.search(t.value)
            for t in statement
            if not t.value.startswith(('"""', "'''"))
        ):
            return True

    for i, token in enumerate(items[:-1]):
        if token.value != "if" or items[i + 1].value != "(":
            continue

        end = pairs[i + 1]
        if not any(word.search(t.value) for t in items[i + 2 : end]):
            continue

        body = next_code(items, end + 1, len(items))
        if body < len(items) and items[body].value == "{":
            if any(body < j < pairs[body] for j in stops):
                return True
        elif any(end < j and items[j].line == token.line for j in stops):
            return True

    return False


def lint_component(component, ignore, warn_commented=True, require_config=False):
    """Report of one component folder: files present, meta.yml and nextflow.config in agreement,
    `mandatory` options enforced and, for a subworkflow, its `ext` bindings."""
    cfg, meta_path, main_path = (
        component / f for f in ("nextflow.config", "meta.yml", "main.nf")
    )
    report, subworkflow, meta = Report(cfg), is_subworkflow(component), None

    if not main_path.is_file():
        report.error("no main.nf", main_path)

    if not cfg.is_file():
        suffix = "" if require_config else " (component not migrated yet)"
        report.add(
            "error" if require_config else "warning", f"no nextflow.config{suffix}"
        )

    if not meta_path.is_file():
        report.error("no meta.yml", meta_path)
    else:
        try:
            meta = load_meta(meta_path)
        except (OSError, UnicodeError, yaml.YAMLError) as e:
            report.error(
                f"meta.yml is not valid YAML or cannot be read: {file_error(e)}",
                meta_path,
            )
        except ValueError as e:
            report.error(str(e), meta_path)

    assignments = []
    if cfg.is_file() and (meta is not None or subworkflow):
        assignments = read_config(cfg, report)
    if subworkflow and main_path.is_file():
        lint_bindings(component, report, assignments, ignore)
    if meta is None or not cfg.is_file():
        return report

    kind, skip = ("param", set()) if subworkflow else ("ext", ignore)
    try:
        documented, section = meta_entries(
            meta, ["params", "args"] if subworkflow else ["args"]
        )
    except ValueError as e:
        report.error(str(e), meta_path)
        return report

    documented = {k: v for k, v in documented.items() if k not in skip}
    local = cfg.resolve()
    used, duplicates, inactive, malformed = fold(
        a
        for a in assignments
        if a.path == local and a.kind == kind and a.name not in skip
        # a commented param only counts when the meta.yml documents it
        and not (subworkflow and a.commented and a.name not in documented)
    )

    # one warning per name, on its last duplicate definition
    for a in {a.name: a for a in duplicates}.values():
        report.warning(
            f"{a.name}: defined several times in nextflow.config, the last one is used",
            a.path,
            a.line,
        )

    for a in malformed:
        report.error(
            f"{a.name}: the `// default:` note of nextflow.config is truncated",
            a.path,
            a.line,
        )

    for name in sorted(used.keys() - documented.keys()):
        report.error(
            f"{name}: {kind} in nextflow.config, missing from meta.yml `{section}:`",
            meta_path,
        )

    for name in sorted(documented.keys() - used.keys()):
        report.error(
            f"{name}: documented in meta.yml `{section}:`, missing from nextflow.config"
        )

    common = sorted(used.keys() & documented.keys())
    main_scan = None
    if (
        not subworkflow
        and main_path.is_file()
        and any(documented[n][2] is True for n in common)
    ):
        try:
            items = code(lex(main_path.read_text()), newlines=True)
            main_scan = items, bracket_pairs(items)
        except (OSError, UnicodeError) as e:
            report.error(f"cannot read main.nf: {file_error(e)}", main_path)
        except ValueError as e:
            report.error(f"cannot parse main.nf: {e}", main_path)

    for name in common:
        meta_type, meta_default, mandatory = documented[name]
        a, config_default = used[name], used[name].default
        state = " (commented)" if name in inactive else ""

        if mandatory is False:
            report.warning(
                f"{name}: `mandatory: false` is implied when the key is omitted, remove it",
                meta_path,
            )
        elif mandatory is True:
            if not unset(meta_default):
                report.error(
                    f"{name}: mandatory, but meta.yml gives a default: {show(meta_default)}",
                    meta_path,
                )

            if not unset(config_default):
                report.error(
                    f"{name}: mandatory, but nextflow.config gives a default: {show(config_default)}{state}",
                    a.path,
                    a.line,
                )

            if main_scan and not stops_on(*main_scan, name):
                report.warning(
                    f"{name}: mandatory, but main.nf has no `error` or `assert` naming it",
                    main_path,
                )
        elif mandatory is not NO_DEFAULT:
            got = "null" if mandatory is None else show(mandatory)
            report.error(
                f"{name}: `mandatory` must be `true` (or omitted), got {got}", meta_path
            )

        if level := compare(meta_type, meta_default, config_default):
            differs = f"nextflow.config: {show(config_default)}{state}, meta.yml: {show(meta_default)}"
            report.add(level, f"{name}: default differs, {differs}", a.path, a.line)
        elif state and warn_commented:
            report.warning(
                f"{name}: documented in meta.yml `{section}:`, commented in nextflow.config",
                a.path,
                a.line,
            )

    return report


# ----------------------------------------------------------------------------- reporting
def github_escape(text, property_value=False):
    """Escape text for a GitHub Actions workflow command, its message or a property value."""
    text = str(text).replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    if property_value:
        text = text.replace(":", "%3A").replace(",", "%2C")

    return text


def display(path):
    """Show paths relative to the working directory, unless they are on another drive."""
    try:
        return os.path.relpath(path)
    except ValueError:
        return str(path)


def file_error(error):
    """Keep filenames in I/O errors relative, just like their annotation locations."""
    if isinstance(error, OSError) and error.filename:
        return f"{display(error.filename)}: {error.strerror}"

    return str(error)


def location(message):
    """{"file": ..., "line": ...} with the known parts of the location of a message."""
    if not isinstance(message, Message):
        return {}

    found = {"file": display(message.path)} if message.path else {}
    if message.line:
        found["line"] = message.line

    return found


def github_annotation(level, message):
    """Print a `::error` or `::warning` workflow command, located when the message is."""
    properties = ",".join(
        f"{k}={github_escape(v, True)}" for k, v in location(message).items()
    )
    print(
        f"::{level}{' ' + properties if properties else ''}::{github_escape(message)}"
    )


def write_tap(path, results, strict):
    """Write a TAP 13 report, one test per component with its issues as a YAML diagnostic block. A
    component fails on an error, or on any issue when strict."""
    with path.open("w", encoding="utf-8") as report:
        print(f"TAP version 13\n1..{len(results)}", file=report)
        for number, (component, issues) in enumerate(results, 1):
            failed = any(level == "error" or strict for level, _ in issues)
            name = display(component).replace("\\", "\\\\").replace("#", "\\#")
            name = name.replace("\r", " ").replace("\n", " ")
            print(f"{'not ok' if failed else 'ok'} {number} - {name}", file=report)

            if issues:
                details = [
                    {"severity": lvl, "message": str(msg), **location(msg)}
                    for lvl, msg in issues
                ]
                dump = yaml.safe_dump(
                    {"issues": details}, allow_unicode=True, sort_keys=False
                )
                block = "\n".join(f"  {line}" for line in dump.splitlines())
                print(f"  ---\n{block}\n  ...", file=report)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument(
        "paths",
        nargs="*",
        default=["modules", "subworkflows"],
        help="component folders, or folders to scan (default: modules subworkflows)",
    )
    parser.add_argument(
        "--ignore",
        action="append",
        metavar="NAME",
        help="skip documentation checks for a module option, repeatable "
        f"(default: {' '.join(DEFAULT_IGNORE)})",
    )
    parser.add_argument("--strict", action="store_true", help="fail on warnings too")
    parser.add_argument(
        "--require-config",
        action="store_true",
        help="a component without a nextflow.config is an error (default: a warning, during the migration)",
    )
    parser.add_argument(
        "--no-commented-warning",
        dest="warn_commented",
        action="store_false",
        help="do not warn about options documented in the meta.yml but commented in the "
        "nextflow.config (a differing default is still an error)",
    )
    parser.add_argument(
        "--quiet", action="store_true", help="only print components with issues"
    )
    parser.add_argument(
        "--tap",
        metavar="PATH",
        type=pathlib.Path,
        help="also write a TAP report for test-summary tools",
    )
    parser.add_argument(
        "--github-actions",
        action="store_true",
        help="also emit GitHub Actions error and warning annotations",
    )
    args = parser.parse_args()

    ignore = set(DEFAULT_IGNORE) | set(args.ignore or [])

    # results follow the order of the paths; a component found twice is checked once
    results, components = [], set()
    for p in map(pathlib.Path, args.paths):
        if not p.is_dir():
            message = Message("path is not an existing directory", p)
            results.append((p, [("error", message)]))
            continue

        for component in find_components([p.resolve()]):
            if component in components:
                continue

            components.add(component)
            issues = lint_component(
                component, ignore, args.warn_commented, args.require_config
            )
            results.append((component, issues))

    if not results:
        message = Message("no component with a meta.yml found")
        results.append(("discovery", [("error", message)]))

    n_err = n_warn = n_bad = 0
    for comp, issues in results:
        errors = sum(level == "error" for level, _ in issues)
        if comp in components:
            n_err += errors
            n_warn += len(issues) - errors
            n_bad += bool(issues)

        if issues or not args.quiet:
            print(f"{'✗' if errors else '!' if issues else '✓'} {display(comp)}")

        for level, msg in issues:
            print(f"    {'error  ' if level == 'error' else 'warning'} {msg}")
            if args.github_actions:
                github_annotation(level, msg)

    # an invalid path or a failed discovery is not a component, but still fails the run
    summary = f"{len(components)} components checked, {n_bad} with issues: {n_err} errors, {n_warn} warnings"
    if n_path := len(results) - len(components):
        summary += f"; path errors: {n_path}"

    print(f"\n{summary}")

    if args.tap:
        try:
            write_tap(args.tap, results, args.strict)
        except (OSError, UnicodeError) as e:
            reason = e.strerror if isinstance(e, OSError) else str(e)
            message = Message(f"cannot write TAP report {display(args.tap)}: {reason}")
            print(f"error: {message}", file=sys.stderr)
            if args.github_actions:
                github_annotation("error", message)

            return 1

    return 1 if n_err or n_path or (args.strict and n_warn) else 0


if __name__ == "__main__":
    sys.exit(main())
