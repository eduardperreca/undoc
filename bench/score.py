"""Scores the Markdown in OUT/<tool>/<file>.md: python score.py OUT [--failed]"""

import html, pathlib, re, sys, unicodedata
from checks import CHECKS, FILES

KINDS = ["row", "heading", "order", "text", "item"]


def plain(s):
    s = unicodedata.normalize("NFKC", html.unescape(s))
    s = re.sub(r"<br\s*/?>", " ", s)
    s = re.sub(r"</?(b|i|u|em|strong|sup|sub|span|mark)\b[^>]*>", "", s)
    s = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", s)
    s = re.sub(r"[‐‑‒–—−]", "-", s)
    s = s.translate(str.maketrans("“”‘’", "\"\"''"))
    s = re.sub(r"[*_`\\~]", "", s)
    s = re.sub(r"\s+", " ", s).strip()
    # Some tools leave a space after emphasis: "*Held* :", "*Chevron* 's".
    return re.sub(r" (?=[:;,.](\s|$)|'s\b)", "", s)


def rows(md):
    found = [re.split(r"(?<!\\)\|", l.strip().strip("|")) for l in md.splitlines() if l.strip().startswith("|")]
    for tr in re.findall(r"<tr\b.*?</tr>", md, re.S | re.I):
        found.append(re.findall(r"<t[dh]\b[^>]*>(.*?)</t[dh]>", tr, re.S | re.I))
    # A currency sign may have a cell of its own or stay with its number.
    return [[plain(c) for c in r] for r in found]


def number(c):
    return re.sub(r"[\s,$]", "", c).lower()


def has_row(cells, wanted):
    label, values = plain(wanted[0]).lower(), [number(plain(v)) for v in wanted[1:]]
    for i, cell in enumerate(cells):
        if label.replace(" ", "") in cell.lower().replace(" ", ""):
            rest = [number(c) for c in cells[i + 1 :]]
            rest = [c for c in rest if c]
            # Every value in a cell of its own, with nothing between two numbers.
            if any(rest[k : k + len(values)] == values for k in range(len(rest))):
                return True
    return False


def passed(check, md, text, lines):
    kind, what = check
    if kind == "row":
        return any(has_row(r, what) for r in rows(md))
    if kind == "heading":
        want = plain(what).lower().replace(" ", "")
        return any(plain(l.lstrip("#")).lower().replace(" ", "") == want for l in lines if re.match(r"\s*#{1,6}\s", l))
    if kind == "text":
        return plain(what).lower() in text
    if kind == "item":
        want = plain(what).lower()
        return any(re.sub(r"^(#+ |[-+•·] |\(?\w{1,2}[.)] )+", "", plain(l)).lower().startswith(want) for l in lines)
    at = 0
    for phrase in what:
        at = text.find(plain(phrase).lower(), at)
        if at < 0:
            return False
    return True


def main(out, failed):
    tools = sorted(p.name for p in pathlib.Path(out).iterdir() if p.is_dir())
    score, bad = {}, []
    for tool in tools:
        for name, checks in CHECKS.items():
            f = pathlib.Path(out, tool, name + ".md")
            if not f.exists():
                continue
            md = f.read_text()
            text, lines = plain(md).lower(), md.splitlines()
            for c in checks:
                ok = passed(c, md, text, lines)
                group = FILES[name][1]
                pdf = [("kind", c[0]), ("all", "all PDFs")] if group != "office" else []
                for key in [("file", name), ("group", group)] + pdf:
                    n, of = score.get((tool, key), (0, 0))
                    score[tool, key] = (n + ok, of + 1)
                if not ok:
                    bad.append(f"{tool:12} {name:17} {c[0]:8} {c[1]}")
    keys = [("all", "all PDFs"), ("group", "new"), ("group", "seen"), ("group", "office")]
    keys += [("kind", k) for k in KINDS] + [("file", f) for f in CHECKS]
    print("| | " + " | ".join(tools) + " |\n|" + " --- |" * (len(tools) + 1))
    for k in keys:
        print(f"| {k[1]} | " + " | ".join("%d/%d" % score[t, k] if (t, k) in score else "-" for t in tools) + " |")
    if failed:
        print("\n" + "\n".join(bad))


def test():
    md = "| Total net sales <sup>(1)</sup> | $ | 94,930 | $89,498 |\n| Total | 94,930 89,498 |\n## **1. Intro**\n1) _New_ : a<br>b"
    lines = md.splitlines()
    assert has_row(rows(md)[0], ["Total net sales", "94,930", "89,498"])
    assert not has_row(rows(md)[0], ["Total net sales", "89,498", "94,930"])
    assert not has_row(rows(md)[1], ["Total", "94,930", "89,498"])
    assert passed(("heading", "1. Intro"), md, "", lines) and not passed(("heading", "New"), md, "", lines)
    assert passed(("item", "New: a b"), md, "", lines)


if __name__ == "__main__":
    test()
    main(sys.argv[1], "--failed" in sys.argv)
