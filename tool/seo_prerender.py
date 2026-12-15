#!/usr/bin/env python3
"""Pre-renders crawlable HTML for the Filmytell website (Flutter web build).

Run after `flutter build web` (and the existing `dart run
tool/stage_android_assetlinks.dart`), or on the web server on a schedule so
the pages follow the catalogue:

    python3 tool/seo_prerender.py --web-dir build/web

What it writes into --web-dir (all from the PUBLIC catalogue APIs the
website already uses; nothing is hard-coded):

- index.html             homepage: Trending and New releases sections
- movie/<id>/index.html, series/<id>/index.html, short-film/<id>/index.html,
  miniseries/<id>/index.html   one page per published title
- movies/, series/, short-films/, mini-series/ (index.html)   category pages
- sitemap.xml, robots.txt

Every page is the built index.html with its <title>, description, canonical
URL, Open Graph tags, JSON-LD and the static <main> content replaced, so the
Flutter app boots exactly as on the homepage and removes the static content
on its first frame (same content for people and crawlers).

Each listed title is read once from the public Content Detail API
(GET api/forUser/public/Content/Detail?type=&id=, when deployed): its fields
fill the page, its lastModified becomes the sitemap <lastmod> (omitted when
missing), and titles it reports as unavailable get no page. If the endpoint
is not deployed, the list data is used and no <lastmod> is written.

Titles that are no longer returned by the public APIs are removed: the files
this script created are listed in .seo-prerender-manifest.json and only those
are ever deleted. If the API cannot be read, nothing is written or deleted.

Never included: signed/protected media URLs, user, payment or revenue data.
"""

from __future__ import annotations

import argparse
import ast
import datetime as dt
import html
import json
import os
import re
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

SITE = "https://filmytell.com"
API_BASE = "https://filmytell.com/ott/"
MANIFEST = ".seo-prerender-manifest.json"
PAGE_SIZE = 100
MAX_PAGES = 50

# Content type -> (URL path segment used by the app's share links, label,
# schema.org type, category page)
TYPES = {
    "MOVIE": ("movie", "Movie", "Movie", "movies"),
    "SHORT_FILM": ("short-film", "Short Film", "Movie", "short-films"),
    "SERIES": ("series", "Series", "TVSeries", "series"),
    "MINI_SERIES": ("miniseries", "Mini-Series", "TVSeries", "mini-series"),
}

CATEGORIES = [
    # (folder, heading, content type, in-app hash route)
    ("movies", "Movies", "MOVIE", "/movies"),
    ("series", "Series", "SERIES", "/series"),
    ("short-films", "Short Films", "SHORT_FILM", "/short-films"),
    ("mini-series", "Mini-Series", "MINI_SERIES", "/shorts"),
]

STATIC_PAGES = [
    "about-us.html",
    "contact.html",
    "help-center.html",
    "terms-of-service.html",
    "privacy-policy.html",
    "cookies.html",
]

# Language names used by the catalogue -> BCP-47 codes.
LANGUAGE_CODES = {
    "english": "en", "hindi": "hi", "marathi": "mr", "tamil": "ta",
    "telugu": "te", "kannada": "kn", "malayalam": "ml", "bengali": "bn",
    "bangla": "bn", "gujarati": "gu", "punjabi": "pa", "odia": "or",
    "oriya": "or", "assamese": "as", "urdu": "ur", "nepali": "ne",
    "bhojpuri": "bho", "korean": "ko", "japanese": "ja", "spanish": "es",
    "french": "fr", "konkani": "kok", "sanskrit": "sa", "rajasthani": "raj",
}


# --------------------------------------------------------------- helpers

def esc(value) -> str:
    return html.escape("" if value is None else str(value), quote=True)


def text(value) -> str:
    """A clean single-line string, or '' for missing/placeholder values."""
    if value is None:
        return ""
    s = str(value).strip()
    return "" if s.lower() in {"", "none", "null", "undefined", "nan"} else s


def literal_list(value) -> list:
    """Lists arrive as Python-style strings, e.g. "['Hindi', 'Marathi']"."""
    if isinstance(value, list):
        return value
    s = text(value)
    if not s:
        return []
    try:
        parsed = ast.literal_eval(s)
    except (ValueError, SyntaxError):
        return [s]
    return parsed if isinstance(parsed, list) else [parsed]


def names(value, key: str | None = None) -> list[str]:
    out = []
    for item in literal_list(value):
        if isinstance(item, dict):
            item = item.get(key or "name") or item.get("name") or item.get("language")
        item = text(item)
        if item and item not in out:
            out.append(item)
    return out


