#!/usr/bin/env python3
"""Tests for scripts/release/roadmap.py. Standard library only; they run on Linux and macOS:

    python3 -m unittest discover -s scripts/release -p 'test_*.py'
"""

from __future__ import annotations

import contextlib
import html
import io
import re
import sys
import tempfile
import unittest
from html.parser import HTMLParser
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import roadmap  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]
WEBSITE = REPO_ROOT / "website"

SAMPLE = """<!-- For the maintainer: #12, WP-3 and https://github.com/owner/repo stay here. -->
# Roadmap

First words, with a [link](/changelog).

Second paragraph.

## Now

**Version 1.** In progress.

- One <b>thing</b> & "another"
<!-- a note between two items -->
- Two. <!-- OpenTodo v1.2.0; gap analysis: "Row" -->

### From the web app

- Three, see [the site](https://open-todo.app/?a=1&b=2).

## Later

- Four
"""


def run(arguments: list[str]) -> tuple[int, str]:
    output = io.StringIO()
    with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
        status = roadmap.main(arguments)
    return status, output.getvalue()


class _Links(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.tags: list[str] = []
        self.links: list[str] = []
        self.ids: list[str] = []
        self.assets: list[str] = []
        self.inline_style = False

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        self.tags.append(tag)
        values = dict(attrs)
        self.inline_style = self.inline_style or "style" in values or any(name.startswith("on") for name in values)
        if values.get("id"):
            self.ids.append(values["id"])
        if tag in ("script", "img") and values.get("type") != "application/ld+json":
            self.assets.append(values.get("src") or "")
        if tag in ("use", "link") and values.get("rel") != "canonical":
            self.assets.append(values.get("href") or "")
        if tag == "a":
            self.links.append(values.get("href") or "")


class ParseTests(unittest.TestCase):
    def test_structure(self) -> None:
        parsed = roadmap.parse(SAMPLE)
        self.assertEqual(parsed.title, "Roadmap")
        self.assertEqual(parsed.intro, ["First words, with a [link](/changelog).", "Second paragraph."])
        self.assertEqual([section.title for section in parsed.sections], ["Now", "Later"])
        now = parsed.sections[0]
        self.assertEqual([block.kind for block in now.blocks], ["p", "ul", "h3", "ul"])
        # The comment between the two items doesn't split their list, and the one behind an item goes.
        self.assertEqual(now.blocks[1].items, ['One <b>thing</b> & "another"', "Two."])
        self.assertEqual(now.blocks[2].text, "From the web app")

    def test_wrapped_paragraph_lines_join(self) -> None:
        parsed = roadmap.parse("# T\n\nOne\ntwo.\n\n## S\n\n- a\n")
        self.assertEqual(parsed.intro, ["One two."])

    def test_comments_never_reach_the_page(self) -> None:
        page = roadmap.render_page(SAMPLE)
        for hidden in ("maintainer", "#12", "WP-3", "github.com", "v1.2.0", "gap analysis", "a note between"):
            self.assertNotIn(hidden, page)

    def test_multi_line_comment_and_unclosed_comment(self) -> None:
        parsed = roadmap.parse("<!--\n# Not the title\n- not an item\n-->\n# T\n\n## S\n\n- a\n")
        self.assertEqual((parsed.title, parsed.sections[0].blocks[0].items), ("T", ["a"]))
        with self.assertRaises(roadmap.RoadmapError):
            roadmap.parse("# T\n\n## S\n\n- a <!-- never closed\n")

    def test_private_words_outside_comments_are_refused(self) -> None:
        for line in ("- Fixed in #123", "- Part of WP-51", "- See https://github.com/owner/repo/issues", "- Comes with the next pull request"):
            with self.subTest(line=line), self.assertRaises(roadmap.RoadmapError):
                roadmap.parse(f"# T\n\n## S\n\n{line}\n")

    def test_feedback_tracker_is_the_only_github_link(self) -> None:
        tracker = roadmap.FEEDBACK
        self.assertEqual(tracker, "https://github.com/OpenTodoApp/dayline-todo")
        allowed = (tracker, f"{tracker}/issues", f"{tracker}/issues?q=is%3Aissue+is%3Aopen+sort%3Areactions-%2B1-desc",
                   f"{tracker}/issues/new?template=bug_report.yml", f"{tracker}/issues/new?template=feature_request.yml")
        for url in allowed:
            with self.subTest(url=url):
                page = roadmap.render_page(f"# T\n\nVote in the [tracker]({url}).\n\n## S\n\n- a, see [the tracker]({url})\n")
                self.assertEqual(page.count(f'<a href="{url}">'), 2)
        refused = (
            "https://github.com/Olli0103/dayline-todo",
            "https://github.com/Olli0103/dayline-todo/issues/12",
            "https://github.com/OpenTodoApp/dayline-todo-internal",
            "https://github.com/OpenTodoApp/dayline-todo.git",
            "https://github.com/OpenTodoApp/dayline-todo/../opentodo-apple",
            "https://github.com/OpenTodoApp/dayline-todo/%2e%2e/opentodo-apple/issues/1",
            "https://github.com/OpenTodoApp/dayline-todo/issues/../../opentodo-apple",
            "https://github.com/OpenTodoApp/dayline-todo/issues?q=a&redirect=/Olli0103/dayline-todo",
            "https://github.com/OpenTodoApp/dayline-todo/pull/3",
            "https://github.com/OpenTodoApp/dayline-todo/blob/main/README.md",
            "https://github.com/OpenTodoApp/dayline-todo/issues/new?template=other.yml",
            "https://github.com/opentodoapp/dayline-todo",
            "https://github.com/someone/dayline-todo",
            "https://GitHub.com/Olli0103/dayline-todo",
            "https://gist.github.com/Olli0103/abc",
            "https://user@github.com/Olli0103/dayline-todo",
            "https://github.com:443/Olli0103/dayline-todo",
            "https://github.com.example.org/OpenTodoApp/dayline-todo/../x",
        )
        for url in refused:
            with self.subTest(url=url):
                for source in (f"# T\n\n## S\n\n- a [link]({url})\n", f"# T\n\nIntro [link]({url}).\n\n## S\n\n- a\n",
                               f"# T\n\n## S\n\n- a ([requested]({url}))\n", f"# T\n\n## S\n\n- a, {url}\n"):
                    if "github.com.example.org" in url:
                        continue  # not GitHub at all; refused below, as text that names github.com
                    with self.assertRaises(roadmap.RoadmapError):
                        roadmap.render_page(source)
        # The renderer refuses them on its own too, whatever the parser let through.
        for url in refused[:-1]:
            with self.subTest(inline=url), self.assertRaises(roadmap.RoadmapError):
                roadmap.inline(f"[x]({url})")
        with self.assertRaises(roadmap.RoadmapError):
            roadmap.parse(f"# T\n\n## S\n\n- a [x]({refused[-1]})\n")
        # The tracker's address as plain text, or next to a private word, is still refused.
        for line in (f"- See {tracker}/issues/3", f"- Fixed in #12, [requested]({tracker}/issues/12)", f"- [#12]({tracker}/issues/12)"):
            with self.subTest(line=line), self.assertRaises(roadmap.RoadmapError):
                roadmap.parse(f"# T\n\n## S\n\n{line}\n")

    def test_requested_links(self) -> None:
        tracker = roadmap.FEEDBACK
        source = (f"# T\n\n## S\n\n- Saved filters. ([requested]({tracker}/issues/12)) <!-- OpenTodo v0.1.0 -->\n"
                  f"- Two asks. ([requested]({tracker}/issues/3), [requested]({tracker}/issues/40))\n")
        page = roadmap.render_page(source)
        self.assertIn(f'<li>Saved filters. (<a href="{tracker}/issues/12">requested</a>)</li>', page)
        self.assertIn(f'(<a href="{tracker}/issues/3">requested</a>, <a href="{tracker}/issues/40">requested</a>)</li>', page)
        refused = (
            f"# T\n\nSee [requested]({tracker}/issues/12).\n\n## S\n\n- a\n",        # not in an item: the introduction
            f"# T\n\n## S\n\nSee [requested]({tracker}/issues/12).\n\n- a\n",        # not in an item: a paragraph
            f"# T\n\n## S [requested]({tracker}/issues/12)\n\n- a\n",                  # not in an item: a heading
            f"# T\n\n## S\n\n- a ([issue 12]({tracker}/issues/12))\n",                 # other words
            f"# T\n\n## S\n\n- a ([Requested]({tracker}/issues/12))\n",
            f"# T\n\n## S\n\n- a ([requested]({tracker}/issues/0))\n",
            f"# T\n\n## S\n\n- a ([requested]({tracker}/issues/12/../../pulls))\n",
            f"# T\n\n## S\n\n- a ([requested](https://github.com/Olli0103/dayline-todo/issues/12))\n",
        )
        for text in refused:
            with self.subTest(text=text), self.assertRaises(roadmap.RoadmapError):
                roadmap.render_page(text)

    def test_unsupported_markdown_is_refused(self) -> None:
        for body in ("| a | b |", "- a\n  - nested", "1. numbered", "> quote", "![image](/img/a.png)", "```", "#### too deep"):
            with self.subTest(body=body), self.assertRaises(roadmap.RoadmapError):
                roadmap.parse(f"# T\n\n## S\n\n- item\n{body}\n")

    def test_shape_errors(self) -> None:
        for source in ("## S\n\n- a\n", "# T\n\nOnly an intro.\n", "# T\n\n- item before a section\n", "# T\n\n## S\n\nNo items.\n",
                       "# T\n\n## S\n\n- a\n\n# Second title\n", "# T\n\n### Sub before a section\n"):
            with self.subTest(source=source), self.assertRaises(roadmap.RoadmapError):
                roadmap.parse(source)


class RenderTests(unittest.TestCase):
    def test_html_is_escaped(self) -> None:
        page = roadmap.render_page(SAMPLE)
        self.assertIn("<li>One &lt;b&gt;thing&lt;/b&gt; &amp; &quot;another&quot;</li>", page)
        self.assertNotIn("<b>", page)
        self.assertEqual(roadmap.inline("<script>alert(1)</script>"), "&lt;script&gt;alert(1)&lt;/script&gt;")
        escaped = roadmap.render_page("# A <i>title</i>\n\n## S & <u>more</u>\n\n### <em>Sub</em>\n\n- a\n")
        self.assertIn("<title>A &lt;i&gt;title&lt;/i&gt; – Dayline</title>", escaped)
        self.assertIn("S &amp; &lt;u&gt;more&lt;/u&gt;</h2>", escaped)
        self.assertIn("&lt;em&gt;Sub&lt;/em&gt;</h3>", escaped)
        self.assertIn('id="s-u-more-u"', escaped)

    def test_bold_and_links(self) -> None:
        page = roadmap.render_page(SAMPLE)
        self.assertIn("<p><strong>Version 1.</strong> In progress.</p>", page)
        self.assertIn('<p class="meta">First words, with a <a href="/changelog">link</a>.</p>', page)
        self.assertIn('<a href="https://open-todo.app/?a=1&amp;b=2">the site</a>', page)
        self.assertEqual(roadmap.inline("**a <b>**"), "<strong>a &lt;b&gt;</strong>")

    def test_only_https_and_site_links(self) -> None:
        for url in ("javascript:alert(1)", "http://example.com", "//example.com", "data:text/html,x", "mailto:a@b.c", 'https://a.b/"onclick="x'):
            with self.subTest(url=url), self.assertRaises(roadmap.RoadmapError):
                roadmap.inline(f"[x]({url})")

    def test_sections_and_anchors(self) -> None:
        page = roadmap.render_page("# T\n\n## Now\n\n- a\n\n## Now\n\n- b\n")
        self.assertIn('<section class="release roadmap" id="now" aria-labelledby="now-title">', page)
        self.assertIn('id="now-2"', page)
        self.assertIn('<a href="#now">Now</a>', page)
        self.assertIn('<a href="#now-2">Now</a>', page)

    def test_page_frame(self) -> None:
        page = roadmap.render_page(SAMPLE)
        reader = _Links()
        reader.feed(page)
        self.assertTrue(page.startswith("<!DOCTYPE html>\n<html lang=\"en\">"))
        self.assertIn('<link rel="stylesheet" href="/style.css">', page)
        self.assertIn('<link rel="canonical" href="https://dayline-todo.app/roadmap">', page)
        self.assertIn('<a href="/roadmap" aria-current="page">Roadmap</a>', page)
        # The site's Content-Security-Policy allows no inline script or style.
        self.assertEqual(reader.tags.count("script"), 1)
        self.assertIn('<script src="/main.js" defer></script>', page)
        self.assertNotIn("style", reader.tags)
        self.assertFalse(reader.inline_style)


class RealPageTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = (REPO_ROOT / roadmap.SOURCE).read_text(encoding="utf-8")
        self.page = (REPO_ROOT / roadmap.PAGE).read_text(encoding="utf-8")

    def test_real_page_matches_the_source(self) -> None:
        self.assertEqual(self.page, roadmap.render_page(self.source),
                         "website/roadmap.html is stale. Run: python3 scripts/release/roadmap.py")

    def test_real_roadmap_has_now_next_later(self) -> None:
        parsed = roadmap.parse(self.source)
        self.assertEqual([section.title for section in parsed.sections], ["Now", "Next", "Later"])

    def test_real_page_names_nothing_private(self) -> None:
        reader = _Links()
        reader.feed(self.page)
        github = [link for link in reader.links if "github" in link.lower()]
        self.assertFalse([link for link in github if not roadmap.FEEDBACK_LINK.fullmatch(link)],
                         "the page links a GitHub repository other than the feedback tracker")
        # The introduction invites requests and votes there.
        self.assertTrue([link for link in github if link.startswith(roadmap.FEEDBACK + "/issues")])
        visible = re.sub(r"<!--.*?-->", "", self.page, flags=re.DOTALL)
        visible = re.sub(r'href="([^"]*)"', lambda m: "" if roadmap.FEEDBACK_LINK.fullmatch(html.unescape(m.group(1))) else m.group(0), visible)
        self.assertIsNone(re.search(r"github\.com|WP-?[0-9]|#[0-9]+\b(?!;)", visible), "issue, work package or GitHub link on the page")

    def test_upstream_items_name_their_source(self) -> None:
        """Every item under "From the OpenTodo web app" carries the comment the header asks for."""
        in_upstream = False
        items = 0
        for line in self.source.splitlines():
            if line.startswith("#"):
                in_upstream = line.startswith("### From the OpenTodo web app")
            elif in_upstream and line.startswith("- "):
                items += 1
                self.assertRegex(line, r"<!-- OpenTodo v[0-9]+\.[0-9]+\.[0-9]+.*gap analysis: \".+\".*-->$", line)
        self.assertGreater(items, 0)

    def test_every_page_links_the_roadmap(self) -> None:
        pages = sorted(WEBSITE.glob("*.html"))
        self.assertIn(WEBSITE / "roadmap.html", pages)
        for path in pages:
            text = path.read_text(encoding="utf-8")
            header, footer = text.split("</header>")[0], text.split("<footer")[-1]
            with self.subTest(page=path.name):
                self.assertIn('href="/roadmap"', header)
                self.assertIn('href="/roadmap"', footer)
                self.assertIn('href="/support#feedback"', footer)
        support = (WEBSITE / "support.html").read_text(encoding="utf-8")
        self.assertIn('id="feedback"', support)
        for target in ("/issues/new?template=bug_report.yml", "/issues/new?template=feature_request.yml", "/issues?q="):
            self.assertIn(f'href="{roadmap.FEEDBACK}{target}', support)
        self.assertIn("<loc>https://dayline-todo.app/roadmap</loc>", (WEBSITE / "sitemap.xml").read_text(encoding="utf-8"))

    def test_site_links_and_assets(self) -> None:
        pages = {}
        for path in WEBSITE.glob("*.html"):
            reader = _Links()
            reader.feed(path.read_text(encoding="utf-8"))
            pages["/" if path.stem == "index" else "/" + path.stem] = reader
            self.assertEqual(len(reader.ids), len(set(reader.ids)), path.name)
            self.assertFalse(reader.inline_style, path.name)
        for url, page in pages.items():
            for link in page.links + page.assets:
                if link.startswith(("https://", "mailto:")):
                    continue
                with self.subTest(page=url, link=link):
                    self.assertTrue(link.startswith(("/", "#")))
                    target, _, fragment = link.partition("#")
                    target = target or url
                    if target in pages:
                        if fragment:
                            self.assertIn(fragment, pages[target].ids)
                    else:
                        self.assertTrue((WEBSITE / target.lstrip("/")).is_file())


class CommandTests(unittest.TestCase):
    def test_write_check_and_errors(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "docs").mkdir()
            (root / "website").mkdir()
            source, page = root / roadmap.SOURCE, root / roadmap.PAGE
            source.write_text(SAMPLE, encoding="utf-8")
            self.assertEqual(run(["--check", "--root", directory])[0], 1)  # no page yet
            self.assertFalse(page.exists())
            self.assertEqual(run(["--root", directory])[0], 0)
            self.assertEqual(page.read_text(encoding="utf-8"), roadmap.render_page(SAMPLE))
            self.assertEqual(run(["--check", "--root", directory])[0], 0)

            source.write_text(SAMPLE + "- Five\n", encoding="utf-8")
            status, output = run(["--check", "--root", directory])
            self.assertEqual(status, 1)
            self.assertIn("python3 scripts/release/roadmap.py", output)
            self.assertNotIn("Five", page.read_text(encoding="utf-8"))  # --check writes nothing
            self.assertEqual(run(["--root", directory])[0], 0)
            self.assertIn("<li>Five</li>", page.read_text(encoding="utf-8"))

            before = page.read_text(encoding="utf-8")
            source.write_text(SAMPLE + "- Closes #9\n", encoding="utf-8")
            status, output = run(["--root", directory])
            self.assertEqual(status, 1)
            self.assertIn("error:", output)
            self.assertEqual(page.read_text(encoding="utf-8"), before)


if __name__ == "__main__":
    unittest.main()
