#!/usr/bin/env python3
"""Builds Dayline's changelog from the `## Changelog` section of each merged pull request.

Standard library only, Python 3.9+ (tests: scripts/release/test_changelog.py, also on Linux).
docs/release.md, "Changelog", explains the whole flow. Subcommands:

  check --body-file F
      The pull request check (.github/workflows/pr-changelog.yml): the description must have a
      `## Changelog` section holding `none`, or one or more lines that start with New:, Improved:
      or Fixed:. Exit 1 with a message that says what to fix. The optional `## What to test`
      section (one line for testers) is checked loosely: problems there are warnings only.

  release --tag vX.Y.Z [--repo owner/name | --bodies-dir D] [--date YYYY-MM-DD]
      Used by .github/workflows/changelog.yml. Collects the squash-merged pull requests between
      the previous `v*` tag and the tag (or, when the tag does not exist yet, up to HEAD: a
      release prepared before tagging), reads each description's changelog lines and writes:
        - the entry into website/changelog.html between the changelog markers, newest first
          (once: an entry that is already there, perhaps polished by hand, is kept as it is);
        - TestFlight/WhatToTest.en-US.txt, the tester notes Xcode Cloud uploads with a build;
        - website/changelog.xml, the Atom feed of the page;
        - the GitHub Release text, to --notes-out.
      Descriptions come from the GitHub API (GITHUB_TOKEN) or, for a local dry run, from
      <bodies-dir>/<number>.md.

  build --build N --until REV --since REV|auto [--version X.Y.Z] [--repo R | --bodies-dir D]
      For a TestFlight build without a tag (docs/release.md, "Builds without a tag"): the same
      for the pull requests squash-merged after --since up to --until (the commit the build was
      made from). `--since auto` takes the commit of the newest entry on the page (its
      data-commit). Writes the entry "Version 0.1.0 (N)" with data-commit="<until>", the
      tester notes, the feed and, in --out-dir (default build/changelog/N), release-notes.md
      and the social drafts. scripts/release/post-build.sh runs it after every build.

  social (--tag vX.Y.Z | --build N [--version X.Y.Z]) [--out-dir D]
      Writes release-post.txt (one post of at most 280 characters, a link counted as 23) and
      release-thread.txt (one post per group) from the entry on the page. Never posts.

  feed
      Writes website/changelog.xml from the page again, after the page was edited by hand.

  sync-notes --tag vX.Y.Z | --build N [--version X.Y.Z]
      Rewrites TestFlight/WhatToTest.en-US.txt from the entry in website/changelog.html, after
      its wording was changed by hand. Its "Please test" lines are kept.

  check-tester-notes --tag vX.Y.Z [--dir TestFlight]
      For Xcode Cloud (ci_scripts/ci_post_xcodebuild.sh): on a tag build, removes the tester
      notes when they belong to another version, so testers never see last version's notes on
      a new build. Never fails.
"""

from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from html.parser import HTMLParser
from pathlib import Path
from typing import Callable, Optional

KINDS = ("New", "Improved", "Fixed")
NOTHING_VISIBLE = "Under-the-hood improvements."
CHANGELOG_PAGE = Path("website/changelog.html")
TESTER_NOTES = Path("TestFlight/WhatToTest.en-US.txt")
KNOWN_LIMITS = Path("TestFlight/known-limits.en-US.txt")
FEED = Path("website/changelog.xml")
PROJECT_FILE = Path("project.yml")
SITE = "https://dayline-todo.app"
CHANGELOG_URL = f"{SITE}/changelog"
FEED_URL = f"{SITE}/changelog.xml"
FEEDBACK = f"Feedback: TestFlight screenshot feedback or {SITE}/support"
PLATFORMS = "iPhone, iPad, Mac, Apple Watch"
POST_LIMIT = 280  # X counts a link as 23 characters, whatever its length
LINK_WEIGHT = 23
START_MARKER = "<!-- changelog:start -->"
END_MARKER = "<!-- changelog:end -->"
APP_NAME = "Dayline"
TAG_PATTERN = re.compile(r"^v[0-9]+(\.[0-9]+)*(-[0-9A-Za-z.]+)?$")
VERSION_PATTERN = re.compile(r"^[0-9]+(\.[0-9]+)*$")
BUILD_PATTERN = re.compile(r"^[0-9]+(\.[0-9]+){0,2}$")  # CFBundleVersion: 20261210.1515 or 42
TITLE = re.compile(r"^Version (?P<version>\S+)(?: \((?P<build>[^)]+)\))?$")
SQUASH_SUBJECT = re.compile(r"^(?P<title>.*\S) \(#(?P<number>[0-9]+)\)$")
HEADING = re.compile(r"^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$")
THEMATIC_BREAK = re.compile(r"^\s{0,3}([-*_])(?:\s*\1){2,}\s*$")  # ---, ***, ___
COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)
LIST_MARKER = re.compile(r"^(?:[-*+]|[0-9]+[.)])\s+")
PREFIX = re.compile(r"^(?:\*\*|__)?\s*(new|improved|fixed)\s*(?::\s*(?:\*\*|__)|(?:\*\*|__)\s*:|:)\s*(.*)$", re.IGNORECASE)
DEVELOPER_WORDS = re.compile(r"#[0-9]+|\bWP-?[0-9]+|`")
EMPTY_STATE = re.compile(r'<div class="summary release-empty">.*?</div>', re.DOTALL)
ARTICLE = re.compile(r'<article class="release" id="(?P<id>[^"]+)"[^>]*>.*?</article>', re.DOTALL)
INDENT = "  "  # the page's own indentation


class ChangelogError(Exception):
    """A problem the person running the command has to fix; printed without a traceback."""


# --- The `## Changelog` section of a pull request description ---------------------------------