def language_code(name: str) -> str | None:
    return LANGUAGE_CODES.get(name.strip().lower())


def json_ld(data) -> str:
    raw = json.dumps(data, ensure_ascii=False, indent=2)
    return raw.replace("</", "<\\/")


def iso_date(value) -> str | None:
    s = text(value)
    if not s:
        return None
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        return s
    if re.fullmatch(r"\d{12,14}", s):  # epoch milliseconds
        try:
            return dt.datetime.fromtimestamp(int(s) / 1000, dt.timezone.utc).date().isoformat()
        except (OverflowError, OSError, ValueError):
            return None
    return None


def iso_instant(value) -> str | None:
    """`lastModified` (an ISO instant such as 2026-01-01T03:30:00Z) as a UTC
    sitemap timestamp, or None when missing, invalid or in the future."""
    s = text(value)
    if not s or "T" not in s:
        return None
    try:
        parsed = dt.datetime.fromisoformat(s[:-1] + "+00:00" if s.endswith("Z") else s)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    parsed = parsed.astimezone(dt.timezone.utc)
    if parsed > dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=1):
        return None
    return parsed.replace(microsecond=0).strftime("%Y-%m-%dT%H:%M:%SZ")


def positive_number(value) -> float | None:
    try:
        n = float(text(value))
    except ValueError:
        return None
    return n if n > 0 else None


def plain_text_is_latin(value: str) -> bool:
    return all(ord(c) < 0x0250 for c in value if c.isalpha())


# --------------------------------------------------------------- API

class CatalogueError(RuntimeError):
    pass


def get_json(url: str, timeout: float) -> dict:
    request = urllib.request.Request(url, headers={
        "Accept": "application/json",
        "User-Agent": "filmytell-seo-prerender/1.0",
    })
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            if response.status != 200:
                raise CatalogueError(f"HTTP {response.status} for {url}")
            body = json.loads(response.read().decode("utf-8"))
    except CatalogueError:
        raise
    except Exception as error:  # network, TLS, JSON
        raise CatalogueError(f"{type(error).__name__} for {url}: {error}") from error
    if not isinstance(body, dict) or body.get("success") is False:
        raise CatalogueError(f"unsuccessful response for {url}")
    return body


def fetch_latest(api: str, timeout: float, content_type: str | None) -> list[dict]:
    items: list[dict] = []
    for page in range(MAX_PAGES):
        query = {"page": page, "size": PAGE_SIZE}
        if content_type:
            query["type"] = content_type
        url = api + "api/forUser/public/Content/Latest?" + urllib.parse.urlencode(query)
        data = get_json(url, timeout).get("data") or {}
        batch = data.get("LatestContent") or []
        if not isinstance(batch, list):
            raise CatalogueError(f"unexpected Latest payload for {url}")
        items.extend(i for i in batch if isinstance(i, dict))
        if not data.get("hasNext"):
            break
    return items


def fetch_catalogue(api: str, timeout: float) -> tuple[list[dict], list[tuple[str, int]]]:
    """All public titles (normalised) and the Trending order."""
    titles: dict[tuple[str, int], dict] = {}

    def add(raw: dict, forced_type: str | None = None):
        title = normalise(raw, forced_type)
        if title:
            titles.setdefault((title["type"], title["id"]), title)

    for raw in fetch_latest(api, timeout, None):
        add(raw)
    for raw in fetch_latest(api, timeout, "MINI SERIES"):
        add(raw, "MINI_SERIES")

    trending: list[tuple[str, int]] = []
    top = get_json(api + "api/forUser/public/Content/TopTen", timeout).get("data") or {}
    for raw in top.get("TopTenContent") or []:
        if not isinstance(raw, dict):
            continue
        title = normalise(raw)
        if title:
            titles.setdefault((title["type"], title["id"]), title)
            trending.append((title["type"], title["id"]))
    return list(titles.values()), trending


