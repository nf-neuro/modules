#!/usr/bin/env python3
"""Check that the meta.yml and the nextflow.config of nf-neuro components declare the same parameters
with the same default values.

Modules
    meta.yml `args:`  <->  `ext.<name>` lines of the module nextflow.config.
    The config default of an option is the value of its active line (`ext.name = value`). A commented
    line (`// ext.name = null`) has no default, unless its note gives the value the module uses when
    the option is unset (`// default: value`).

Subworkflows
    meta.yml `params:` (or `args:` if there is no `params:` section)  <->  `params {}` block of the
    subworkflow nextflow.config. Params inherited from included configs are not checked here: each
    component documents its own nextflow.config.

Rules
    - every parameter of the config is documented in the meta.yml, and the other way around;
    - the default of the meta.yml (absent = no default) equals the default of the config;
    - no default, null, "" and "None" are equivalent; for a boolean, so is `false`;
    - numbers are compared by value (1 == 1.0 == "1"), lists element by element;
    - a default computed at runtime (closure, interpolated string) cannot be compared: it is reported as
        a warning when the meta.yml announces a value, and accepted when the meta.yml has no default;
    - a component without a nextflow.config is a warning, while existing components are migrated;
        --require-config turns it into an error;
    - a truncated `// default:` note in a module config is an error;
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
"""
import argparse
import pathlib
import re
import sys

import yaml

DEFAULT_IGNORE = ["when", "prefix", "args", "args2", "args3"]


class Computed(str):
    """A config default that is only known at runtime (closure, interpolated string, expression)."""


# ----------------------------------------------------------------------------- config parsing
def split_comment(line):
    """Split a config line into (code, comment) on the first `//` outside of a string."""
    quote = None
    i = 0
    while i < len(line):
        c = line[i]
        if quote:
            if c == "\\":
                i += 1
            elif c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif line.startswith("//", i):
            return line[:i].rstrip(), line[i + 2:].strip()
        i += 1
    return line.rstrip(), ""


def strip_block_comments(text):
    """Blank out `/* ... */` comments outside of strings and `//` comments, keeping the line count."""
    out, quote, i = [], None, 0
    while i < len(text):
        c = text[i]
        if quote:
            if c == "\\":
                out.append(text[i:i + 2])
                i += 2
                continue
            if c == quote or c == "\n":
                quote = None
        elif c in "'\"":
            quote = c
        elif text.startswith("//", i):
            end = text.find("\n", i)
            end = len(text) if end < 0 else end
            out.append(text[i:end])
            i = end
            continue
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            end = len(text) if end < 0 else end + 2
            out.append("\n" * text.count("\n", i, end))
            i = end
            continue
        out.append(c)
        i += 1
    return "".join(out)


def split_items(text):
    """Split the inside of a list literal on top-level commas."""
    items, depth, quote, cur, i = [], 0, None, "", 0
    while i < len(text):
        c = text[i]
        if quote:
            if c == "\\":
                cur += text[i:i + 2]
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif c in "[(":
            depth += 1
        elif c in "])":
            depth -= 1
        elif c == "," and depth == 0:
            items.append(cur)
            cur = ""
            i += 1
            continue
        cur += c
        i += 1
    if cur.strip():
        items.append(cur)
    return items


def nesting(text):
    """(bracket depth, open quote or None) at the end of `text`."""
    depth, quote, i = 0, None, 0
    while i < len(text):
        c = text[i]
        if quote:
            if c == "\\":
                i += 1
            elif c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif c in "[({":
            depth += 1
        elif c in "])}":
            depth -= 1
        i += 1
    return depth, quote


def is_balanced(text):
    """False for a truncated literal: unclosed quote or bracket."""
    return nesting(text) == (0, None)


def parse_value(text):
    """Turn a config literal into a Python value; anything else is returned as Computed."""
    v = text.strip()
    if v.startswith("[") and v.endswith("]"):
        items = [parse_value(x) for x in split_items(v[1:-1])]
        return Computed(v) if any(isinstance(x, Computed) for x in items) else items
    if v == "true":
        return True
    if v == "false":
        return False
    if v == "null":
        return None
    if re.fullmatch(r"[-+]?\d+", v):
        return int(v)
    if re.fullmatch(r"[-+]?(\d+\.\d*|\.\d+|\d+)([eE][-+]?\d+)?", v):
        return float(v)
    m = re.fullmatch(r"'((?:[^'\\]|\\.)*)'", v)
    if m:
        return m.group(1).replace("\\'", "'")
    m = re.fullmatch(r'"((?:[^"\\]|\\.)*)"', v)
    if m and "$" not in m.group(1):
        return m.group(1).replace('\\"', '"')
    return Computed(v)


