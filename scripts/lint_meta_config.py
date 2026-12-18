#!/usr/bin/env python3
"""Check that the meta.yml and the nextflow.config of nf-neuro components declare the same parameters
with the same default values.

Modules
    meta.yml `args:`  <->  `ext.<name>` assignments of the module nextflow.config.
    The config default of an option is the value of its active line (`ext.name = value`). A commented
    line (`// ext.name = null`) has no default, unless its note gives the value the module uses when
    the option is unset (`// default: value`).

Subworkflows
    meta.yml `params:` (or `args:` if there is no `params:` section)  <->  `params` of the subworkflow
    nextflow.config. Params inherited from included configs are not checked here: each component
    documents its own nextflow.config. Mandatory process `args` in included module metadata must be
    bound to a constant or a declared parameter. Undefined `ext` bindings are warnings. Local config
    includes and nested subworkflows are followed.

Config reading
    Blocks are flattened to dotted keys as Nextflow does: `params { a = 1 }` is `params.a`, and
    `process { withName: 'X' { ext.b = 2 } }` is `process.ext.b` bound to the `X` selector. Modules and
    subworkflows share the same rules: an active line wins over a commented one, and a name defined
    twice (both active or both commented) is reported as a duplicate.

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
import pathlib
import re
import sys
from dataclasses import dataclass

import yaml

DEFAULT_IGNORE = ["when", "prefix", "args", "args2", "args3"]
# sentinel for a key absent from the meta.yml, distinct from `null`
NO_DEFAULT = object()

# Groovy lexing: string literals, one token per match, and slashy regex literals
STRING = (
    r'"""(?:\\.|(?!""")[\s\S])*"""'
    r"|'''(?:\\.|(?!''')[\s\S])*'''"
    r'|"(?:\\.|[^"\\])*"'
    r"|'(?:\\.|[^'\\])*'"
)
TOKEN = re.compile(
    rf"(?P<newline>\n)|[^\S\n]+|(?P<comment>//[^\n]*)|(?P<block>/\*[\s\S]*?\*/)"
    rf"|(?P<string>{STRING})|(?P<unclosed>/\*|\"\"\"|'''|[\"'])"
    rf"|(?P<word>[A-Za-z_]\w*|\d+(?:\.\d+)?)|(?P<operator>\S)"
)
SLASHY = re.compile(r"/(?:\\.|[^/\\])*/")

# flattened config keys checked by the linter
KEY = re.compile(r"(?:process\.)?ext\.(?P<ext>\w+)|params\.(?P<param>\w+)")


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


@dataclass(frozen=True)
class Token:
    """A Groovy lexeme; a newline is a token of its own, a `//` comment keeps its slashes."""

    value: str
    line: int
    string: bool = False
    comment: bool = False
    standalone: bool = False  # a comment alone on its line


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
    out, pos, line, has_code = [], 0, 1, False

    while pos < len(text):
        kind, value = (m := TOKEN.match(text, pos)).lastgroup, m.group()
        if value == "/" and out and out[-1].value in ("~", "("):  # noqa: SIM102
            if slashy := SLASHY.match(text, pos):  # a regex literal: `x =~ /.../`
                kind, value = "string", slashy.group()

        if tolerant and value.startswith("/*"):
            kind, value = "operator", "/"
        elif kind == "unclosed":
            if not tolerant:
                what = "block comment" if value == "/*" else "string"
                raise ValueError(f"line {line}: unclosed {what}")

            kind, value = "string", text[pos:]

        if kind == "comment":
            out.append(Token(value, line, comment=True, standalone=not has_code))
        elif kind == "block":
            out.extend([Token("\n", line + n) for n in range(value.count("\n"))])
        elif kind:
            out.append(Token(value, line, string=kind == "string"))

        if "\n" in value and kind != "string":
            has_code = False
        elif kind in ("string", "word", "operator"):
            has_code = True

        pos, line = pos + len(value), line + value.count("\n")

    return out


def code(tokens, newlines=False):
    """The tokens without comments, and without newlines unless asked."""
    return [t for t in tokens if not t.comment and (newlines or t.value != "\n")]


def text(tokens):
    """The source of the tokens, whitespace dropped."""
    return "".join(t.value for t in tokens)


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
    """Index of the newline or `;` ending the statement at `start`, across continued lines."""
    i = start

    while i < end:
        if i in pairs:
            i = pairs[i] + 1
            continue

        if not items[i].comment and items[i].value in ("\n", ";"):
            following = i + 1
            while following < end and items[following].value == "\n":
                following += 1

            previous = i - 1
            while previous >= start and items[previous].value == "\n":
                previous -= 1

            continued = (
                previous >= 0 and items[previous].value in tuple("?:+-*/&|=.")
            ) or (following < end and items[following].value in tuple("?:+&|."))

            if items[i].value == ";" or not continued:
                break

        i += 1

    return i


# ----------------------------------------------------------------------------- values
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
    if m := re.fullmatch(r"'((?:[^'\\]|\\.)*)'", v):
        return m.group(1).replace("\\'", "'")

    m = re.fullmatch(r'"((?:[^"\\]|\\.)*)"', v)
    if m and "$" not in m.group(1):
        return m.group(1).replace('\\"', '"')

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
def selector_regex(selector):
    """(negated, pattern) of a withName selector; a leading `!` negates it, as in Nextflow."""
    negated = selector.startswith("!")
    return negated, re.compile(selector[1:].strip() if negated else selector)


def read_config(path, report, stack=(), prefix="", selector=None):
    """Every `ext.*` and `params.*` assignment of a config and of its local includes, including the
    commented ones, in file order."""
    path = path.resolve()

    if path in stack:
        report.error("includeConfig cycle", path)
        return []

    try:
        items = lex(path.read_text())
        pairs = bracket_pairs(items)
    except (OSError, UnicodeError, ValueError) as e:
        report.error(f"cannot parse config: {e}", path)
        return []

    found = []

    def record(key, expression, line, selector, note=None):
        if match := KEY.fullmatch(key):
            kind = match.lastgroup
            found.append(
                Assignment(
                    kind, match[kind], tuple(expression), selector, path, line, note
                )
            )

    def scan(start, end, prefix, selector):
        """Record the assignments of items[start:end], descending into blocks with the key of the
        block added to `prefix` (or its pattern as `selector`, for a withName block)."""
        i = start

        while i < end:
            token = items[i]

            if token.comment and token.standalone:
                body = lex(token.value[2:], tolerant=True)
                words = code(body)

                if "=" in (values := [t.value for t in words]):
                    split = values.index("=")
                    note = next((t.value[2:].strip() for t in body if t.comment), "")
                    key = prefix + text(words[:split])
                    record(key, words[split + 1 :], token.line, selector, note)

            if token.comment or token.value in ("\n", ";"):
                i += 1
                continue

            if token.value == "includeConfig":
                stop = statement_end(items, i + 1, end, pairs)
                value = code(items[i + 1 : stop])
                literal = len(value) == 1 and value[0].string
                target = parse_value(value[0].value) if literal else Computed("")

                if isinstance(target, Computed):
                    report.warning(
                        "dynamic includeConfig cannot be checked statically",
                        path,
                        token.line,
                    )
                else:
                    stack_ = (*stack, path)
                    found.extend(
                        read_config(
                            path.parent / target, report, stack_, prefix, selector
                        )
                    )

                i = stop
                continue

            head = i
            while i < end and (
                items[i].comment or items[i].value not in ("=", "{", "\n", ";")
            ):
                i += 1

            if i == end:
                break

            key = text(code(items[head:i]))
            if items[i].value == "=":
                stop = statement_end(items, i + 1, end, pairs)
                record(prefix + key, code(items[i + 1 : stop]), token.line, selector)
                i = stop
                continue

            if items[i].value != "{":
                i += 1
                continue

            stop, parts = pairs[i], code(items[head:i])
            first = parts[0].value if parts else ""

            if first == "withName" and len(parts) == 3 and parts[1].value == ":":
                pattern = parts[2].value[1:-1] if parts[2].string else parts[2].value
                try:
                    selector_regex(pattern)
                except re.error as e:
                    report.error(f"invalid process selector: {e}", path, token.line)
                else:
                    scan(i + 1, stop, prefix, pattern)
            elif first == "withName":
                report.warning(
                    "dynamic process selector cannot be checked statically",
                    path,
                    token.line,
                )
            elif re.fullmatch(r"\w+", key):
                scan(i + 1, stop, f"{prefix}{key}.", selector)
            elif any(
                t.value in ("ext", "params", "includeConfig")
                for t in code(items[i:stop])
                if not t.string
            ):
                report.warning(
                    f"config block {key!r} cannot be checked statically",
                    path,
                    token.line,
                )

            i = stop + 1

    scan(0, len(items), prefix, selector)
    return found


def fold(assignments):
    """({name: default}, duplicates, commented-only names, truncated notes) of assignments in file
    order: an active line wins over a commented one, and a name defined twice in the same state is a
    duplicate whose last definition is used."""
    defaults, duplicates, inactive, malformed = {}, [], set(), []

    for a in assignments:
        if a.name in defaults:
            if a.commented and a.name not in inactive:
                continue

            if a.commented == (a.name in inactive):
                duplicates.append(a.name)

        defaults[a.name] = a.default
        (inactive.add if a.commented else inactive.discard)(a.name)

        if a.malformed:
            malformed.append(a.name)

    return defaults, duplicates, inactive, malformed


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
        entries = [{k: v} for k, v in entries.items()]

    if not isinstance(entries, list):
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
    """Component folders (holding a meta.yml) under the given paths, test folders excluded."""
    out = []

    for p in map(pathlib.Path, paths):
        if (p / "meta.yml").exists() or (p / "main.nf").exists():
            out.append(p)
        else:
            out += [
                m.parent
                for m in sorted(p.rglob("meta.yml"))
                if "tests" not in m.parent.parts
            ]

    return sorted(dict.fromkeys(out))


def is_subworkflow(component):
    return "subworkflows" in component.parts


# ----------------------------------------------------------------------------- subworkflow bindings
def included_processes(component, report):
    """The processes a subworkflow main.nf reaches through local includes, nested ones included."""
    processes = []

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
            report.error(f"cannot read subworkflow imports: {e}", path)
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

        for i, token in enumerate(items):
            if token.value != "include" or token.string:
                continue

            if i + 1 == len(items) or items[i + 1].value != "{":
                report.warning(
                    "dynamic import cannot be checked statically", path, token.line
                )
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
                report.warning(
                    "non-local or dynamic import cannot be checked statically",
                    path,
                    token.line,
                )
                continue

            target = path.parent / target
            if target.is_dir():
                target = target / "main.nf"
            elif target.suffix != ".nf":
                target = target.with_name(target.name + ".nf")

            if not target.is_file():
                report.error(
                    f"included main.nf does not exist: {target}", path, token.line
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
    return processes


def analyze_expression(items):
    """(referenced params, whether only literals and params are used, parsed constant) of an `ext`
    value; a closure `{ ... }` is read through its body. Anything else (variables, method calls,
    `task.*`) makes the expression unsupported, i.e. not statically checkable."""
    interpolation = re.compile(r"\$(?:\{([^}]*)\}|([A-Za-z_]\w*(?:\.\w+)*))")

    def inspect(tokens):
        """(params referenced, supported) of tokens, recursing into `${...}` interpolations."""
        refs, supported, i = set(), True, 0

        while i < len(tokens):
            token = tokens[i]
            i += 1

            if token.string and token.value.startswith('"'):
                width = 3 if token.value.startswith('"""') else 1
                content = token.value[width:-width]
                supported &= "$" not in interpolation.sub("", content)

                for match in interpolation.finditer(content):
                    nested_refs, nested_supported = inspect(
                        code(lex(match[1] or match[2]))
                    )
                    refs |= nested_refs
                    supported &= nested_supported
            elif (
                token.value == "params"
                and i + 1 < len(tokens)
                and tokens[i].value == "."
            ):
                if re.fullmatch(r"[A-Za-z_]\w*", tokens[i + 1].value):
                    refs.add(tokens[i + 1].value)
                    i += 2
                else:
                    supported = False
            elif not (
                token.string
                or token.value in ("true", "false", "null")
                or re.fullmatch(r"\d+(?:\.\d+)?|[()\[\]{}?:+\-*/%<>=!&|,]", token.value)
            ):
                supported = False

        return refs, supported

    value = text(items)
    if value.startswith("{") and value.endswith("}"):
        value = value[1:-1].strip()

    return (*inspect(code(items)), parse_value(value))


def selector_rank(selector, process):
    """How specifically a withName selector names the process (3 qualified name, 2 alias, 1 name,
    0 no selector), or -1 if it does not match."""
    if selector is None:
        return 0

    negated, pattern = selector_regex(selector)
    for rank, name in ((3, process.qualified), (2, process.alias), (1, process.name)):
        if bool(pattern.fullmatch(name)) != negated:
            return rank

    return -1


def lint_bindings(component, report, assignments):
    """Check the `ext` bindings of a subworkflow config against the modules it includes. As in
    Nextflow, a process takes the most specific selector, then the last one defined."""
    processes = included_processes(component, report)
    bindings = [a for a in assignments if a.kind == "ext" and not a.commented]
    params = {a.name for a in assignments if a.kind == "param" and not a.commented}
    config = component / "nextflow.config"
    fallback = config if config.exists() else component / "main.nf"
    metadata, matched, order = {}, set(), {}

    for path in dict.fromkeys(p.metadata for p in processes):
        try:
            metadata[path] = meta_entries(load_meta(path), ["args"])[0]
        except (OSError, UnicodeError, yaml.YAMLError, ValueError) as e:
            report.error(f"cannot read module metadata: {e}", path)

    for i, binding in enumerate(bindings):
        order.setdefault(binding.selector, i)

    for process in processes:
        if (documented := metadata.get(process.metadata)) is None:
            continue

        ranked = sorted(
            (selector_rank(b.selector, process), order[b.selector], i)
            for i, b in enumerate(bindings)
        )

        effective, analyses = {}, {}
        for rank, _, i in ranked:
            if rank < 0:
                continue

            b = effective[bindings[i].name] = bindings[i]
            matched.add(i)

            if b.name not in documented:
                report.warning(
                    f"{process.qualified}: undefined ext.{b.name} (not in {process.metadata})",
                    b.path,
                    b.line,
                )

        for name, b in effective.items():
            try:
                analyses[name] = analyze_expression(b.expression)
            except ValueError as e:
                report.error(
                    f"{process.qualified}: ext.{name} has malformed expression: {e}",
                    b.path,
                    b.line,
                )
                analyses[name] = set(), False, Computed("")

            for missing in sorted(analyses[name][0] - params):
                report.error(
                    f"{process.qualified}: ext.{name} binds undefined params.{missing}",
                    b.path,
                    b.line,
                )

        for name, (_, _, mandatory) in documented.items():
            if mandatory is not True:
                continue

            covered, b = False, effective.get(name)
            if b:
                refs, supported, value = analyses[name]
                covered = (refs and refs <= params and supported) or not (
                    isinstance(value, Computed) or unset(value)
                )
                if isinstance(value, Computed) and not (refs and supported):
                    report.warning(
                        f"{process.qualified}: ext.{name} cannot be checked statically",
                        b.path,
                        b.line,
                    )

            if not covered:
                path, line = (b.path, b.line) if b else (fallback, None)
                report.error(
                    f"{process.qualified}: mandatory ext.{name} has no constant or declared-param binding",
                    path,
                    line,
                )

    for i, b in enumerate(bindings):
        if i not in matched and b.selector is not None:
            report.warning(
                f"process selector {b.selector!r} matches no included process",
                b.path,
                b.line,
            )


# ----------------------------------------------------------------------------- linting
def stops_on(items, pairs, name):
    """True if Groovy code calls `error` or `assert` naming the option, in the statement itself or in
    the condition of the `if` it belongs to."""
    word = re.compile(rf"\b{re.escape(name)}\b")
    conditions = []

    for i, token in enumerate(items[:-1]):
        if (
            token.value != "if"
            or items[i + 1].value != "("
            or (end := pairs.get(i + 1)) is None
        ):
            continue

        body = end + 1
        while body < len(items) and items[body].value == "\n":
            body += 1

        close = (
            pairs.get(body) if body < len(items) and items[body].value == "{" else None
        )
        conditions.append((i, end, body, close, items[i + 2 : end]))

    for i, token in enumerate(items):
        if token.value not in ("error", "assert"):
            continue

        statement = items[i : statement_end(items, i + 1, len(items), pairs)]
        if any(
            word.search(t.value)
            for t in statement
            if not t.value.startswith(('"""', "'''"))
        ):
            return True

        for start, condition_end, body, close, condition in conditions:
            inside = (
                body < i < close
                if close is not None
                else (items[start].line == token.line and condition_end < i)
            )
            if inside and any(word.search(t.value) for t in condition):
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
                f"meta.yml is not valid YAML or cannot be read: {e}", meta_path
            )
        except ValueError as e:
            report.error(str(e), meta_path)

    assignments = []
    if cfg.is_file() and (meta is not None or subworkflow):
        assignments = read_config(cfg, report)
    if subworkflow and main_path.is_file():
        lint_bindings(component, report, assignments)
    if meta is None or not cfg.is_file():
        return report

    kind, skip = ("param", set()) if subworkflow else ("ext", ignore)
    try:
        documented, section = meta_entries(
            meta, ["params", "args"] if subworkflow else ["args"]
        )
    except ValueError as e:
        report.error(f"metadata or nextflow.config is malformed: {e}")
        return report

    documented = {k: v for k, v in documented.items() if k not in skip}
    local = cfg.resolve()
    defaults, duplicates, inactive, malformed = fold(
        a
        for a in assignments
        if a.path == local and a.kind == kind and a.name not in skip
        # a commented param only counts when the meta.yml documents it
        and not (subworkflow and a.commented and a.name not in documented)
    )

    for name in sorted(set(duplicates)):
        report.warning(
            f"{name}: defined several times in nextflow.config, the last one is used"
        )

    for name in sorted(set(malformed)):
        report.error(f"{name}: the `// default:` note of nextflow.config is truncated")

    for name in sorted(set(defaults) - set(documented)):
        report.error(
            f"{name}: {kind} in nextflow.config, missing from meta.yml `{section}:`",
            meta_path,
        )

    for name in sorted(set(documented) - set(defaults)):
        report.error(
            f"{name}: documented in meta.yml `{section}:`, missing from nextflow.config"
        )

    main_scan = None
    if (
        not subworkflow
        and main_path.is_file()
        and any(documented[n][2] is True for n in defaults if n in documented)
    ):
        try:
            items = code(lex(main_path.read_text()), newlines=True)
            main_scan = items, bracket_pairs(items)
        except (OSError, UnicodeError) as e:
            report.error(f"cannot read main.nf: {e}", main_path)
        except ValueError as e:
            report.error(f"cannot parse main.nf: {e}", main_path)

    for name in sorted(set(defaults) & set(documented)):
        meta_type, meta_default, mandatory = documented[name]
        config_default = defaults[name]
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
                    f"{name}: mandatory, but nextflow.config gives a default: {show(config_default)}{state}"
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
            report.add(level, f"{name}: default differs, {differs}")
        elif state and warn_commented:
            report.warning(
                f"{name}: documented in meta.yml `{section}:`, commented in nextflow.config"
            )

    return report


# ----------------------------------------------------------------------------- reporting
def github_escape(text, property_value=False):
    """Escape text for a GitHub Actions workflow command, its message or a property value."""
    text = str(text).replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    if property_value:
        text = text.replace(":", "%3A").replace(",", "%2C")

    return text


def location(message):
    """{"file": ..., "line": ...} with the known parts of the location of a message."""
    path, line = getattr(message, "path", None), getattr(message, "line", None)
    found = {}

    if path:
        try:
            found["file"] = str(
                path.resolve().relative_to(pathlib.Path.cwd().resolve())
            )
        except ValueError:
            found["file"] = str(path)

    if line:
        found["line"] = line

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
            name = str(component).replace("\\", "\\\\").replace("#", "\\#")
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
                print(
                    "  ---",
                    *(f"  {line}" for line in dump.splitlines()),
                    "  ...",
                    sep="\n",
                    file=report,
                )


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
        help=f"module option to skip, repeatable (default: {' '.join(DEFAULT_IGNORE)})",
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

    paths = [pathlib.Path(raw) for raw in args.paths]
    results = [
        (p, [("error", Message("path is not an existing directory", p))])
        for p in paths
        if not p.is_dir()
    ]

    components = find_components(p for p in paths if p.is_dir())
    if not components and not results:
        results.append(("discovery", [("error", "no component with a meta.yml found")]))

    results += [
        (c, lint_component(c, ignore, args.warn_commented, args.require_config))
        for c in components
    ]

    n_err = n_warn = n_bad = 0
    for comp, issues in results:
        errors = sum(level == "error" for level, _ in issues)
        n_err, n_warn, n_bad = (
            n_err + errors,
            n_warn + len(issues) - errors,
            n_bad + bool(issues),
        )

        if issues or not args.quiet:
            print(f"{'✗' if errors else '!' if issues else '✓'} {comp}")

        for level, msg in issues:
            print(f"    {'error  ' if level == 'error' else 'warning'} {msg}")
            if args.github_actions:
                github_annotation(level, msg)

    print(
        f"\n{len(components)} components checked, {n_bad} with issues: {n_err} errors, {n_warn} warnings"
    )

    if args.tap:
        try:
            write_tap(args.tap, results, args.strict)
        except (OSError, UnicodeError) as e:
            print(f"error: cannot write TAP report {args.tap}: {e}", file=sys.stderr)
            if args.github_actions:
                github_annotation("error", f"cannot write TAP report {args.tap}: {e}")
            return 1

    return 1 if n_err or (args.strict and n_warn) else 0


if __name__ == "__main__":
    sys.exit(main())