def normalise(raw: dict, forced_type: str | None = None) -> dict | None:
    """Only public, display-safe fields. Revenue and user fields are dropped."""
    kind = forced_type or text(raw.get("contentType") or raw.get("type")).upper().replace(" ", "_")
    if kind not in TYPES:
        return None
    try:
        # Lists may name it contentId (Mini-Series use id).
        raw_id = raw.get("id") if raw.get("id") is not None else raw.get("contentId")
        content_id = int(text(raw_id))
    except ValueError:
        return None
    if content_id <= 0:
        return None
    if forced_type == "MINI_SERIES":
        status = text(raw.get("approvalStatus")).upper()
        if status and status != "APPROVED":
            return None
    name = text(raw.get("title"))
    if not name:
        return None
    posters = [p for p in names(raw.get("posterUrlList")) if p.startswith("https://")]
    poster = text(raw.get("posterUrl")) or (posters[0] if posters else "")
    if poster and not poster.startswith("https://"):
        poster = ""
    languages = names(raw.get("languageList"), "language")
    genres = names(raw.get("genreList")) or names(raw.get("category"))
    runtime = positive_number(raw.get("runtime"))
    trailer_minutes = positive_number(raw.get("trailerRuntime"))
    return {
        "type": kind,
        "id": content_id,
        "title": name,
        "description": text(raw.get("description")),
        "poster": poster,
        "languages": languages,
        "genres": genres,
        "cast": names(raw.get("castList")),
        "directors": names(raw.get("directorList")),
        "crew": names(raw.get("crewList")),
        "runtime": int(runtime) if runtime else None,
        "release_date": iso_date(raw.get("releaseDate")),
        "age_rating": text(raw.get("ageRating")),
        "production": text(raw.get("mediaHouseName")),
        "price": positive_number(raw.get("price")) if kind != "MINI_SERIES" else None,
        "episodes": int(positive_number(raw.get("totalParts")) or 0) or None,
        "has_trailer": bool(text(raw.get("trailerUrl"))),
        "trailer_minutes": int(trailer_minutes) if trailer_minutes else None,
        # Editorial modification time; only the Content Detail API reports it
        # (lastModified). Approval/upload dates are not modification dates.
        "modified": None,
    }


# ------------------------------------------------- public Content Detail API

DETAIL_PATH = "api/forUser/public/Content/Detail"
DETAIL_OK, DETAIL_UNAVAILABLE, DETAIL_NO_ENDPOINT, DETAIL_ERROR = (
    "ok", "unavailable", "no-endpoint", "error")


def fetch_detail(api: str, timeout: float, kind: str, content_id: int) -> tuple[str, dict | None]:
    """GET the public detail of one title (anonymous; returns the object
    directly, no envelope).

    ok           200 with the detail object
    unavailable  400 (invalid type/id) or 404 "Content unavailable"
    no-endpoint  the API is not deployed here (401/403/405, a framework 404,
                 or a 200 that is not a detail object)
    error        timeout, 5xx, malformed JSON
    """
    url = api + DETAIL_PATH + "?" + urllib.parse.urlencode({"type": kind, "id": content_id})
    request = urllib.request.Request(url, headers={
        "Accept": "application/json",
        "User-Agent": "filmytell-seo-prerender/1.0",
    })
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            status, raw = response.status, response.read()
    except urllib.error.HTTPError as error:
        status, raw = error.code, error.read() or b""
    except Exception:  # network, TLS, timeout
        return DETAIL_ERROR, None
    try:
        body = json.loads(raw.decode("utf-8")) if raw else None
    except (ValueError, UnicodeDecodeError):
        body = None
    if status == 200:
        if isinstance(body, dict) and "data" not in body and "success" not in body \
                and text(body.get("title")) and "id" in body:
            return DETAIL_OK, body
        return (DETAIL_NO_ENDPOINT, None) if body is not None else (DETAIL_ERROR, None)
    if status == 400:
        return DETAIL_UNAVAILABLE, None
    if status == 404:
        # Spring's own 404 (unknown route) carries "path"/"error"; the
        # endpoint's answer is {"message": "Content unavailable"}.
        if isinstance(body, dict) and "path" not in body and "error" not in body \
                and "unavailable" in text(body.get("message")).lower():
            return DETAIL_UNAVAILABLE, None
        return DETAIL_NO_ENDPOINT, None
    if status in (401, 403, 405):
        return DETAIL_NO_ENDPOINT, None
    return DETAIL_ERROR, None


