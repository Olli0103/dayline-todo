#!/usr/bin/env python3
"""Renders Dayline's public roadmap, docs/roadmap.md, into website/roadmap.html.

Standard library only, Python 3.9+ (tests: scripts/release/test_roadmap.py, also on Linux).
docs/release.md, "Roadmap", explains the flow. Usage, from anywhere in the repository:

  python3 scripts/release/roadmap.py            write website/roadmap.html
  python3 scripts/release/roadmap.py --check    exit 1 when the page differs from the source

The source is a small subset of Markdown: one `# ` title, an introduction, `## ` sections with
`### ` sub-headings, paragraphs, one-line `- ` items, **bold** and [text](link) with an
https:// or site-relative link. HTML comments are for the maintainer and never reach the page.
Everything else is escaped, so the page stays plain HTML under the site's Content-Security-Policy
(no inline script or style). The page is written for people who use the app, so text that names
an issue, a work package or github.com outside a comment is an error instead of a line on the
website.

The one exception is the public feedback tracker, https://github.com/OpenTodoApp/dayline-todo:
links to it, its issue list and its two forms are allowed anywhere, and a "- " item may link
the request it came from, with the word "requested" as the link's text:

  - Saved filters. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/12))
"""

from __future__ import annotations

import argparse
import html
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional
from urllib.parse import urlsplit

SOURCE = Path("docs/roadmap.md")
PAGE = Path("website/roadmap.html")
SITE = "https://dayline-todo.app"
DESCRIPTION = "What’s planned for Dayline: now, next and later."
INDENT = "  "  # the site's own indentation

COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)
HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*$")
ITEM = re.compile(r"^[-*]\s+(.*)$")
INLINE = re.compile(r"\*\*(?P<bold>[^*]+)\*\*|\[(?P<text>[^\]]+)\]\((?P<url>[^)\s]+)\)")
LINK = re.compile(r"^(?:https://[^\s\"<>]+|/[^\s\"<>/][^\s\"<>]*|/)$")
PRIVATE = re.compile(r"#[0-9]+|\bWP-?[0-9]+|github\.com|\bpull request", re.IGNORECASE)
# The public feedback tracker, the only GitHub repository the page may link. The shapes are
# spelled out (no "..", no other path), so a link can't be made to resolve into another repository.
FEEDBACK = "https://github.com/OpenTodoApp/dayline-todo"
FEEDBACK_ISSUE = re.compile(re.escape(FEEDBACK) + r"/issues/[1-9][0-9]*")
FEEDBACK_LINK = re.compile(
    re.escape(FEEDBACK) + r"(?:/issues(?:/[1-9][0-9]*|/new\?template=(?:bug_report|feature_request)\.yml|\?q=[A-Za-z0-9%+:._-]+)?)?")
REQUESTED = "requested"  # the link text of an item's feedback issue
UNSUPPORTED = re.compile(r"^(?:\s+\S|\||>|```|!\[|[0-9]+[.)]\s)")


class RoadmapError(Exception):
    """The source can't become a page; the message says which line and why."""


@dataclass
class Block:
    kind: str  # "p", "h3" or "ul"
    text: str = ""
    items: list[str] = field(default_factory=list)


@dataclass
class Section:
    title: str
    blocks: list[Block] = field(default_factory=list)


@dataclass
class Roadmap:
    title: str
    intro: list[str]
    sections: list[Section]


def strip_comments(text: str) -> str:
    """Removes HTML comments. A line that held nothing else goes with them, so a comment
    between two items doesn't split their list."""
    if text.count("<!--") != len(COMMENT.findall(text)):
        raise RoadmapError("an HTML comment is not closed with -->")
    lines = []
    for line in COMMENT.sub("\x00", text).splitlines():
        if "\x00" in line and not line.replace("\x00", "").strip():
            continue
        lines.append(line.replace("\x00", "").rstrip())
    return "\n".join(lines)


def is_github(url: str) -> bool:
    try:
        host = (urlsplit(url).hostname or "").lower()
    except ValueError:
        return True
    return host == "github.com" or host.endswith(".github.com")


def without_feedback_links(line: str, where: str) -> str:
    """`line` without its links to the feedback tracker, so the check for private words sees the
    rest. Any other GitHub link stays and is refused there. An issue of the tracker may only be
    linked from a list item, as [requested](…)."""
    def check(match: re.Match[str]) -> str:
        words, url = match.group("text"), match.group("url")
        if words is None or not FEEDBACK_LINK.fullmatch(url):
            return match.group(0)
        if FEEDBACK_ISSUE.fullmatch(url) and not (ITEM.match(line) and words == REQUESTED):
            raise RoadmapError(
                f"{where}: link a feedback issue from a “- ” item, as [{REQUESTED}]({FEEDBACK}/issues/…)")
        return f"[{words}]()"
    return INLINE.sub(check, line)