@dataclass
class Section:
    found: bool = False
    none: bool = False
    lines: list[tuple[str, str]] = field(default_factory=list)  # (kind, text)
    problems: list[str] = field(default_factory=list)


def section_lines(body: Optional[str], name: str) -> Optional[list[str]]:
    """The non-empty lines of the description's `## <name>` section (name in lower case), or
    None without one. HTML comments (the template's instructions) are ignored. The section
    ends at the next heading or at a thematic break (`---`), after which tools append footers
    to descriptions."""
    text = COMMENT.sub("", (body or "").replace("\r\n", "\n").replace("\r", "\n"))
    raw: list[str] = []
    found = inside = False
    for line in text.split("\n"):
        if inside and THEMATIC_BREAK.match(line):
            break
        heading = HEADING.match(line)
        if heading:
            if inside:
                break
            if len(heading.group(1)) in (2, 3) and heading.group(2).strip().lower() == name:
                found = inside = True
            continue
        if inside and line.strip():
            raw.append(line.strip())
    return raw if found else None


def parse_section(body: Optional[str]) -> Section:
    """Reads the `## Changelog` section of a pull request description."""
    section = Section()
    raw = section_lines(body, "changelog")
    section.found = raw is not None
    for line in raw or []:
        item = LIST_MARKER.sub("", line).strip()
        if item.strip("*_.` ").lower() == "none":
            section.none = True
            continue
        prefix = PREFIX.match(item)
        if not prefix:
            section.problems.append(f"'{line}' does not start with New:, Improved: or Fixed:.")
            continue
        kind = prefix.group(1).capitalize()
        sentence = prefix.group(2).strip()
        if not sentence:
            section.problems.append(f"'{line}' has no sentence after {kind}:.")
            continue
        if DEVELOPER_WORDS.search(sentence):
            section.problems.append(
                f"'{line}' is for people who use {APP_NAME}: leave out issue numbers (#123), "
                "WP names and code in backticks."
            )
            continue
        section.lines.append((kind, sentence))
    if section.none and (section.lines or section.problems):
        section.problems.append("Write either none or changelog lines, not both.")
    return section


def check_body(body: Optional[str]) -> list[str]:
    """The problems that fail the pull request check; empty when the description is fine."""
    section = parse_section(body)
    how = (
        "One line per change for people who use the app, each starting with New:, Improved: "
        "or Fixed:, or the single word none when users won't notice the change (CI, docs, "
        "refactoring, tests). See .github/pull_request_template.md."
    )
    if not section.found:
        return [f"The description has no '## Changelog' section. Add one: {how}"]
    if not section.none and not section.lines and not section.problems:
        return [f"The '## Changelog' section is empty. {how}"]
    return section.problems


@dataclass
class TestSection:
    found: bool = False
    items: list[str] = field(default_factory=list)
    problems: list[str] = field(default_factory=list)  # warnings: the section is optional


TESTS_LIMIT = 3  # lines per pull request; more is a test plan, not a note for testers


def parse_tests(body: Optional[str]) -> TestSection:
    """Reads the optional `## What to test` section: what testers should try, for the tester
    notes' "Please test". One line, perhaps two; `none` or an empty section adds nothing."""
    section = TestSection()
    raw = section_lines(body, "what to test")
    section.found = raw is not None
    for line in raw or []:
        item = LIST_MARKER.sub("", line).strip()
        if item.strip("*_.` ").lower() in ("none", "n/a", "-"):
            continue
        if DEVELOPER_WORDS.search(item):
            section.problems.append(
                f"What to test: '{line}' is shown to testers: leave out issue numbers (#123), WP names "
                "and code in backticks. The line is left out of the tester notes."
            )
            continue
        section.items.append(item)
    if len(section.items) > TESTS_LIMIT:
        section.problems.append(
            f"What to test has {len(section.items)} lines; testers read one or two. Only the first "
            f"{TESTS_LIMIT} go into the tester notes."
        )
        section.items = section.items[:TESTS_LIMIT]
    return section


def check_tests(body: Optional[str]) -> list[str]:
    """Warnings for the optional `## What to test` section; they never fail the check."""
    return parse_tests(body).problems


# --- Pull requests between two revisions --------------------------------------------------------


def git(root: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", *args], cwd=root, check=check, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE
    )


def tag_commit(root: Path, tag: str) -> Optional[str]:
    result = git(root, "rev-parse", "-q", "--verify", f"refs/tags/{tag}^{{commit}}", check=False)
    return result.stdout.strip() or None


def previous_tag(root: Path, rev: str) -> Optional[str]:
    """The nearest `v*` tag reachable from rev (rev itself included)."""
    result = git(root, "describe", "--tags", "--abbrev=0", "--match", "v*", rev, check=False)
    return result.stdout.strip() if result.returncode == 0 else None


@dataclass
class Range:
    previous: Optional[str]  # None: from the root commit
    end: str  # the tag, or HEAD when the tag does not exist yet
    tag_exists: bool
    pulls: list[int]
    skipped: list[str]


def pull_requests(root: Path, tag: str, log: Callable[[str], None] = print) -> Range:
    """The squash-merged pull requests on the first-parent line from the previous `v*` tag to
    the tag (or HEAD), oldest first (``pulls_in_range``)."""
    commit = tag_commit(root, tag)
    if commit:
        has_parent = git(root, "rev-parse", "-q", "--verify", f"{commit}^", check=False).returncode == 0
        previous = previous_tag(root, f"{commit}^") if has_parent else None
        end = tag
    else:
        previous = previous_tag(root, "HEAD")
        end = "HEAD"
    if previous == tag:
        previous = None
    revision = f"{previous}..{end}" if previous else end
    pulls, skipped = pulls_in_range(root, revision, log)
    return Range(previous, end, commit is not None, pulls, skipped)