def apply_detail(title: dict, detail: dict) -> dict:
    """The list entry updated with the detail API's public fields."""
    t = dict(title)
    kind = t["type"]
    if text(detail.get("title")):
        t["title"] = text(detail.get("title"))
    if text(detail.get("description")):
        t["description"] = text(detail.get("description"))
    posters = [p for p in names(detail.get("posterUrlList")) if p.startswith("https://")]
    if posters:
        t["poster"] = posters[0]
    for key, field in (("genres", "genreList"), ("languages", "languageList")):
        values = names(detail.get(field), "language" if key == "languages" else None)
        if values:
            t[key] = values
    cast = names(detail.get("castList"))
    if cast:
        t["cast"] = cast
    crew = [c for c in literal_list(detail.get("crewList")) if isinstance(c, dict) and text(c.get("name"))]
    if crew:
        directors = [text(c["name"]) for c in crew if "director" in text(c.get("role")).lower()]
        others = [text(c["name"]) for c in crew if "director" not in text(c.get("role")).lower()]
        t["directors"] = list(dict.fromkeys(directors)) or t["directors"]
        t["crew"] = list(dict.fromkeys(others))
    seconds = positive_number(detail.get("durationSeconds"))
    if seconds:
        t["runtime"] = max(1, round(seconds / 60))
    if kind != "MINI_SERIES":
        # Mini-Series have no release date or trailer; their price is coins per part.
        if iso_date(detail.get("releaseDate")):
            t["release_date"] = iso_date(detail.get("releaseDate"))
        price = positive_number(detail.get("price"))
        t["price"] = price if price else t["price"]
    trailer = text(detail.get("trailerUrl"))
    t["has_trailer"] = kind != "MINI_SERIES" and trailer.startswith("https://")
    minutes = positive_number(detail.get("trailerRuntime"))
    t["trailer_minutes"] = int(minutes) if (minutes and t["has_trailer"]) else None
    t["modified"] = iso_instant(detail.get("lastModified"))
    return t


DETAIL_MAX = 300  # bounded per run; the paginated lists stay the source of titles


def enrich_with_detail(titles: list[dict], api: str, timeout: float,
                       max_requests: int = DETAIL_MAX) -> tuple[list[dict], dict]:
    """At most one detail request per listed title, and at most max_requests
    per run (the lists stay the source of which titles exist; titles past the
    cap keep their list data). Unavailable titles are dropped. When the
    endpoint is not deployed the list data is kept and no lastmod is written."""
    stats = {"mode": "used", "ok": 0, "unavailable": 0, "error": 0, "skipped_cap": 0}
    out: list[dict] = []
    consecutive_errors = 0
    for i, title in enumerate(titles):
        if i >= max_requests:
            stats["skipped_cap"] = len(titles) - i
            out.extend(titles[i:])
            return out, stats
        status, detail = fetch_detail(api, timeout, title["type"], title["id"])
        if status == DETAIL_NO_ENDPOINT:
            stats["mode"] = "not-deployed"
            return titles, stats
        if status == DETAIL_OK:
            consecutive_errors = 0
            stats["ok"] += 1
            out.append(apply_detail(title, detail))
        elif status == DETAIL_UNAVAILABLE:
            consecutive_errors = 0
            stats["unavailable"] += 1
        else:
            stats["error"] += 1
            consecutive_errors += 1
            out.append(title)
            if consecutive_errors >= 3:
                # Stop calling a failing API; keep the list data for the rest.
                stats["mode"] = "failing"
                out.extend(titles[i + 1:])
                return out, stats
    return out, stats


# --------------------------------------------------------------- pages

def title_path(title: dict) -> str:
    return f"{TYPES[title['type']][0]}/{title['id']}/"


def title_url(title: dict) -> str:
    return f"{SITE}/{title_path(title)}"


def describe(title: dict) -> str:
    label = TYPES[title["type"]][1]
    parts = [title["description"]] if title["description"] else []
    facts = [label]
    if title["genres"]:
        facts.append(", ".join(title["genres"]))
    if title["languages"]:
        facts.append(", ".join(title["languages"]))
    summary = f"{title['title']} — {' · '.join(facts)} on Filmytell."
    text_ = (parts[0] + " " if parts else "") + summary
    return text_[:300].rstrip()


def title_heading(title: dict) -> str:
    """h1, with lang set when the title is written in another script."""
    attr = ""
    if not plain_text_is_latin(title["title"]) and len(title["languages"]) == 1:
        code = language_code(title["languages"][0])
        if code:
            attr = f' lang="{code}"'
    return f"<h1{attr}>{esc(title['title'])}</h1>"


