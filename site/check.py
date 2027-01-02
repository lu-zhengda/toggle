"""Validate the static Pages artifact offline at its deployed project URL."""
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import struct
from urllib.parse import unquote, urljoin, urlsplit
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parent / "public"
HOME = "https://lu-zhengda.github.io/toggle/"
LATEST = "https://github.com/lu-zhengda/toggle/releases/latest"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = set()
        self.links = []
        self.meta = {}
        self.in_head = False
        self.bing_tokens = []
        self.google_tokens = []
        self.rel = {}
        self.download = self.title = self.schema = ""
        self.capture = None

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag in ("head", "body"):
            self.in_head = tag == "head"
        if "id" in a:
            self.ids.add(a["id"])
        if tag in ("a", "link", "img"):
            self.links.append(a["src" if tag == "img" else "href"])
        if tag == "meta":
            if a.get("name") == "msvalidate.01":
                require(self.in_head, "Bing verification must be in <head>")
                self.bing_tokens.append(a.get("content"))
            if a.get("name") == "google-site-verification":
                require(self.in_head, "Google verification must be in <head>")
                self.google_tokens.append(a.get("content"))
            self.meta[a.get("name") or a.get("property")] = a.get("content", "")
        if tag == "link":
            self.rel[a["rel"]] = a["href"]
        if tag == "a" and "download" in a.get("class", "").split():
            self.download = a["href"]
        if tag == "title":
            self.capture = "title"
        if tag == "script" and a.get("type") == "application/ld+json":
            self.capture = "schema"

    def handle_data(self, data):
        if self.capture:
            setattr(self, self.capture, getattr(self, self.capture) + data)

    def handle_endtag(self, tag):
        if tag == "head":
            self.in_head = False
        if tag in ("title", "script"):
            self.capture = None


def check_link(link):
    require(link.strip(), "Empty link")
    url = urlsplit(urljoin(HOME, link))
    if url.netloc != urlsplit(HOME).netloc:
        require(url.scheme == "https" and url.netloc, f"Invalid URL {link}")
        return
    path = unquote(url.path)
    require(path.startswith("/toggle/"), f"Outside project: {link}")
    file = (ROOT / path.removeprefix("/toggle/")).resolve()
    if file.is_dir():
        file /= "index.html"
    require(file.is_relative_to(ROOT) and file.is_file(), f"Missing file: {link}")
    if url.fragment:
        require(unquote(url.fragment) in page.ids, f"Missing target: {link}")


page = Page()
page.feed((ROOT / "index.html").read_text())
page.close()
require(page.title.strip(), "Missing title")
require(page.bing_tokens == ["35E64F329BCFF538F6612297A442FCBF"],
        "Expected one Bing verification tag with the correct token")
require(page.google_tokens == ["IBqdV9aHddkKjitGYIK5drm7v_cNhh1giMiYsEMXEpc"],
        "Expected one Google verification tag with the correct token")
require(page.rel.get("canonical") == HOME, "Wrong canonical URL")
require(page.rel.get("icon") and page.rel.get("stylesheet"), "Missing icon or CSS")
require(page.download == LATEST, "Download must point to the latest release")
for key in ("description", "og:title", "og:type", "og:description", "og:url",
            "og:image", "twitter:card", "twitter:title", "twitter:description", "twitter:image"):
    require(page.meta.get(key, "").strip(), f"Missing {key}")
require(page.meta["og:url"] == HOME, "Wrong OG URL")
require(page.meta["og:image"] == page.meta["twitter:image"] == HOME + "share.png",
        "Wrong sharing image")
png = (ROOT / "share.png").read_bytes()
require(png.startswith(b"\x89PNG\r\n\x1a\n") and struct.unpack(">II", png[16:24]) == (1200, 630),
        "Expected a 1200 × 630 PNG")
for link in page.links:
    check_link(link)
css = (ROOT / page.rel["stylesheet"]).read_text()
for link in re.findall(r"""url\(\s*['"]?([^'")]+)""", css):
    check_link(link.strip())

app = json.loads(page.schema)
require(app["@type"] == "SoftwareApplication" and app["url"] == HOME
        and app["downloadUrl"] == LATEST and app["offers"]["price"] == 0
        and "macOS" in app["operatingSystem"], "Wrong software metadata")
sitemap = ElementTree.parse(ROOT / "sitemap.xml")
require([loc.text for loc in sitemap.findall(".//{http://www.sitemaps.org/schemas/sitemap/0.9}loc")]
        == [HOME], "Sitemap must contain the canonical URL")
require("Sitemap: " + HOME + "sitemap.xml" in (ROOT / "robots.txt").read_text().splitlines(),
        "Missing sitemap in robots.txt")
print("Site links, assets, metadata, download, sitemap and robots passed")