def pulls_in_range(root: Path, revision: str, log: Callable[[str], None] = print) -> tuple[list[int], list[str]]:
    """The squash-merged pull requests in a `git log` revision range (`A..B`, or one commit
    for everything up to it), first-parent line, oldest first. Commits that are not
    `<title> (#N)` squash merges are skipped and logged."""
    out = git(root, "log", "--first-parent", "--reverse", "--format=%H %P%x1f%s", revision).stdout
    pulls: list[int] = []
    skipped: list[str] = []
    for record in out.splitlines():
        if not record.strip():
            continue
        hashes, _, subject = record.partition("\x1f")
        sha, *parents = hashes.split()
        short = sha[:9]
        if len(parents) > 1:
            skipped.append(f"{short} is a merge commit, not a squash merge: {subject}")
            continue
        match = SQUASH_SUBJECT.match(subject)
        if not match:
            skipped.append(f"{short} has no '(#N)' at the end of its title: {subject}")
            continue
        number = int(match.group("number"))
        if number not in pulls:
            pulls.append(number)
    for line in skipped:
        log(f"Skipped {line}")
    return pulls, skipped


def resolve_commit(root: Path, rev: str) -> str:
    """The full commit ID of rev; ChangelogError when it is not a commit here."""
    if not rev or rev.startswith("-"):
        raise ChangelogError(f"'{rev}' is not a commit.")
    result = git(root, "rev-parse", "-q", "--verify", f"{rev}^{{commit}}", check=False)
    if result.returncode != 0 or not result.stdout.strip():
        raise ChangelogError(f"'{rev}' is not a commit in this repository (fetch first?).")
    return result.stdout.strip()


def is_ancestor(root: Path, ancestor: str, rev: str) -> bool:
    return git(root, "merge-base", "--is-ancestor", ancestor, rev, check=False).returncode == 0


def marketing_version(root: Path) -> str:
    """MARKETING_VERSION from project.yml, the version every build carries."""
    path = root / PROJECT_FILE
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    match = re.search(r'^\s*MARKETING_VERSION:\s*"?([0-9][0-9.]*)"?\s*$', text, re.MULTILINE)
    if not match:
        raise ChangelogError(f"No MARKETING_VERSION in {PROJECT_FILE}; give --version.")
    return match.group(1)