def title_main(title: dict) -> str:
    label = TYPES[title["type"]][1]
    facts = []
    if title["release_date"]:
        facts.append(("Release date", title["release_date"]))
    if title["genres"]:
        facts.append(("Genre", ", ".join(title["genres"])))
    if title["languages"]:
        facts.append(("Language", ", ".join(title["languages"])))
    if title["runtime"]:
        facts.append(("Duration", f"{title['runtime']} min"))
    if title["episodes"]:
        facts.append(("Episodes", str(title["episodes"])))
    if title["age_rating"]:
        facts.append(("Age rating", title["age_rating"]))
    if title["production"]:
        facts.append(("Production", title["production"]))
    if title["price"]:
        facts.append(("Price", f"₹{title['price']:g} (pay per view from your Filmytell wallet)"))
    out = [title_heading(title), f'<p class="seo-meta">{esc(label)}</p>']
    if title["poster"]:
        out.append(f'<img class="seo-poster" src="{esc(title["poster"])}" alt="{esc(title["title"])} poster" loading="lazy">')
    if title["description"]:
        out.append("<h2>Synopsis</h2>")
        out.append(f"<p>{esc(title['description'])}</p>")
    if facts:
        out.append("<h2>Details</h2><ul>")
        out.extend(f"<li><strong>{esc(k)}:</strong> {esc(v)}</li>" for k, v in facts)
        out.append("</ul>")
    people = [("Cast", title["cast"]), ("Director", title["directors"]), ("Crew", title["crew"])]
    people = [(k, v) for k, v in people if v]
    if people:
        out.append("<h2>Cast and crew</h2>")
        for k, v in people:
            out.append(f"<h3>{esc(k)}</h3><p>{esc(', '.join(v))}</p>")
    if title["has_trailer"]:
        out.append("<h2>Trailer</h2><p>The trailer plays on this page in the Filmytell website and app.</p>")
    out.append(f'<p><a href="/{TYPES[title["type"]][3]}/">More {esc(label)} titles</a> · <a href="/">Home</a></p>')
    return "\n        ".join(out)


def title_json_ld(title: dict) -> dict:
    schema_type = TYPES[title["type"]][2]
    data = {
        "@context": "https://schema.org",
        "@type": schema_type,
        "@id": title_url(title) + "#content",
        "name": title["title"],
        "url": title_url(title),
    }
    if title["description"]:
        data["description"] = title["description"]
    if title["poster"]:
        data["image"] = title["poster"]
    if title["release_date"]:
        data["datePublished"] = title["release_date"]
    if title["genres"]:
        data["genre"] = title["genres"]
    if title["languages"]:
        codes = [language_code(n) or n for n in title["languages"]]
        data["inLanguage"] = codes[0] if len(codes) == 1 else codes
    if title["cast"]:
        data["actor"] = [{"@type": "Person", "name": n} for n in title["cast"]]
    if title["directors"]:
        data["director"] = [{"@type": "Person", "name": n} for n in title["directors"]]
    if title["runtime"] and schema_type == "Movie":
        data["duration"] = f"PT{title['runtime']}M"
    if title["episodes"] and schema_type == "TVSeries":
        data["numberOfEpisodes"] = title["episodes"]
    if title["age_rating"]:
        data["contentRating"] = title["age_rating"]
    if title["production"]:
        data["productionCompany"] = {"@type": "Organization", "name": title["production"]}
    if title["has_trailer"]:
        trailer = {"@type": "VideoObject", "name": f"{title['title']} – Trailer"}
        trailer["description"] = title["description"] or f"Trailer for {title['title']}."
        if title["poster"]:
            trailer["thumbnailUrl"] = title["poster"]
        if title["trailer_minutes"]:
            trailer["duration"] = f"PT{title['trailer_minutes']}M"
        data["trailer"] = trailer
    if title["price"]:
        data["offers"] = {
            "@type": "Offer",
            "price": f"{title['price']:g}",
            "priceCurrency": "INR",
            "url": title_url(title),
            "category": "rental",
        }
    data["publisher"] = {"@id": f"{SITE}/#organization"}
    return data


def title_list(items: list[dict], limit: int | None = None) -> str:
    rows = []
    for t in items[: limit or len(items)]:
        label = TYPES[t["type"]][1]
        extra = " · ".join(x for x in [label, ", ".join(t["genres"][:2]), ", ".join(t["languages"][:2])] if x)
        rows.append(f'<li><a href="/{title_path(t)}">{esc(t["title"])}</a> <span class="seo-meta">{esc(extra)}</span></li>')
    return "<ul>\n          " + "\n          ".join(rows) + "\n        </ul>" if rows else ""


# --------------------------------------------------------------- template

