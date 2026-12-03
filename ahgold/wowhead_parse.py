"""Read static Wowhead data from HTML without executing page scripts."""

import json
import math
import re
from html.parser import HTMLParser


_LIST_PAGE_ID = "data.page.listPage.listviews"
_DYNAMIC_TABS = {"comments", "screenshots", "videos", "videos-english"}
_IDENTIFIER = re.compile(r"[A-Za-z_$][\w$]*")
_BARE_KEY = re.compile(r"(?:[A-Za-z_$][\w$]*|[0-9]+)")
_SINGLE_QUOTED_ESCAPE = re.compile(r'\\[\s\S]|"')
_TOKEN = re.compile(
    r"""(?P<ignore>\s+|(?://|<!--)[^\r\n]*|/\*[\s\S]*?\*/)"""
    r"""|"(?:[^"\\\r\n]|\\[\s\S])*"|'(?:[^'\\\r\n]|\\[\s\S])*'"""
    r"""|`(?:[^`\\]|\\[\s\S])*\`"""
    r"""|=>|[A-Za-z_$][\w$]*|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|."""
)
_CLOSERS = {"[": "]", "{": "}", "(": ")"}


class _Scripts(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=False)
        self.javascript = []
        self.list_pages = []
        self.script = None

    def handle_starttag(self, tag, attrs):
        if tag == "script":
            self.script = dict(attrs)
            if self.script.get("id") == _LIST_PAGE_ID:
                self.list_pages.append("")

    def handle_endtag(self, tag):
        if tag == "script":
            self.script = None

    def handle_data(self, data):
        if self.script is None:
            return
        if self.script.get("id") == _LIST_PAGE_ID:
            self.list_pages[-1] += data
        elif not self.script.get("src") and self.script.get("type") in (
            None, "", "text/javascript", "application/javascript", "module"
        ):
            self.javascript.append(data)


def _scripts(html):
    if not isinstance(html, str):
        raise ValueError("Expected Wowhead page text")
    page = _Scripts()
    content = html.lstrip("\ufeff \t\r\n")
    if content.startswith("["):
        page.list_pages.append(content)
    elif content.startswith("<"):
        page.feed(content)
        page.close()
        if page.script is not None:
            raise ValueError("Unclosed script in Wowhead page")
    else:
        page.javascript.append(content)
    return page


_REGEXP = re.compile(r"/(?:\\[^\r\n]|\[(?:\\.|[^\]\\\r\n])*\]|[^/\\\[\r\n])+/[a-z]*")


def _tokens(script):
    tokens = []
    pos = 0
    control_parens = []
    after_control = False
    while pos < len(script):
        match = _TOKEN.match(script, pos)
        if match[0] == "/" and (after_control or not tokens or tokens[-1] in (
            "=", "(", ",", ":", "return", "=>", "[", "!", "?", "&", "|", ";", "{", "}", "throw", "case", "else", "do"
        )):
            match = _REGEXP.match(script, pos) or match
        if match.lastgroup != "ignore":
            after_control = False
            if match[0] == "(":
                control_parens.append(bool(tokens and tokens[-1] in ("if", "while", "for", "with")))
            elif match[0] == ")" and control_parens:
                after_control = control_parens.pop()
            tokens.append(match[0])
        pos = match.end()
    return tokens


def _expression_end(tokens, start, stops, context):
    """Find a delimiter outside strings and nested arrays, objects and calls."""
    pending = []
    for index in range(start, len(tokens)):
        token = tokens[index]
        if not pending and token in stops:
            return index
        if token in _CLOSERS:
            pending.append(_CLOSERS[token])
        elif token in _CLOSERS.values():
            if not pending or pending.pop() != token:
                raise ValueError(f"{context}: mismatched {token}")
    if pending:
        raise ValueError(f"{context}: truncated expression, expected {pending[-1]}")
    return len(tokens)


def _finite_float(value):
    number = float(value)
    if not math.isfinite(number):
        raise ValueError(f"Non-finite number: {value}")
    return number


def _json(text, context):
    try:
        return json.loads(text, parse_float=_finite_float, parse_constant=_finite_float)
    except (ValueError, RecursionError) as error:
        raise ValueError(f"{context}: invalid data literal ({error})") from error


def normalize_js_string(token):
    return re.sub(r"\\[\s\S]", lambda m: "'" if m[0] == "\\'" else m[0], token)


def _literal(tokens, context):
    """Normalize JS literal syntax, then let the JSON decoder validate the data."""
    normalized = []
    for index, token in enumerate(tokens):
        after = tokens[index + 1] if index + 1 < len(tokens) else None
        if token.startswith("'") and len(token) > 1:
            inner = _SINGLE_QUOTED_ESCAPE.sub(
                lambda match: {"\\'": "'", '"': r'\"'}.get(match[0], match[0]),
                token[1:-1],
            )
            token = '"' + inner + '"'
        elif token.startswith('"'):
            token = normalize_js_string(token)
        elif after == ":" and _BARE_KEY.fullmatch(token):
            token = json.dumps(token)
        elif token == "," and after in ("}", "]"):
            if normalized and normalized[-1] not in ("{", "[", ","):
                continue
        normalized.append(token)
    return _json(" ".join(normalized), context)


def _assignment(scripts, name):
    payload = None
    for script in scripts:
        if name not in script:
            continue
        tokens = _tokens(script)
        for index, token in enumerate(tokens):
            if token not in ("var", "let", "const") or tokens[index + 1:index + 3] != [name, "="]:
                continue
            if payload is not None:
                raise ValueError(f"Duplicate {name} assignment")
            start = index + 3
            end = _expression_end(tokens, start, {";", ","}, name)
            payload = _literal(tokens[start:end], name)
            if payload is None:
                raise ValueError(f"{name}: expected an array or object")
    return payload