def github_body_reader(repo: str, token: str) -> Callable[[int], Optional[str]]:
    """Reads a pull request's description through the REST API. None when #N is not a pull
    request (an issue number in a direct commit's title)."""

    def read(number: int) -> Optional[str]:
        request = urllib.request.Request(
            f"https://api.github.com/repos/{repo}/pulls/{number}",
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": f"Bearer {token}",
                "X-GitHub-Api-Version": "2022-11-28",
                "User-Agent": "dayline-changelog",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return json.load(response).get("body") or ""
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            raise ChangelogError(f"GitHub answered {error.code} for pull request #{number}.") from error

    return read


def cached_reader(read: Callable[[int], Optional[str]]) -> Callable[[int], Optional[str]]:
    """read, asking once per pull request (the changelog and the test lines need the same)."""
    bodies: dict[int, Optional[str]] = {}

    def cached(number: int) -> Optional[str]:
        if number not in bodies:
            bodies[number] = read(number)
        return bodies[number]

    return cached


def directory_body_reader(directory: Path) -> Callable[[int], Optional[str]]:
    """Reads <directory>/<number>.md, for dry runs and tests. A missing file counts as no PR."""

    def read(number: int) -> Optional[str]:
        path = directory / f"{number}.md"
        return path.read_text(encoding="utf-8") if path.exists() else None

    return read


# --- Entries ------------------------------------------------------------------------------------


@dataclass
class Entry:
    version: str  # 0.1.0 (the tag without its v)
    date: dt.date
    groups: dict[str, list[str]]  # kind -> plain-text lines, in KINDS order
    build: Optional[str] = None  # the build number, for a build without a tag
    commit: Optional[str] = None  # the commit the build was made from (data-commit)
    page_id: Optional[str] = None  # the id as found on the page; older entries keep theirs

    @property
    def title(self) -> str:
        """`0.1.0`, or `0.1.0 (20261210.1515)` for a build."""
        return f"{self.version} ({self.build})" if self.build else self.version

    @property
    def anchor(self) -> str:
        return self.page_id or anchor_for(self.version, self.build)

    @property
    def empty(self) -> bool:
        return not any(self.groups.values())


def version_of(tag: str) -> str:
    if not TAG_PATTERN.match(tag):
        raise ChangelogError(f"'{tag}' is not a release tag like v0.1.0 or v0.1.0-2.")
    return tag[1:]


def slug(text: str) -> str:
    return re.sub(r"[^0-9A-Za-z]+", "-", text).strip("-")


def anchor_for(version: str, build: Optional[str] = None) -> str:
    """`v0-1-0` for a version, `v0-1-0-b20261210-1515` for a build."""
    return "v" + slug(version) + (f"-b{slug(build)}" if build else "")


def legacy_anchor(title: str) -> str:
    """The id that build entries written before data-commit got (`v0-1-0-20261210-1515-`,
    with a trailing dash). They keep it: shared links point at it."""
    return "v" + re.sub(r"[^0-9A-Za-z]+", "-", title)


def collect_tests(
    pulls: list[int], read_body: Callable[[int], Optional[str]], log: Callable[[str], None] = print
) -> list[str]:
    """The `## What to test` lines of the pull requests, in merge order, without repeats."""
    tests: list[str] = []
    for number in pulls:
        section = parse_tests(read_body(number))
        for problem in section.problems:
            log(f"#{number}: {problem}")
        for item in section.items:
            if item not in tests:
                tests.append(item)
    return tests


def collect(
    pulls: list[int], read_body: Callable[[int], Optional[str]], log: Callable[[str], None] = print
) -> dict[str, list[str]]:
    groups: dict[str, list[str]] = {kind: [] for kind in KINDS}
    for number in pulls:
        body = read_body(number)
        if body is None:
            log(f"Skipped #{number}: not a pull request.")
            continue
        section = parse_section(body)
        if not section.found:
            log(f"Skipped #{number}: no '## Changelog' section.")
        elif section.none and not section.lines:
            log(f"#{number}: none.")
        for problem in section.problems:
            log(f"Skipped a line of #{number}: {problem}")
        for kind, text in section.lines:
            if text not in groups[kind]:
                groups[kind].append(text)
        if section.lines:
            log(f"#{number}: {len(section.lines)} line(s).")
    return groups


def format_date(date: dt.date) -> str:
    return f"{date.day} {date.strftime('%B')} {date.year}"


def render_html(entry: Entry) -> str:
    """The <article> for website/changelog.html. Every line is HTML-escaped plain text."""
    commit = f' data-commit="{html.escape(entry.commit)}"' if entry.commit else ""
    lines = [
        f'<article class="release" id="{html.escape(entry.anchor)}"{commit}>',
        f'{INDENT}<h2>Version {html.escape(entry.title)} '
        f'<time datetime="{entry.date.isoformat()}">{format_date(entry.date)}</time></h2>',
    ]
    if entry.empty:
        lines.append(f"{INDENT}<p>{html.escape(NOTHING_VISIBLE)}</p>")
    for kind in KINDS:
        if not entry.groups.get(kind):
            continue
        lines.append(f'{INDENT}<h3 class="kind {kind.lower()}">{kind}</h3>')
        lines.append(f"{INDENT}<ul>")
        lines.extend(f"{INDENT * 2}<li>{html.escape(text)}</li>" for text in entry.groups[kind])
        lines.append(f"{INDENT}</ul>")
    lines.append("</article>")
    return "\n".join(lines)


def tester_notes_title(entry: Entry) -> str:
    """The first line of the tester notes. For a tag it is `Dayline 0.1.0`, which
    check-tester-notes compares with the tag being built."""
    if entry.build:
        return f"{APP_NAME} build {entry.build} ({PLATFORMS})"
    return f"{APP_NAME} {entry.version}"


def render_tester_notes(entry: Entry, tests: Optional[list[str]] = None, limits: Optional[list[str]] = None) -> str:
    """TestFlight's "What to Test", in the form the notes were first written by hand: the title,
    NEW IN THIS BUILD (or VERSION), PLEASE TEST from the pull requests' `## What to test`,
    KNOWN LIMITS from TestFlight/known-limits.en-US.txt, and where to send feedback."""
    lines = [tester_notes_title(entry), "", "NEW IN THIS BUILD" if entry.build else "NEW IN THIS VERSION"]
    if entry.empty:
        lines.append(f"- {NOTHING_VISIBLE}")
    for kind in KINDS:
        for text in entry.groups.get(kind, []):
            lines.append(f"- Fixed: {text}" if kind == "Fixed" else f"- {text}")
    if tests:
        lines += ["", "PLEASE TEST", *(f"{number}. {text}" for number, text in enumerate(tests, 1))]
    if limits:
        lines += ["", "KNOWN LIMITS", *(f"- {text}" for text in limits)]
    lines += ["", FEEDBACK]
    return "\n".join(lines) + "\n"


def tests_in_notes(notes: str) -> list[str]:
    """The PLEASE TEST lines of tester notes written by render_tester_notes."""
    tests: list[str] = []
    inside = False
    for line in notes.split("\n"):
        if line.strip() == "PLEASE TEST":
            inside = True
        elif inside and not line.strip():
            break
        elif inside:
            tests.append(re.sub(r"^[0-9]+\.\s*", "", line.strip()))
    return tests


def read_known_limits(root: Path) -> list[str]:
    """TestFlight/known-limits.en-US.txt: one limit per line; `#` lines are comments."""
    path = root / KNOWN_LIMITS
    if not path.exists():
        return []
    limits = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            limits.append(LIST_MARKER.sub("", line).strip())
    return limits


def render_release_notes(entry: Entry) -> str:
    """The GitHub Release body (Markdown). Lines are HTML-escaped there too: GitHub's Markdown
    would otherwise take `<word>` for a tag and drop it."""
    if entry.empty:
        return NOTHING_VISIBLE + "\n"
    parts: list[str] = []
    for kind in KINDS:
        if entry.groups.get(kind):
            items = "\n".join(f"- {html.escape(text, quote=False)}" for text in entry.groups[kind])
            parts.append(f"### {kind}\n{items}")
    return "\n\n".join(parts) + "\n"


class _ArticleReader(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.groups: dict[str, list[str]] = {kind: [] for kind in KINDS}
        self.id: Optional[str] = None
        self.commit: Optional[str] = None
        self.date: Optional[str] = None
        self.kind: Optional[str] = None
        self.text: Optional[list[str]] = None
        self.heading: Optional[list[str]] = None  # the <h2> text without its <time>
        self.title = ""
        self.in_time = False

    def handle_starttag(self, tag: str, attrs: list) -> None:
        attributes = dict(attrs)
        if tag == "article" and self.id is None:
            self.id = attributes.get("id")
            self.commit = attributes.get("data-commit") or None
        elif tag == "h2":
            self.heading = []
        elif tag == "time":
            self.date = attributes.get("datetime")
            self.in_time = True
        elif tag == "h3":
            classes = (attributes.get("class") or "").split()
            self.kind = next((kind for kind in KINDS if kind.lower() in classes), None)
        elif tag == "li" and self.kind:
            self.text = []

    def handle_data(self, data: str) -> None:
        if self.text is not None:
            self.text.append(data)
        elif self.heading is not None and not self.in_time:
            self.heading.append(data)

    def handle_endtag(self, tag: str) -> None:
        if tag == "time":
            self.in_time = False
        elif tag == "h2" and self.heading is not None:
            self.title = " ".join("".join(self.heading).split())
            self.heading = None
        if tag == "li" and self.text is not None and self.kind:
            sentence = " ".join("".join(self.text).split())
            if sentence:
                self.groups[self.kind].append(sentence)
            self.text = None


def blank_comments(text: str) -> str:
    """The text with every HTML comment replaced by spaces of the same length, so that searches
    skip example markup inside comments (the page describes its entries in one) and positions
    still match the original."""
    return COMMENT.sub(lambda match: " " * len(match.group(0)), text)


def read_articles(page: str) -> list[Entry]:
    """Every entry on the page as it stands (perhaps edited by hand), newest first."""
    entries = []
    for match in ARTICLE.finditer(blank_comments(page)):
        reader = _ArticleReader()
        reader.feed(page[match.start() : match.end()])
        title = TITLE.match(reader.title)
        if not title:
            raise ChangelogError(f"The entry '{match.group('id')}' has no heading 'Version …'.")
        try:
            date = dt.date.fromisoformat(reader.date or "")
        except ValueError as error:
            raise ChangelogError(f"The entry '{match.group('id')}' has no valid <time datetime>.") from error
        entries.append(
            Entry(title.group("version"), date, reader.groups, title.group("build"), reader.commit, match.group("id"))
        )
    return entries


def read_entry(page: str, version: str, build: Optional[str] = None) -> Optional[Entry]:
    """The entry for the version (or the build of it) as it stands in the page, or None."""
    wanted = Entry(version, dt.date.min, {}, build)
    ids = {anchor_for(version, build), legacy_anchor(wanted.title)}
    for entry in read_articles(page):
        if entry.page_id in ids:
            return entry
    return None


def insert_entry(page: str, entry: Entry) -> tuple[str, bool]:
    """Puts the entry first between the markers and removes the empty state. Returns the page
    unchanged (and False) when an entry for this version is already there."""
    start = page.find(START_MARKER)
    end = page.find(END_MARKER)
    if start < 0 or end < start:
        raise ChangelogError(f"The page has no '{START_MARKER}' … '{END_MARKER}' markers.")
    if read_entry(page, entry.version, entry.build) is not None:
        return page, False
    line_start = page.rfind("\n", 0, start) + 1
    indent = page[line_start:start] if not page[line_start:start].strip() else INDENT
    region = page[start + len(START_MARKER) : end]
    empty_state = EMPTY_STATE.search(blank_comments(region))
    if empty_state:
        region = region[: empty_state.start()].rstrip() + region[empty_state.end() :]
    first_article = blank_comments(region).find("<article")
    preamble = region if first_article < 0 else region[:first_article]
    rest = "" if first_article < 0 else region[first_article:]
    article = "\n".join(indent + line for line in render_html(entry).split("\n"))
    new_region = preamble.rstrip() + "\n" + article + "\n"
    if rest.strip():
        new_region += "\n" + indent + rest.strip() + "\n"
    new_region += indent
    return page[: start + len(START_MARKER)] + new_region + page[end:], True


# --- The Atom feed ------------------------------------------------------------------------------


def _entry_html(entry: Entry) -> str:
    if entry.empty:
        return f"<p>{html.escape(NOTHING_VISIBLE)}</p>"
    parts = []
    for kind in KINDS:
        if entry.groups.get(kind):
            items = "".join(f"<li>{html.escape(text)}</li>" for text in entry.groups[kind])
            parts.append(f"<h3>{kind}</h3><ul>{items}</ul>")
    return "".join(parts)


def render_feed(entries: list[Entry], fallback_date: dt.date) -> str:
    """website/changelog.xml: an Atom feed (RFC 4287) of the page's entries, newest first.
    Every value comes from the page as plain text and is escaped here, so the feed is
    static XML; it changes only when an entry does (no generation time in it)."""

    def stamp(date: dt.date) -> str:
        return f"{date.isoformat()}T00:00:00Z"

    def esc(text: str) -> str:
        return html.escape(text, quote=True)

    updated = max((entry.date for entry in entries), default=fallback_date)
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        '<feed xmlns="http://www.w3.org/2005/Atom" xml:lang="en">',
        f"{INDENT}<title>{APP_NAME} changelog</title>",
        f"{INDENT}<subtitle>What’s new in {APP_NAME}: every version and test build, in plain words.</subtitle>",
        f'{INDENT}<link rel="alternate" type="text/html" href="{CHANGELOG_URL}"/>',
        f'{INDENT}<link rel="self" type="application/atom+xml" href="{FEED_URL}"/>',
        f"{INDENT}<id>{CHANGELOG_URL}</id>",
        f"{INDENT}<updated>{stamp(updated)}</updated>",
        f"{INDENT}<author><name>{APP_NAME}</name></author>",
        f'{INDENT}<icon>{SITE}/img/icon-256.png</icon>',
    ]
    for entry in entries:
        link = f"{CHANGELOG_URL}#{entry.anchor}"
        lines += [
            f"{INDENT}<entry>",
            f"{INDENT * 2}<title>Version {esc(entry.title)}</title>",
            f'{INDENT * 2}<link rel="alternate" type="text/html" href="{esc(link)}"/>',
            f"{INDENT * 2}<id>{esc(link)}</id>",
            f"{INDENT * 2}<updated>{stamp(entry.date)}</updated>",
            f'{INDENT * 2}<content type="html">{esc(_entry_html(entry))}</content>',
            f"{INDENT}</entry>",
        ]
    lines.append("</feed>")
    return "\n".join(lines) + "\n"


def write_feed(root: Path, page: str, fallback_date: dt.date) -> bool:
    return write_if_changed(root / FEED, render_feed(read_articles(page), fallback_date))


# --- Social drafts ------------------------------------------------------------------------------

URL = re.compile(r"https?://\S+")
# X counts these code points as one character and every other as two (twitter-text's
# default configuration); a link counts as 23 whatever its length.
SINGLE_WEIGHT = ((0x0000, 0x10FF), (0x2000, 0x200D), (0x2010, 0x201F), (0x2032, 0x2037))


def post_length(text: str) -> int:
    """The length X counts for text."""

    def weight(part: str) -> int:
        return sum(1 if any(low <= ord(c) <= high for low, high in SINGLE_WEIGHT) else 2 for c in part)

    total = position = 0
    for match in URL.finditer(text):
        total += weight(text[position : match.start()]) + LINK_WEIGHT
        position = match.end()
    return total + weight(text[position:])


def _post_line(kind: str, text: str) -> str:
    return f"- Fixed: {text}" if kind == "Fixed" else f"- {text}"


def _shorten(text: str, budget: int) -> str:
    """text cut at a word so that post_length is at most budget, with "…" (counted as 2)."""
    if post_length(text) <= budget:
        return text
    words = text.split(" ")
    while words and post_length(" ".join(words) + "…") > budget:
        words.pop()
    return (" ".join(words) or text[: max(budget - 2, 0)]) + "…"


def post_heading(entry: Entry) -> str:
    if entry.build:
        return f"New {APP_NAME} test build {entry.build} on TestFlight:"
    return f"{APP_NAME} {entry.version} is here:"


def render_post(entry: Entry, limit: int = POST_LIMIT) -> str:
    """One post: up to three lines (New before Improved before Fixed, shortest first),
    "+N more" and the link to the entry; at most limit as X counts."""
    link = f"{CHANGELOG_URL}#{entry.anchor}"
    candidates = sorted(
        ((KINDS.index(kind), len(text), kind, text) for kind in KINDS for text in entry.groups.get(kind, [])),
    )
    lines = [_post_line(kind, text) for _, _, kind, text in candidates]

    def compose(shown: list[str], more: int) -> str:
        body = "\n".join(shown) if shown else NOTHING_VISIBLE
        if more:
            body += f"\n+{more} more"
        return f"{post_heading(entry)}\n\n{body}\n\n{link}"

    count = min(3, len(lines))
    while count > 1 and post_length(compose(lines[:count], len(lines) - count)) > limit:
        count -= 1
    post = compose(lines[:count], len(lines) - count)
    if post_length(post) > limit and count:
        overflow = post_length(post) - limit
        shown = [_shorten(lines[0], post_length(lines[0]) - overflow)]
        post = compose(shown, len(lines) - 1)
    return post + "\n"


def render_thread(entry: Entry, limit: int = POST_LIMIT) -> list[str]:
    """A thread: the heading with the link, then one post per group (split when long)."""
    link = f"{CHANGELOG_URL}#{entry.anchor}"
    posts = [f"{post_heading(entry)}\n\n{link}" if not entry.empty else
             f"{post_heading(entry)}\n\n{NOTHING_VISIBLE}\n\n{link}"]
    for kind in KINDS:
        texts = entry.groups.get(kind, [])
        current: list[str] = []
        for text in texts:
            line = f"- {_shorten(text, limit - len(kind) - 4)}"
            candidate = "\n".join([f"{kind}:", *current, line])
            if current and post_length(candidate) > limit:
                posts.append("\n".join([f"{kind}:", *current]))
                current = []
            current.append(line)
        if current:
            posts.append("\n".join([f"{kind}:", *current]))
    return posts


def write_social(entry: Entry, out_dir: Path) -> list[Path]:
    """release-post.txt and release-thread.txt (posts separated by a line ---). Files only:
    nothing is posted."""
    post = out_dir / "release-post.txt"
    thread = out_dir / "release-thread.txt"
    write_if_changed(post, render_post(entry))
    write_if_changed(thread, "\n\n---\n\n".join(render_thread(entry)) + "\n")
    return [post, thread]


# --- Commands -----------------------------------------------------------------------------------


def write_if_changed(path: Path, text: str) -> bool:
    if path.exists() and path.read_text(encoding="utf-8") == text:
        return False
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return True


@dataclass
class ReleaseResult:
    entry: Entry
    new_entry: bool  # written now (False: it was already in the page)
    tag_exists: bool
    changed: list[Path]


def run_release(
    root: Path,
    tag: str,
    read_body: Callable[[int], Optional[str]],
    today: dt.date,
    notes_out: Optional[Path] = None,
    log: Callable[[str], None] = print,
) -> ReleaseResult:
    version = version_of(tag)
    read_body = cached_reader(read_body)
    page_path = root / CHANGELOG_PAGE
    page = page_path.read_text(encoding="utf-8")
    entry = read_entry(page, version)
    commits = pull_requests(root, tag, log)
    if entry is not None:
        log(f"{CHANGELOG_PAGE} already has an entry for {version}; it is kept as it is.")
        new_entry = False
    else:
        log(f"Pull requests from {commits.previous or 'the first commit'} to {commits.end}: "
            + (", ".join(f"#{n}" for n in commits.pulls) or "none"))
        groups = collect(commits.pulls, read_body, log)
        entry = Entry(version, today, groups)
        page, new_entry = insert_entry(page, entry)
    tests = collect_tests(commits.pulls, read_body, log)
    changed = []
    if write_if_changed(page_path, page):
        changed.append(CHANGELOG_PAGE)
    if write_feed(root, page, today):
        changed.append(FEED)
    if write_if_changed(root / TESTER_NOTES, render_tester_notes(entry, tests, read_known_limits(root))):
        changed.append(TESTER_NOTES)
    if notes_out:
        notes_out.write_text(render_release_notes(entry), encoding="utf-8")
    return ReleaseResult(entry, new_entry, commits.tag_exists, changed)


@dataclass
class BuildResult:
    entry: Entry
    new_entry: bool
    since: str  # full commit IDs
    until: str
    pulls: list[int]
    changed: list[Path]  # in the repository
    files: list[Path]  # in out_dir


def run_build(
    root: Path,
    build: str,
    until: str,
    since: str,
    read_body: Callable[[int], Optional[str]],
    today: dt.date,
    version: Optional[str] = None,
    out_dir: Optional[Path] = None,
    log: Callable[[str], None] = print,
) -> BuildResult:
    """The entry for a TestFlight build without a tag: the pull requests squash-merged after
    `since` up to `until`, the commit the build was made from. `since` "auto" is the
    data-commit of the newest entry on the page other than this build's own."""
    if not BUILD_PATTERN.match(build):
        raise ChangelogError(f"'{build}' is not a build number like 20261210.1515 or 42.")
    version = version or marketing_version(root)
    if not VERSION_PATTERN.match(version):
        raise ChangelogError(f"'{version}' is not a version like 0.1.0.")
    read_body = cached_reader(read_body)
    page_path = root / CHANGELOG_PAGE
    page = page_path.read_text(encoding="utf-8")
    until_commit = resolve_commit(root, until)
    existing = read_entry(page, version, build)
    if existing is not None and existing.commit and existing.commit != until_commit:
        raise ChangelogError(
            f"Build {build} already belongs to {existing.commit}. "
            f"Rerun with --until {existing.commit} or use a new build number."
        )
    if since == "auto":
        others = [entry for entry in read_articles(page) if existing is None or entry.anchor != existing.anchor]
        if not others or not others[0].commit:
            name = f"'Version {others[0].title}'" if others else "none"
            raise ChangelogError(
                f"--since auto takes the commit of the newest entry on the page ({name}), and it has no "
                "data-commit. Give --since <the commit the previous build was made from>."
            )
        since_commit = resolve_commit(root, others[0].commit)
    else:
        since_commit = resolve_commit(root, since)
    if not is_ancestor(root, since_commit, until_commit):
        raise ChangelogError(
            f"--since {since_commit[:9]} is not an ancestor of --until {until_commit[:9]}: build from main."
        )
    pulls, _ = pulls_in_range(root, f"{since_commit}..{until_commit}", log)
    log(f"Pull requests after {since_commit[:9]} up to {until_commit[:9]}: "
        + (", ".join(f"#{n}" for n in pulls) or "none"))
    if existing is not None:
        log(f"{CHANGELOG_PAGE} already has an entry for build {build}; it is kept as it is.")
        entry, new_entry = existing, False
    else:
        entry = Entry(version, today, collect(pulls, read_body, log), build, until_commit)
        page, new_entry = insert_entry(page, entry)
    tests = collect_tests(pulls, read_body, log)
    changed = []
    if write_if_changed(page_path, page):
        changed.append(CHANGELOG_PAGE)
    if write_feed(root, page, today):
        changed.append(FEED)
    if write_if_changed(root / TESTER_NOTES, render_tester_notes(entry, tests, read_known_limits(root))):
        changed.append(TESTER_NOTES)
    out_dir = out_dir or root / "build" / "changelog" / build
    release_notes = out_dir / "release-notes.md"
    write_if_changed(release_notes, render_release_notes(entry))
    files = [release_notes, *write_social(entry, out_dir)]
    return BuildResult(entry, new_entry, since_commit, until_commit, pulls, changed, files)


def release_date(root: Path, tag: str) -> dt.date:
    """The tag's date (tagger date, or commit date for a lightweight tag); today without a tag."""
    result = git(root, "for-each-ref", "--format=%(creatordate:short)", f"refs/tags/{tag}", check=False)
    value = result.stdout.strip()
    return dt.date.fromisoformat(value) if value else today_utc()


def today_utc() -> dt.date:
    return dt.datetime.now(dt.timezone.utc).date()


def body_reader(args: argparse.Namespace) -> Callable[[int], Optional[str]]:
    if args.bodies_dir:
        return directory_body_reader(Path(args.bodies_dir))
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if not args.repo or not token:
        raise ChangelogError("Give --repo owner/name and GITHUB_TOKEN, or --bodies-dir.")
    return github_body_reader(args.repo, token)


def command_check(args: argparse.Namespace) -> int:
    body = Path(args.body_file).read_text(encoding="utf-8") if args.body_file != "-" else sys.stdin.read()
    for warning in check_tests(body):
        print(f"::warning title=What to test::{warning}" if os.environ.get("GITHUB_ACTIONS") else f"warning: {warning}")
    problems = check_body(body)
    if not problems:
        section = parse_section(body)
        print("Changelog: none." if section.none else f"Changelog: {len(section.lines)} line(s) for users.")
        tests = parse_tests(body)
        if tests.items:
            print(f"What to test: {len(tests.items)} line(s) for testers.")
        return 0
    for problem in problems:
        print(f"::error title=Changelog section::{problem}" if os.environ.get("GITHUB_ACTIONS") else problem)
    return 1


def command_release(args: argparse.Namespace) -> int:
    root = Path(args.root).resolve()
    read_body = body_reader(args)
    today = dt.date.fromisoformat(args.date) if args.date else release_date(root, args.tag)
    result = run_release(root, args.tag, read_body, today, Path(args.notes_out) if args.notes_out else None)
    print("Changed: " + (", ".join(str(path) for path in result.changed) or "nothing"))
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as output:
            output.write(f"version={result.entry.version}\n")
            output.write(f"new_entry={'true' if result.new_entry else 'false'}\n")
            output.write(f"tag_exists={'true' if result.tag_exists else 'false'}\n")
            output.write(f"changed={'true' if result.changed else 'false'}\n")
    return 0


def command_build(args: argparse.Namespace) -> int:
    root = Path(args.root).resolve()
    today = dt.date.fromisoformat(args.date) if args.date else today_utc()
    result = run_build(
        root, args.build, args.until, args.since, body_reader(args), today, args.version,
        Path(args.out_dir).resolve() if args.out_dir else None,
    )
    print(f"Build {result.entry.build}: " + ("new entry" if result.new_entry else "entry kept as it was"))
    print("Changed: " + (", ".join(str(path) for path in result.changed) or "nothing"))
    print("Written: " + ", ".join(str(path) for path in result.files))
    return 0


def entry_from_args(root: Path, args: argparse.Namespace) -> Entry:
    """The entry that --tag or --build (with --version) names, from the page."""
    if bool(args.tag) == bool(args.build):
        raise ChangelogError("Give --tag or --build.")
    page = (root / CHANGELOG_PAGE).read_text(encoding="utf-8")
    if args.tag:
        version, build = version_of(args.tag), None
    else:
        version, build = args.version or marketing_version(root), args.build
    entry = read_entry(page, version, build)
    if entry is None:
        raise ChangelogError(f"{CHANGELOG_PAGE} has no entry for {version}" + (f" ({build})." if build else "."))
    return entry


def command_sync_notes(args: argparse.Namespace) -> int:
    root = Path(args.root).resolve()
    entry = entry_from_args(root, args)
    path = root / TESTER_NOTES
    old = path.read_text(encoding="utf-8") if path.exists() else ""
    tests = tests_in_notes(old) if old.split("\n", 1)[0].strip() == tester_notes_title(entry) else []
    changed = write_if_changed(path, render_tester_notes(entry, tests, read_known_limits(root)))
    print(f"{TESTER_NOTES}: {'rewritten' if changed else 'already up to date'}.")
    return 0


def command_social(args: argparse.Namespace) -> int:
    root = Path(args.root).resolve()
    entry = entry_from_args(root, args)
    out_dir = Path(args.out_dir).resolve() if args.out_dir else root / "build" / "changelog" / (entry.build or entry.version)
    for path in write_social(entry, out_dir):
        print(f"Written: {path}")
    return 0


def command_feed(args: argparse.Namespace) -> int:
    root = Path(args.root).resolve()
    changed = write_feed(root, (root / CHANGELOG_PAGE).read_text(encoding="utf-8"), today_utc())
    print(f"{FEED}: {'rewritten' if changed else 'already up to date'}.")
    return 0


def command_check_tester_notes(args: argparse.Namespace) -> int:
    folder = Path(args.dir)
    notes = sorted(folder.glob("WhatToTest.*.txt")) if folder.is_dir() else []
    if not args.tag:
        print("Not a tag build: tester notes are kept as they are (their first line names the version).")
        return 0
    expected = f"{APP_NAME} {args.tag[1:]}" if TAG_PATTERN.match(args.tag) else None
    for path in notes:
        first = path.read_text(encoding="utf-8").split("\n", 1)[0].strip()
        if expected and first == expected:
            print(f"Tester notes {path.name}: for {args.tag}, kept.")
        else:
            path.unlink()
            print(f"Tester notes {path.name}: written for '{first}', not for {args.tag}; "
                  "removed so testers don't see another version's notes.")
    if not notes:
        print("No tester notes in " + str(folder) + ".")
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)

    check = commands.add_parser("check", help="check a pull request description")
    check.add_argument("--body-file", required=True, help="the description, or - for standard input")
    check.set_defaults(run=command_check)

    def add_sources(command: argparse.ArgumentParser) -> None:
        command.add_argument("--root", default=".")
        command.add_argument("--repo", help="owner/name, to read descriptions with GITHUB_TOKEN")
        command.add_argument("--bodies-dir", help="read <number>.md files instead of the API")

    release = commands.add_parser("release", help="write the entry for a tag")
    release.add_argument("--tag", required=True)
    add_sources(release)
    release.add_argument("--date", help="YYYY-MM-DD (default: the tag's date, or today)")
    release.add_argument("--notes-out", help="write the GitHub Release text here")
    release.add_argument("--github-output", help="append step outputs here ($GITHUB_OUTPUT)")
    release.set_defaults(run=command_release)

    build = commands.add_parser("build", help="write the entry for a TestFlight build without a tag")
    build.add_argument("--build", required=True, help="the build number, for example 20261210.1515")
    build.add_argument("--until", required=True, help="the commit the build was made from")
    build.add_argument("--since", required=True, help="the previous build's commit, or auto (the page's newest data-commit)")
    build.add_argument("--version", help="the version (default: MARKETING_VERSION in project.yml)")
    add_sources(build)
    build.add_argument("--date", help="YYYY-MM-DD (default: today, UTC)")
    build.add_argument("--out-dir", help="for release-notes.md and the social drafts (default: build/changelog/<build>)")
    build.set_defaults(run=command_build)

    def add_entry_choice(command: argparse.ArgumentParser) -> None:
        command.add_argument("--tag", help="the entry of a tag, vX.Y.Z")
        command.add_argument("--build", help="the entry of a build without a tag")
        command.add_argument("--version", help="with --build (default: MARKETING_VERSION in project.yml)")
        command.add_argument("--root", default=".")

    sync = commands.add_parser("sync-notes", help="rewrite the tester notes from the page")
    add_entry_choice(sync)
    sync.set_defaults(run=command_sync_notes)

    social = commands.add_parser("social", help="write the social drafts for an entry (never posts)")
    add_entry_choice(social)
    social.add_argument("--out-dir", help="default: build/changelog/<build or version>")
    social.set_defaults(run=command_social)

    feed = commands.add_parser("feed", help="rewrite website/changelog.xml from the page")
    feed.add_argument("--root", default=".")
    feed.set_defaults(run=command_feed)

    guard = commands.add_parser("check-tester-notes", help="drop tester notes of another version")
    guard.add_argument("--tag", default="", help="the tag being built ($CI_TAG); empty: keep the notes")
    guard.add_argument("--dir", default="TestFlight")
    guard.set_defaults(run=command_check_tester_notes)

    args = parser.parse_args(argv)
    try:
        return args.run(args)
    except ChangelogError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