def parse(text: str) -> Roadmap:
    title: Optional[str] = None
    intro: list[str] = []
    sections: list[Section] = []
    paragraph: list[str] = []

    def blocks() -> Optional[list[Block]]:
        return sections[-1].blocks if sections else None

    def end_paragraph() -> None:
        if not paragraph:
            return
        joined = " ".join(paragraph)
        paragraph.clear()
        target = blocks()
        if target is None:
            intro.append(joined)
        else:
            target.append(Block("p", joined))

    for number, line in enumerate(strip_comments(text).splitlines(), start=1):
        where = f"{SOURCE}: “{line.strip()[:60]}”"
        if not line.strip():
            end_paragraph()
            continue
        if PRIVATE.search(without_feedback_links(line, where)):
            raise RoadmapError(
                f"{where}: issue numbers, work packages, pull requests and github.com "
                f"belong in an HTML comment, not on the public page (only {FEEDBACK} may be linked)")
        if UNSUPPORTED.match(line):
            raise RoadmapError(f"{where}: only headings, paragraphs and one-line “- ” items are supported")
        heading = HEADING.match(line)
        item = ITEM.match(line)
        if heading:
            end_paragraph()
            level, words = len(heading.group(1)), heading.group(2)
            if not words:
                raise RoadmapError(f"{where}: a heading needs words")
            if level == 1:
                if title is not None or sections:
                    raise RoadmapError(f"{where}: only one “# ” title, at the top")
                title = words
            elif title is None:
                raise RoadmapError(f"{where}: the “# ” title comes first")
            elif level == 2:
                sections.append(Section(words))
            elif level == 3 and sections:
                sections[-1].blocks.append(Block("h3", words))
            else:
                raise RoadmapError(f"{where}: use “## ” for a section and “### ” inside one")
        elif item:
            end_paragraph()
            target = blocks()
            if target is None:
                raise RoadmapError(f"{where}: list items belong in a “## ” section")
            if not target or target[-1].kind != "ul":
                target.append(Block("ul"))
            target[-1].items.append(item.group(1).strip())
        else:
            if title is None:
                raise RoadmapError(f"{where}: the “# ” title comes first")
            paragraph.append(line.strip())
    end_paragraph()

    if title is None:
        raise RoadmapError(f"{SOURCE}: no “# ” title")
    if not sections:
        raise RoadmapError(f"{SOURCE}: no “## ” section")
    for section in sections:
        if not any(block.kind == "ul" for block in section.blocks):
            raise RoadmapError(f"{SOURCE}: section “{section.title}” has no items")
    return Roadmap(title, intro, sections)


def inline(text: str) -> str:
    """Escapes `text` and renders **bold** and [text](link)."""
    out: list[str] = []
    position = 0
    for match in INLINE.finditer(text):
        out.append(html.escape(text[position:match.start()]))
        if match.group("bold") is not None:
            out.append(f"<strong>{html.escape(match.group('bold'))}</strong>")
        else:
            url = match.group("url")
            if not LINK.match(url):
                raise RoadmapError(f"{SOURCE}: link “{url}” must start with https:// or /")
            if is_github(url) and not FEEDBACK_LINK.fullmatch(url):
                raise RoadmapError(f"{SOURCE}: link “{url}”: the only GitHub link allowed is {FEEDBACK}")
            out.append(f'<a href="{html.escape(url)}">{html.escape(match.group("text"))}</a>')
        position = match.end()
    out.append(html.escape(text[position:]))
    return "".join(out)


def slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-") or "section"


def render_body(roadmap: Roadmap) -> str:
    pad = INDENT * 2
    lines = [f'{pad}<div class="intro"><small>In development</small><h1>{inline(roadmap.title)}</h1>']
    for index, paragraph in enumerate(roadmap.intro):
        lines.append(f'{pad}<p class="meta">{inline(paragraph)}</p>' if index == 0 else f"{pad}<p>{inline(paragraph)}</p>")
    lines += [f"{pad}</div>", f'{pad}<div class="reading">', f'{pad}<div class="switch" data-panels>']
    tabs = []
    sections_start = len(lines)
    used: set[str] = set()
    for section in roadmap.sections:
        anchor = slug(section.title)
        while anchor in used:
            anchor += "-2"
        used.add(anchor)
        tabs.append(f'{pad}{INDENT}<a href="#{anchor}">{html.escape(section.title)}</a>')
        lines += ["", f'{pad}<section class="release roadmap" id="{anchor}" aria-labelledby="{anchor}-title">']
        lines.append(f'{pad}{INDENT}<h2 id="{anchor}-title">{inline(section.title)}</h2>')
        for block in section.blocks:
            if block.kind == "p":
                lines.append(f"{pad}{INDENT}<p>{inline(block.text)}</p>")
            elif block.kind == "h3":
                lines.append(f'{pad}{INDENT}<h3 class="kind new">{inline(block.text)}</h3>')
            else:
                lines.append(f"{pad}{INDENT}<ul>")
                lines += [f"{pad}{INDENT * 2}<li>{inline(item)}</li>" for item in block.items]
                lines.append(f"{pad}{INDENT}</ul>")
        lines.append(f"{pad}</section>")
    lines[sections_start:sections_start] = tabs + [f"{pad}</div>"]
    return "\n".join(lines)