def module_config_defaults(path):
    """{option: default} for the `ext.*` lines of a module nextflow.config (active and commented),
    plus the options defined twice, the options whose `// default:` note is truncated, and the
    options that are only commented."""
    found, duplicates, malformed, inactive = {}, [], [], set()
    for raw in strip_block_comments(path.read_text()).splitlines():
        line = raw.strip()
        commented = line.startswith("//")
        if commented:
            line = line[2:].strip()
        code, note = split_comment(line)
        m = re.fullmatch(r"ext\.(\w+)\s*=\s*(.*)", code)
        if not m:
            continue
        name, value = m.groups()
        if name in found:
            if commented and name not in inactive:
                continue  # an active line wins over a commented one
            if commented == (name in inactive):
                duplicates.append(name)
        if commented:
            d = re.match(r"default:\s*(.*)$", note)
            if d and not is_balanced(d.group(1)):
                malformed.append(name)
            default = parse_value(d.group(1)) if d else None
        else:
            default = parse_value(value)
        found[name] = default
        if commented:
            inactive.add(name)
        else:
            inactive.discard(name)
    return found, duplicates, malformed, inactive


def matching_brace(text, start):
    """Index of the `}` closing the `{` at `start`, skipping strings and comments."""
    depth, i, quote = 0, start, None
    while i < len(text):
        c = text[i]
        if quote:
            if c == "\\":
                i += 1
            elif c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif text.startswith("//", i):
            i = text.find("\n", i)
            if i < 0:
                break
            continue
        elif c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError("unbalanced braces")


def subworkflow_config_defaults(path):
    """{param: default} for the `params {}` block(s) and `params.x = ...` lines of a subworkflow config,
    plus the params defined twice and the params that only appear in a commented line."""
    text = strip_block_comments(path.read_text())
    found, duplicates, commented = {}, [], set()

    def add(name, value):
        if name in found:
            duplicates.append(name)
        found[name] = parse_value(value)

    def scan(line, pattern):
        stripped = line.strip()
        if stripped.startswith("//"):
            code, _ = split_comment(stripped[2:])
            a = re.fullmatch(pattern, code)
            if a:
                commented.add(a.group(1))
            return
        code, _ = split_comment(line)
        a = re.fullmatch(pattern, code)
        if a:
            add(*a.groups())

    for m in re.finditer(r"(?m)^\s*params\s*\{", text):
        depth = 0
        for raw in text[m.end():matching_brace(text, m.end() - 1)].splitlines():
            if depth == 0:  # skip lines inside nested blocks, closures and multi-line literals
                scan(raw, r"\s*(\w+)\s*=\s*(.*?)\s*")
            depth += nesting(split_comment(raw)[0])[0]
    for raw in text.splitlines():
        scan(raw, r"\s*params\.(\w+)\s*=\s*(.*?)\s*")
    return found, duplicates, commented - set(found)


# ----------------------------------------------------------------------------- meta.yml parsing
NO_DEFAULT = object()


def meta_entries(meta, sections):
    """{name: (type, default, mandatory)} from the first section of `sections` present in the meta.yml.
    `mandatory` is the raw value of the key, NO_DEFAULT when the key is absent."""
    for section in sections:
        if section in meta:
            entries = meta.get(section) or []
            break
    else:
        return {}, None
    if isinstance(entries, dict):
        entries = [{k: v} for k, v in entries.items()]
    out = {}
    for entry in entries:
        if isinstance(entry, str):
            out[entry] = (None, NO_DEFAULT, NO_DEFAULT)
            continue
        for name, spec in (entry or {}).items():
            spec = spec if isinstance(spec, dict) else {}
            out[name] = (spec.get("type"), spec.get("default", NO_DEFAULT), spec.get("mandatory", NO_DEFAULT))
    return out, section