def _legacy_blocks(scripts):
    for script in scripts:
        if "Listview" not in script:
            continue
        tokens = _tokens(script)
        index = 0
        while index < len(tokens):
            if tokens[index:index + 3] != ["new", "Listview", "("]:
                index += 1
                continue
            if tokens[index + 3:index + 4] != ["{"]:
                index += 3
                continue
            index += 4
            options = {}
            while index < len(tokens) and tokens[index] != "}":
                end = _expression_end(tokens, index, {",", "}"}, "Listview option")
                key = tokens[index]
                if tokens[index + 1:index + 2] == [":"]:
                    key = key.strip("'\"")
                    if key in {"id", "data", "totalCount"}:
                        options[key] = tokens[index + 2:end]
                index = end
                if tokens[index:index + 1] == [","]:
                    index += 1
            if tokens[index:index + 2] == ["}", ","]:
                index = _expression_end(tokens, index + 2, {")"}, "Listview constructor") - 1
            if tokens[index + 1:index + 2] != [")"]:
                raise ValueError("Listview: truncated or malformed constructor")
            index += 2
            identifier = options.get("id", [])
            if len(identifier) == 1 and identifier[0][:1] in ('"', "'"):
                block_id = _literal(options["id"], "Listview id")
                yield block_id, options


def _rows(data, context):
    if not isinstance(data, list) or not all(isinstance(row, dict) for row in data):
        raise ValueError(f"{context}: expected a list of row objects")
    return data


def _json_blocks(list_pages):
    for page in list_pages:
        blocks = _rows(_json(page, "JSON Listviews"), "JSON Listviews")
        for block in blocks:
            yield block.get("id"), block


def _check_spell_count(rows, total):
    if type(total) is not int or total < 0:
        raise ValueError("spells: invalid row count")
    if len(rows) < total:
        raise ValueError(f"spells: truncated list, found {len(rows)} of {total} rows")


def spell_rows(html, *, expected_count=None):
    """Return all profession rows, including profession ranks.

    Check declared totals and an optional expected minimum. Without an
    advertised total, a well-formed shorter array cannot be detected from
    the page alone.
    """
    page = _scripts(html)
    rows = _assignment(page.javascript, "listviewspells")
    counts = [] if expected_count is None else [expected_count]
    if rows is None:
        for block_id, block in _json_blocks(page.list_pages):
            if block_id == "spells":
                rows = _rows(block.get("data"), "spells")
                if "totalCount" in block:
                    counts.append(block["totalCount"])
                break
    for block_id, options in _legacy_blocks(page.javascript):
        if block_id == "spells":
            if rows is None:
                rows = _literal(options.get("data", []), "spells")
            if "totalCount" in options:
                counts.append(_literal(options["totalCount"], "spells totalCount"))
            break
    if rows is None:
        raise ValueError("Missing listviewspells or spells Listview")
    rows = _rows(rows, "spells")
    if not rows:
        raise ValueError("spells: empty profession list")
    for count in counts:
        _check_spell_count(rows, count)
    return rows


def listviews(html, wanted=None):
    """Return static Listview rows keyed by block ID for HTML or recorded JSON.

    Wowhead's dynamic community tabs may reference external arrays. Absent
    tabs are omitted and explicitly empty arrays are preserved.
    """
    page = _scripts(html)
    result = {}
    for block_id, block in _json_blocks(page.list_pages):
        if wanted is None or block_id in wanted:
            _store_block(result, block_id, block.get("data"))

    for block_id, options in _legacy_blocks(page.javascript):
        if wanted is not None and block_id not in wanted:
            continue
        data = options.get("data", [])
        if isinstance(block_id, str) and block_id in _DYNAMIC_TABS and data[:1] != ["["]:
            continue
        if block_id == "spells" and data == ["listviewspells"]:
            rows = _assignment(page.javascript, "listviewspells")
        else:
            rows = _literal(data, f"Listview {block_id}")
        _store_block(result, block_id, rows)
    if wanted:
        for missing in set(wanted).difference(result):
            advertised = rf"""(?:\bid|["']id["'])\s*:\s*["']{re.escape(missing)}["']"""
            if any("Listview" in script and re.search(advertised, script) for script in page.javascript):
                raise ValueError(f"could not parse advertised Listview {missing}")
    return result


def _store_block(blocks, block_id, rows):
    if not isinstance(block_id, str) or not block_id:
        raise ValueError("Listview: missing or invalid block ID")
    if block_id in blocks:
        raise ValueError(f"Duplicate Listview {block_id}")
    blocks[block_id] = _rows(rows, f"Listview {block_id}")


def mapper_data(html):
    """Return raw mapper data keyed by string zone ID, or {} if absent.

    A zone maps to a list of map records containing fields such as count,
    coords, uiMapId and uiMapName.
    """
    data = _assignment(_scripts(html).javascript, "g_mapperData")
    if data is None or data == []:
        return {}
    if not isinstance(data, dict):
        raise ValueError("g_mapperData: expected an object")
    for zone_id, maps in data.items():
        _rows(maps, f"g_mapperData zone {zone_id}")
    return data


def zones(html):
    """Return the integer zone ID to name mapping from the zones Listview."""
    rows = listviews(html, {"zones"}).get("zones")
    if not rows:
        raise ValueError("Missing or empty zones Listview")
    result = {}
    for row in rows:
        zone_id, name = row.get("id"), row.get("name")
        if type(zone_id) is not int or not isinstance(name, str) or not name.strip():
            raise ValueError("zones: expected an integer id and a non-empty name")
        if zone_id in result:
            raise ValueError(f"zones: duplicate zone id {zone_id}")
        result[zone_id] = name
    return result