class Template:
    """The built index.html with markers placed in web/index.html."""

    def __init__(self, source: str):
        for marker in ("<!-- seo:jsonld:start -->", "<!-- seo:jsonld:end -->",
                       "<!-- seo:main:start -->", "<!-- seo:main:end -->",
                       "<!-- seo:catalogue:start -->", "<!-- seo:catalogue:end -->"):
            if marker not in source:
                raise SystemExit(f"index.html has no {marker} marker (build from web/index.html first)")
        self.source = source

    @staticmethod
    def _between(s: str, start: str, end: str, body: str) -> str:
        a = s.index(start) + len(start)
        b = s.index(end, a)
        return s[:a] + body + s[b:]

    @staticmethod
    def _meta(s: str, pattern: str, replacement: str) -> str:
        new, count = re.subn(pattern, replacement, s, count=1, flags=re.S)
        if count != 1:
            raise SystemExit(f"index.html: expected one match for {pattern}")
        return new

    def homepage(self, catalogue_html: str) -> str:
        return self._between(self.source, "<!-- seo:catalogue:start -->",
                             "<!-- seo:catalogue:end -->", catalogue_html)

    def page(self, *, title: str, description: str, url: str, og_type: str,
             image: str | None, jsonld: list, main_html: str,
             app_argument: str | None = None, app_route: str | None = None,
             route_signed_out_only: bool = False) -> str:
        s = self.source
        s = self._meta(s, r"<title>.*?</title>", f"<title>{esc(title)}</title>")
        s = self._meta(s, r'<meta name="description"\s+content="[^"]*">',
                       f'<meta name="description" content="{esc(description)}">')
        s = self._meta(s, r'<link rel="canonical" href="[^"]*">', f'<link rel="canonical" href="{esc(url)}">')
        s = self._meta(s, r'<meta property="og:title" content="[^"]*">',
                       f'<meta property="og:title" content="{esc(title)}">')
        s = self._meta(s, r'<meta property="og:description"\s+content="[^"]*">',
                       f'<meta property="og:description" content="{esc(description)}">')
        s = self._meta(s, r'<meta property="og:url" content="[^"]*">', f'<meta property="og:url" content="{esc(url)}">')
        s = self._meta(s, r'<meta property="og:type" content="[^"]*">', f'<meta property="og:type" content="{esc(og_type)}">')
        if image:
            s = self._meta(s, r'<meta property="og:image" content="[^"]*">', f'<meta property="og:image" content="{esc(image)}">')
        if app_argument:
            s = self._meta(s, r'<meta name="apple-itunes-app" content="[^"]*">',
                           f'<meta name="apple-itunes-app" content="app-id=6783863260, app-argument={esc(app_argument)}">')
        blocks = "\n".join(f'  <script type="application/ld+json">\n{json_ld(d)}\n  </script>' for d in jsonld)
        s = self._between(s, "<!-- seo:jsonld:start -->", "<!-- seo:jsonld:end -->", "\n" + blocks + "\n  ")
        s = self._between(s, "<!-- seo:main:start -->", "<!-- seo:main:end -->", "\n        " + main_html + "\n        ")
        if app_route:
            # The app uses hash routes: open its screen for this page. Runs
            # after the page's own scripts (mobile app bar) and before Flutter
            # starts; keeps the query (referral, web=true) and history.
            tag = '<script src="flutter_bootstrap.js" async></script>'
            if s.count(tag) != 1:
                raise SystemExit("index.html: expected one flutter_bootstrap.js tag")
            route = json.dumps(app_route)
            # Title pages: signed-in visitors keep the existing flow (the
            # deep-link service opens the title), so the app never navigates
            # twice; signed-out visitors open the app's title screen.
            guard = ("var signedIn = false;\n    try { signedIn = window.localStorage.getItem('flutter.isUserLoggedIn') === 'true'; } catch (_) { }\n    "
                     if route_signed_out_only else "var signedIn = false;\n    ")
            s = s.replace(tag, "<script>\n    " + guard + "if (!window.location.hash && !signedIn) {\n"
                          f"      history.replaceState(null, '', '/' + window.location.search + '#' + {route});\n"
                          "    }\n  </script>\n  " + tag)
        return s

    def site_json_ld(self) -> list:
        """The Organization/WebSite graph from web/index.html, for sub-pages."""
        a = self.source.index("<!-- seo:jsonld:start -->")
        b = self.source.index("<!-- seo:jsonld:end -->")
        match = re.search(r'<script type="application/ld\+json">(.*?)</script>', self.source[a:b], re.S)
        return [json.loads(match.group(1).replace("<\\/", "</"))] if match else []


# --------------------------------------------------------------- writing

def write_atomic(path: str, content: str) -> None:
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix=".seo-", suffix=".tmp")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(content)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


# Only these generated locations can ever be deleted. Everything else in the
# web root (index.html, .well-known/, Flutter assets, static pages) is never
# removed by this script, even if a manifest lists it.
REMOVABLE_PREFIXES = tuple(f"{seg}/" for seg, *_ in TYPES.values()) + tuple(
    f"{folder}/" for folder, *_ in CATEGORIES)


def is_removable(rel: str) -> bool:
    parts = rel.split("/")
    return (not rel.startswith("/") and ".." not in parts and "" not in parts[:-1]
            and rel.endswith("/index.html") and rel.startswith(REMOVABLE_PREFIXES))