# ----------------------------------------------------------------------------- comparison
def as_number(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return float(v)
    if isinstance(v, str):
        try:
            return float(v.strip())
        except ValueError:
            return None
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
        return "[" + ", ".join(show(x) if x is not None else "null" for x in v) + "]"
    return str(v)


def unset(v):
    """True for the values that mean "no default": absent, null, an empty string, or a "None" string."""
    return v is NO_DEFAULT or v is None or (isinstance(v, str) and v.strip() in ("", "None", "none", "null"))


def same(m, c):
    if isinstance(m, str) and m.strip().startswith("[") and isinstance(c, list):
        m = parse_value(m)    # a list written as a string in the meta.yml
    if isinstance(m, list) or isinstance(c, list):
        return (isinstance(m, list) and isinstance(c, list) and len(m) == len(c)
                and all(same(a, b) for a, b in zip(m, c)))
    if unset(m) or unset(c):
        return unset(m) and unset(c)
    if isinstance(m, bool) or isinstance(c, bool):
        return str(m).lower() == str(c).lower()
    nm, nc = as_number(m), as_number(c)
    if nm is not None and nc is not None:
        return nm == nc
    return str(m) == str(c)


def compare(meta_type, meta_default, config_default):
    """None if the defaults agree, 'error' or 'warning' otherwise."""
    m, c = meta_default, config_default
    if isinstance(c, Computed):
        return None if unset(m) else "warning"
    is_bool = str(meta_type).lower() in ("bool", "boolean") or isinstance(m, bool) or isinstance(c, bool)
    if is_bool and (unset(m) or m is False) and (unset(c) or c is False):
        return None
    return None if same(m, c) else "error"


# ----------------------------------------------------------------------------- linting
def is_subworkflow(component):
    return "subworkflows" in component.parts


def strip_triple_quoted(text):
    """Blank out the content of triple-quoted strings (the shell scripts of a process), keeping the
    line count, so that shell comments and commands are not read as Groovy."""
    return re.sub(r'"""[\s\S]*?"""|\'\'\'[\s\S]*?\'\'\'', lambda m: "\n" * m.group(0).count("\n"), text)


def stops_on(main_text, name):
    """True if main.nf calls `error` or `assert` on a line naming the option, or inside an
    `if (...) {` block whose condition names it. Only the Groovy code is read, not the shell scripts."""
    word = re.compile(rf"\b{re.escape(name)}\b")
    stop = re.compile(r"\b(error|assert)\b")
    opened = []  # (depth before the block, condition) of the enclosing `if (...) {` blocks
    depth = 0
    text = strip_block_comments(strip_triple_quoted(main_text))
    for line in text.splitlines():
        code, _ = split_comment(line)
        if stop.search(code) and (word.search(code) or any(word.search(c) for _, c in opened)):
            return True
        new_depth = depth + nesting(code)[0]
        if re.search(r"\bif\s*\(", code) and code.rstrip().endswith("{"):
            opened.append((depth, code))
        while opened and new_depth <= opened[-1][0]:
            opened.pop()
        depth = new_depth
    return False


def lint_mandatory(name, mandatory, meta_default, config_default, state, main_text):
    """List of (level, message) for the `mandatory` key of one option."""
    if mandatory is NO_DEFAULT:
        return []
    if mandatory is False:
        return [("warning", f"{name}: `mandatory: false` is implied when the key is omitted, remove it")]
    if mandatory is not True:
        got = "null" if mandatory is None else show(mandatory)
        return [("error", f"{name}: `mandatory` must be `true` (or omitted), got {got}")]
    issues = []
    if not unset(meta_default):
        issues.append(("error", f"{name}: mandatory, but meta.yml gives a default: {show(meta_default)}"))
    if not unset(config_default):
        issues.append((
            "error",
            f"{name}: mandatory, but nextflow.config gives a default: {show(config_default)}{state}",
        ))
    if main_text is not None and not stops_on(main_text, name):
        issues.append(("warning", f"{name}: mandatory, but main.nf has no `error` or `assert` naming it"))
    return issues


def lint_component(component, ignore, warn_commented=True, require_config=False):
    """List of (level, message) for one component folder."""
    issues = []
    cfg, meta_path, main_path = (
        component / "nextflow.config",
        component / "meta.yml",
        component / "main.nf",
    )
    if not main_path.exists():
        return [("error", "no main.nf")]
    if not cfg.exists():
        if require_config:
            return [("error", "no nextflow.config")]
        return [("warning", "no nextflow.config (component not migrated yet)")]
    if not meta_path.exists():
        return [("error", "no meta.yml")]
    try:
        meta = yaml.safe_load(meta_path.read_text()) or {}
    except yaml.YAMLError as e:
        return [("error", f"meta.yml is not valid YAML: {e}")]
    if not isinstance(meta, dict):
        return [("error", "meta.yml must contain a mapping at its top level")]

    try:
        if is_subworkflow(component):
            defaults, duplicates, commented = subworkflow_config_defaults(cfg)
            malformed = []
            documented, section = meta_entries(meta, ["params", "args"])
            # a commented param only counts when the meta.yml documents it
            inactive = commented & set(documented)
            defaults.update({name: None for name in inactive})
            kind = "param"
        else:
            defaults, duplicates, malformed, inactive = module_config_defaults(cfg)
            documented, section = meta_entries(meta, ["args"])
            defaults = {k: v for k, v in defaults.items() if k not in ignore}
            documented = {k: v for k, v in documented.items() if k not in ignore}
            kind = "ext"
    except ValueError as e:
        return [("error", f"nextflow.config is malformed: {e}")]
    section = section or ("params" if kind == "param" else "args")

    for name in sorted(set(duplicates)):
        issues.append(("warning", f"{name}: defined several times in nextflow.config, the last one is used"))
    for name in sorted(set(malformed) - ignore):
        issues.append(("error", f"{name}: the `// default:` note of nextflow.config is truncated"))
    for name in sorted(set(defaults) - set(documented)):
        issues.append(("error", f"{name}: {kind} in nextflow.config, missing from meta.yml `{section}:`"))
    for name in sorted(set(documented) - set(defaults)):
        issues.append(("error", f"{name}: documented in meta.yml `{section}:`, missing from nextflow.config"))
    main_text = None if kind == "param" else main_path.read_text()
    for name in sorted(set(defaults) & set(documented)):
        meta_type, meta_default, mandatory = documented[name]
        level = compare(meta_type, meta_default, defaults[name])
        state = " (commented)" if name in inactive else ""
        issues.extend(lint_mandatory(name, mandatory, meta_default, defaults[name], state, main_text))
        if level:
            issues.append((
                level,
                f"{name}: default differs, nextflow.config: {show(defaults[name])}{state}, "
                f"meta.yml: {show(meta_default)}",
            ))
        elif name in inactive and warn_commented:
            issues.append(("warning", f"{name}: documented in meta.yml `{section}:`, commented in nextflow.config"))
    return issues


def find_components(paths):
    """Component folders (holding a meta.yml) under the given paths, test folders excluded."""
    out = []
    for p in paths:
        p = pathlib.Path(p)
        if (p / "meta.yml").exists():
            out.append(p)
            continue
        for meta in sorted(p.rglob("meta.yml")):
            comp = meta.parent
            if "tests" in comp.parts or not (comp / "nextflow.config").exists():
                continue
            out.append(comp)
    return sorted(dict.fromkeys(out))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("paths", nargs="*", default=["modules", "subworkflows"],
                        help="component folders, or folders to scan (default: modules subworkflows)")
    parser.add_argument("--ignore", action="append", metavar="NAME",
                        help=f"module option to skip, repeatable (default: {' '.join(DEFAULT_IGNORE)})")
    parser.add_argument("--strict", action="store_true", help="fail on warnings too")
    parser.add_argument(
        "--require-config", action="store_true",
        help="a component without a nextflow.config is an error (default: a warning, during the migration)",
    )
    parser.add_argument(
        "--no-commented-warning", dest="warn_commented", action="store_false",
        help="do not warn about options documented in the meta.yml but commented in the "
        "nextflow.config (a differing default is still an error)",
    )
    parser.add_argument("--quiet", action="store_true", help="only print components with issues")
    args = parser.parse_args()
    ignore = set(DEFAULT_IGNORE) | set(args.ignore or [])

    components = find_components(args.paths)
    if not components:
        print("no component with a meta.yml and a nextflow.config found", file=sys.stderr)
        return 1
    n_err = n_warn = n_bad = 0
    for comp in components:
        issues = lint_component(comp, ignore, args.warn_commented, args.require_config)
        errors = sum(level == "error" for level, _ in issues)
        warnings = len(issues) - errors
        n_err, n_warn = n_err + errors, n_warn + warnings
        n_bad += bool(issues)
        if issues or not args.quiet:
            print(f"{'✗' if errors else '!' if warnings else '✓'} {comp}")
        for level, msg in issues:
            print(f"    {'error  ' if level == 'error' else 'warning'} {msg}")
    print(f"\n{len(components)} components checked, {n_bad} with issues: {n_err} errors, {n_warn} warnings")
    return 1 if n_err or (args.strict and n_warn) else 0


if __name__ == "__main__":
    sys.exit(main())