HEAD = """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{title} – Dayline</title>
  <meta name="description" content="{description}">
  <link rel="canonical" href="{site}/roadmap">
  <link rel="icon" type="image/png" href="/img/favicon-64.png">
  <link rel="apple-touch-icon" href="/img/apple-touch-icon.png">
  <link rel="stylesheet" href="/style.css">
  <script src="/main.js" defer></script>
</head>
<body id="site">
  <!-- Generated by scripts/release/roadmap.py from docs/roadmap.md. Edit that file, run the
       script and commit both; a test fails while this page differs from its source. -->
  <header lang="en">
    <div class="wrap bar">
      <a class="brand" href="/">
        <img src="/img/icon-256.png" width="256" height="256" alt="" />
        Dayline
      </a>
      <nav id="links" aria-label="Main">
        <a href="/#devices">Features</a>
        <a href="/changelog">What’s new</a>
        <a href="/roadmap" aria-current="page">Roadmap</a>
        <a href="/support">Support</a>
      </nav>
      <div class="tools">
        <button class="icon" id="theme" aria-label="Switch to dark mode" title="Change appearance">
          <svg class="ic" aria-hidden="true"><use href="/img/icons.svg#moon" /></svg>
          <svg class="ic" aria-hidden="true"><use href="/img/icons.svg#sun" /></svg>
        </button>
        <a class="btn small" href="/start">
          Get Dayline
          <svg class="ic" aria-hidden="true"><use href="/img/icons.svg#arrow" /></svg>
        </a>
        <button class="icon" id="menu" aria-label="Menu" aria-controls="links" aria-expanded="false">
          <svg class="ic" aria-hidden="true"><use href="/img/icons.svg#bars" /></svg>
          <svg class="ic" aria-hidden="true"><use href="/img/icons.svg#close" /></svg>
        </button>
      </div>
    </div>
  </header>
  <main class="page" id="roadmap">
"""

FOOT = """
    </div>
  </main>
  <footer lang="en">
    <div class="wrap">
      <div class="sitemap">
        <div>
          <a class="brand" href="/">
            <img src="/img/icon-256.png" width="256" height="256" alt="" />
            Dayline
          </a>
          <p>
            An app for
            <a href="https://open-todo.app/">OpenTodo</a>,
            part of the OpenTodo organisation on GitHub.
          </p>
          <a href="mailto:contact@dayline-todo.app">contact@dayline-todo.app</a>
        </div>
        <div>
          <strong>Dayline</strong>
          <a href="/start">Get started</a>
          <a href="/#devices">Features</a>
          <a href="/changelog">What’s new</a>
          <a href="/roadmap">Roadmap</a>
        </div>
        <div>
          <strong>Resources</strong>
          <a href="/support">Support</a>
          <a href="/support#feedback">Feedback</a>
          <a href="/press">Press kit</a>
          <a href="/#dayline-source">Source code</a>
        </div>
        <div id="support-project">
          <strong>Support Dayline</strong>
          <a href="/#support-project">Sponsorship options</a>
          <a href="https://buymeacoffee.com/dayline">
            Buy Me a Coffee
            <svg class="ic" aria-hidden="true"><use href="/img/icons.svg#out" /></svg>
          </a>
        </div>
      </div>
      <div class="fine">
        <span>© 2026 Dayline</span>
        <a href="/privacy">Privacy</a>
        <a href="/imprint">Imprint</a>
        <a href="/" aria-label="Home">
          <svg class="ic" aria-hidden="true"><use href="/img/icons.svg#up" /></svg>
        </a>
      </div>
    </div>
  </footer>
</body>
</html>
"""


def render_page(source: str) -> str:
    roadmap = parse(source)
    head = HEAD.format(title=html.escape(roadmap.title), description=html.escape(DESCRIPTION), site=SITE)
    return head + render_body(roadmap) + FOOT


def repository_root() -> Path:
    return Path(__file__).resolve().parents[2]


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="write nothing; exit 1 when the page is stale")
    parser.add_argument("--root", default=str(repository_root()), help="the repository (default: this one)")
    args = parser.parse_args(argv)
    root = Path(args.root)
    try:
        page = render_page((root / SOURCE).read_text(encoding="utf-8"))
    except (RoadmapError, OSError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    target = root / PAGE
    current = target.read_text(encoding="utf-8") if target.exists() else None
    if current == page:
        print(f"{PAGE} is up to date")
        return 0
    if args.check:
        print(f"error: {PAGE} differs from {SOURCE}. Run: python3 scripts/release/roadmap.py", file=sys.stderr)
        return 1
    target.write_text(page, encoding="utf-8")
    print(f"wrote {PAGE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