def remove_stale(web_dir: str, previous: list[str], current: set[str]) -> list[str]:
    removed = []
    for rel in previous:
        if rel in current or not is_removable(rel):
            continue
        path = os.path.join(web_dir, rel)
        if os.path.isfile(path):
            os.remove(path)
            removed.append(rel)
            folder = os.path.dirname(path)
            # Remove now-empty folders this script created (never web_dir).
            while folder and os.path.abspath(folder) != os.path.abspath(web_dir):
                try:
                    os.rmdir(folder)
                except OSError:
                    break
                folder = os.path.dirname(folder)
    return removed


def title_pages_in(files: list[str]) -> int:
    return sum(1 for rel in files
               if rel.count("/") == 2 and rel.split("/")[0] in {v[0] for v in TYPES.values()})


def build(web_dir: str, api: str, timeout: float, robots_ai: str,
          allow_large_removal: bool = False, detail: str = "auto",
          detail_max: int = DETAIL_MAX) -> dict:
    index_path = os.path.join(web_dir, "index.html")
    template_path = os.path.join(web_dir, ".seo-template.html")
    # The pristine built index.html is kept as the template, so re-running
    # (e.g. from cron) never stacks catalogue sections. A freshly deployed
    # build (empty catalogue slot) always replaces the kept template.
    with open(index_path, encoding="utf-8") as handle:
        current = handle.read()
    if "<!-- seo:catalogue:start --><!-- seo:catalogue:end -->" in current \
            or not os.path.isfile(template_path):
        source = current
        write_atomic(template_path, source)
    else:
        with open(template_path, encoding="utf-8") as handle:
            source = handle.read()
    template = Template(source)

    titles, trending_keys = fetch_catalogue(api, timeout)  # raises before any write
    if detail == "auto":
        titles, detail_stats = enrich_with_detail(titles, api, timeout, detail_max)
    else:
        detail_stats = {"mode": "off"}

    # Safety: an empty or sharply smaller catalogue is far more likely an API
    # problem than real unpublishing, so keep the existing pages unless told.
    manifest_path = os.path.join(web_dir, MANIFEST)
    previous = []
    if os.path.isfile(manifest_path):
        try:
            with open(manifest_path, encoding="utf-8") as handle:
                previous = json.load(handle).get("files", [])
        except (ValueError, OSError):
            previous = []
    before = title_pages_in(previous)
    if not allow_large_removal and before:
        if not titles:
            raise CatalogueError(f"catalogue returned no titles (had {before}); kept existing pages")
        if before >= 6 and len(titles) < before / 2:
            raise CatalogueError(f"catalogue dropped from {before} to {len(titles)} titles; "
                                 "kept existing pages (re-run with --allow-large-removal if intended)")
    by_key = {(t["type"], t["id"]): t for t in titles}
    trending = [by_key[k] for k in trending_keys if k in by_key]
    newest = sorted((t for t in titles if t["type"] != "MINI_SERIES"),
                    key=lambda t: (t["release_date"] or "", t["id"]), reverse=True)
    minis = [t for t in titles if t["type"] == "MINI_SERIES"]

    site_graph = template.site_json_ld()
    written: dict[str, str] = {}

    # Homepage sections
    sections = []
    if trending:
        sections.append("<h2>Trending on Filmytell</h2>\n        " + title_list(trending))
    if newest:
        sections.append("<h2>New releases</h2>\n        " + title_list(newest, 20))
    if minis:
        sections.append("<h2>Mini-Series</h2>\n        " + title_list(minis, 20))
    sections.append("<h2>Browse</h2>\n        <ul>\n          " + "\n          ".join(
        f'<li><a href="/{folder}/">{esc(heading)}</a></li>' for folder, heading, _, _ in CATEGORIES) + "\n        </ul>")
    written["index.html"] = template.homepage("\n        " + "\n        ".join(sections) + "\n        ")

    # Title pages
    for t in titles:
        label = TYPES[t["type"]][1]
        page_title = f"{t['title']} – {label} | Filmytell"
        jsonld = site_graph + [title_json_ld(t)]
        og_type = "video.movie" if TYPES[t["type"]][2] == "Movie" else "video.tv_show"
        written[title_path(t) + "index.html"] = template.page(
            title=page_title, description=describe(t), url=title_url(t), og_type=og_type,
            image=t["poster"] or None, jsonld=jsonld, main_html=title_main(t),
            app_argument=f"{SITE}/{TYPES[t['type']][0]}/{t['id']}",
            app_route=f"/{TYPES[t['type']][0]}/{t['id']}", route_signed_out_only=True)

    # Category pages (the app opens the matching tab via its hash route)
    for folder, heading, kind, hash_route in CATEGORIES:
        items = [t for t in titles if t["type"] == kind]
        items.sort(key=lambda t: (t["release_date"] or "", t["id"]), reverse=True)
        url = f"{SITE}/{folder}/"
        body = [f"<h1>{esc(heading)} on Filmytell</h1>",
                f"<p>Every {esc(heading.lower())} title available on Filmytell, pay per view with no subscription.</p>"]
        body.append(title_list(items) if items else "<p>No titles in this section right now.</p>")
        body.append('<p><a href="/">Home</a></p>')
        collection = {
            "@context": "https://schema.org", "@type": "CollectionPage",
            "name": f"{heading} on Filmytell", "url": url,
            "isPartOf": {"@id": f"{SITE}/#website"},
            "hasPart": [{"@id": title_url(t) + "#content"} for t in items],
        }
        written[f"{folder}/index.html"] = template.page(
            title=f"{heading} – Filmytell", description=f"Watch {heading.lower()} on Filmytell: pay per view, no subscription.",
            url=url, og_type="website", image=None, jsonld=site_graph + [collection],
            main_html="\n        ".join(body), app_route=hash_route)

    # sitemap.xml (canonical host only; lastmod only when the API reports it)
    entries = [(f"{SITE}/", None)]
    entries += [(f"{SITE}/{folder}/", None) for folder, _, _, _ in CATEGORIES]
    entries += [(title_url(t), t["modified"]) for t in sorted(titles, key=lambda t: (t["type"], t["id"]))]
    entries += [(f"{SITE}/{page}", None) for page in STATIC_PAGES if os.path.isfile(os.path.join(web_dir, page))]
    xml = ['<?xml version="1.0" encoding="UTF-8"?>',
           '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">']
    for loc, lastmod in entries:
        xml.append(f"  <url><loc>{esc(loc)}</loc>" + (f"<lastmod>{lastmod}</lastmod>" if lastmod else "") + "</url>")
    xml.append("</urlset>")
    written["sitemap.xml"] = "\n".join(xml) + "\n"

    # robots.txt: everything public stays crawlable (as today: no robots.txt).
    robots = ["# Filmytell website", "User-agent: *", "Allow: /"]
    if robots_ai == "block":
        robots = ["# Filmytell website", "User-agent: *", "Allow: /", ""]
        # Model-training crawlers only; search/answer crawlers stay allowed.
        for bot in ("GPTBot", "ClaudeBot", "CCBot", "Google-Extended", "Applebot-Extended"):
            robots += [f"User-agent: {bot}", "Disallow: /", ""]
    robots += ["", f"Sitemap: {SITE}/sitemap.xml", ""]
    written["robots.txt"] = "\n".join(robots)

    # Write, then remove pages of titles that are no longer public.
    for rel, content in written.items():
        write_atomic(os.path.join(web_dir, rel), content)
    generated = sorted(r for r in written if r != "index.html")
    removed = remove_stale(web_dir, previous, set(generated))
    write_atomic(manifest_path, json.dumps({
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "files": generated,
    }, indent=2) + "\n")
    return {"titles": len(titles), "pages": len(written), "removed": removed,
            "by_type": {k: sum(1 for t in titles if t["type"] == k) for k in TYPES},
            "detail": detail_stats}


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--web-dir", default="build/web")
    parser.add_argument("--api-base", default=API_BASE)
    parser.add_argument("--timeout", type=float, default=20)
    parser.add_argument("--allow-large-removal", action="store_true",
                        help="accept an empty or much smaller catalogue (real bulk unpublishing)")
    parser.add_argument("--ai-crawlers", choices=["allow", "block"], default="allow",
                        help="robots.txt policy for AI crawlers (default allow: unchanged from today)")
    parser.add_argument("--detail", choices=["auto", "off"], default="auto",
                        help="use the public Content Detail API per title (auto: when deployed)")
    parser.add_argument("--detail-max", type=int, default=DETAIL_MAX,
                        help=f"cap on detail requests per run (default {DETAIL_MAX})")
    args = parser.parse_args(argv)
    api = args.api_base if args.api_base.endswith("/") else args.api_base + "/"
    try:
        result = build(args.web_dir, api, args.timeout, args.ai_crawlers,
                       allow_large_removal=args.allow_large_removal, detail=args.detail,
                       detail_max=max(0, args.detail_max))
    except CatalogueError as error:
        print(f"seo_prerender: catalogue unavailable, nothing changed: {error}", file=sys.stderr)
        return 2
    print(f"seo_prerender: {result['titles']} titles {result['by_type']}, "
          f"{result['pages']} files written, {len(result['removed'])} stale removed, "
          f"detail API {result['detail']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
