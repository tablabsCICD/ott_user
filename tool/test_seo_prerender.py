"""Offline tests for tool/seo_prerender.py (no network).

Run: python3 -m unittest discover -s tool -p 'test_seo_prerender.py'
"""
import json
import os
import re
import shutil
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(__file__))
import seo_prerender as sp  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

MOVIE = {
    "id": 39, "title": "NIRBHAYA ", "contentType": "MOVIE",
    "description": "Based on a true event.", "runtime": 108,
    "releaseDate": "2026-12-11", "price": 49.0, "languageList": "['Hindi']",
    "castList": "[]", "genreList": "['Drama']", "directorList": "[]",
    "ageRating": "A (Adults Only)",
    "posterUrlList": "['https://cdn.example/p39.jpg']",
    "trailerUrl": "https://d3vbkzy3heipvb.cloudfront.net/output/x/x.m3u8",
    "trailerRuntime": 2, "mediaHouseName": "Diva Films Production",
}
SERIES = {
    "id": 9, "title": "अविनाश बळवंत कुलकर्णी", "contentType": "SERIES",
    "description": "पौराणिक", "languageList": "['Marathi']",
    "genreList": "['Horror']", "castList": "['Actor A', 'Actor B']",
    "price": 49, "posterUrlList": "['https://cdn.example/p9.jpg']",
}
MINI = {
    "id": "1", "title": "Yeshu – A Divine Tale", "description": "A journey.",
    "posterUrl": "https://cdn.example/m1.jpg", "totalParts": "11",
    "category": "Drama", "approvalStatus": "APPROVED",
    "approvedDateTime": "1796800103000",
    "languageList": "[{'language': 'Korean', 'fileUrl': None}]",
    "mediaHouseRevenue": "1234", "AdminRevnue": "99", "totalRevenue": "777",
}
MINI_PENDING = dict(MINI, id="2", title="Not approved yet", approvalStatus="PENDING")


def fake_catalogue(titles_raw, trending=()):
    def fetch(api, timeout):
        titles = []
        for raw, forced in titles_raw:
            t = sp.normalise(raw, forced)
            if t:
                titles.append(t)
        keys = [(t["type"], t["id"]) for t in titles if (t["type"], t["id"]) in trending]
        return titles, keys
    return fetch


class SeoPrerenderTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        shutil.copy(os.path.join(ROOT, "web", "index.html"), os.path.join(self.dir, "index.html"))
        for page in ("about-us.html", "privacy-policy.html"):
            open(os.path.join(self.dir, page), "w").write("<html></html>")
        self._real_fetch = sp.fetch_catalogue
        self._real_detail = sp.fetch_detail
        # Default: detail API not deployed (as in production on 14 Dec 2026).
        self.detail_calls = []
        self.details = None

        def fake_detail(api, timeout, kind, content_id):
            self.detail_calls.append((kind, content_id))
            if self.details is None:
                return sp.DETAIL_NO_ENDPOINT, None
            return self.details.get((kind, content_id), (sp.DETAIL_UNAVAILABLE, None))
        sp.fetch_detail = fake_detail

    def tearDown(self):
        sp.fetch_catalogue = self._real_fetch
        sp.fetch_detail = self._real_detail
        shutil.rmtree(self.dir)

    def run_build(self, titles_raw, trending=()):
        sp.fetch_catalogue = fake_catalogue(titles_raw, trending)
        return sp.build(self.dir, "https://api.invalid/", 1, "allow")

    def read(self, rel):
        return open(os.path.join(self.dir, rel), encoding="utf-8").read()

    def test_pages_sitemap_robots(self):
        result = self.run_build([(MOVIE, None), (SERIES, None), (MINI, "MINI_SERIES"),
                                 (MINI_PENDING, "MINI_SERIES")], trending={("MOVIE", 39)})
        self.assertEqual(result["titles"], 3, "unapproved mini-series excluded")
        for rel in ("movie/39/index.html", "series/9/index.html", "miniseries/1/index.html",
                    "movies/index.html", "series/index.html", "short-films/index.html",
                    "mini-series/index.html", "sitemap.xml", "robots.txt"):
            self.assertTrue(os.path.isfile(os.path.join(self.dir, rel)), rel)
        self.assertFalse(os.path.exists(os.path.join(self.dir, "miniseries/2")))

        movie = self.read("movie/39/index.html")
        self.assertIn("<title>NIRBHAYA – Movie | Filmytell</title>", movie)
        self.assertEqual(len(re.findall(r"<h1[ >]", movie)), 1)
        self.assertIn('<link rel="canonical" href="https://filmytell.com/movie/39/">', movie)
        self.assertIn('<html lang="en">', movie)
        self.assertEqual(movie.count("facebook-domain-verification"), 1, "Meta tag kept once")
        self.assertIn("flutter_bootstrap.js", movie)
        self.assertIn('"/movie/39"', movie, "opens the app's title screen")
        self.assertNotIn(MOVIE["trailerUrl"], movie, "no media stream URL in HTML")
        self.assertNotIn("d3vbkzy3heipvb", movie)

        blocks = re.findall(r'<script type="application/ld\+json">(.*?)</script>', movie, re.S)
        data = [json.loads(b.replace("<\\/", "</")) for b in blocks]
        film = data[-1]
        self.assertEqual(film["@type"], "Movie")
        self.assertEqual(film["inLanguage"], "hi")
        self.assertEqual(film["duration"], "PT108M")
        self.assertEqual(film["offers"]["price"], "49")
        self.assertNotIn("actor", film, "no invented cast")
        self.assertNotIn("aggregateRating", film, "no invented ratings")

        series = self.read("series/9/index.html")
        self.assertIn('<h1 lang="mr">अविनाश बळवंत कुलकर्णी</h1>', series)
        self.assertIn("Actor A, Actor B", series)

        mini = self.read("miniseries/1/index.html")
        for leak in ("1234", "Revnue", "Revenue", "777"):
            self.assertNotIn(leak, mini, "revenue fields never published")
        self.assertIn('"numberOfEpisodes": 11', mini)

        home = self.read("index.html")
        self.assertIn('<a href="/movie/39/">NIRBHAYA</a>', home)
        self.assertIn("Trending on Filmytell", home)

        root = ET.fromstring(self.read("sitemap.xml"))
        ns = "{http://www.sitemaps.org/schemas/sitemap/0.9}"
        locs = [u.find(ns + "loc").text for u in root]
        self.assertIn("https://filmytell.com/movie/39/", locs)
        self.assertIn("https://filmytell.com/about-us.html", locs)
        self.assertNotIn("https://filmytell.com/miniseries/2/", locs)
        self.assertTrue(all(l.startswith("https://filmytell.com/") for l in locs))
        mini_entry = [u for u in root if u.find(ns + "loc").text.endswith("/miniseries/1/")][0]
        self.assertIsNone(mini_entry.find(ns + "lastmod"),
                          "approval date is not an editorial modification date")
        movie_entry = [u for u in root if u.find(ns + "loc").text.endswith("/movie/39/")][0]
        self.assertIsNone(movie_entry.find(ns + "lastmod"), "no invented lastmod")

        robots = self.read("robots.txt")
        self.assertIn("Sitemap: https://filmytell.com/sitemap.xml", robots)
        self.assertIn("Allow: /", robots)
        self.assertNotIn("Disallow", robots)

    def test_unpublished_title_is_removed_and_rerun_is_stable(self):
        self.run_build([(MOVIE, None), (SERIES, None)])
        self.assertTrue(os.path.isfile(os.path.join(self.dir, "series/9/index.html")))
        first_home = self.read("index.html")
        result = self.run_build([(MOVIE, None)])  # series unpublished
        self.assertIn("series/9/index.html", result["removed"])
        self.assertFalse(os.path.exists(os.path.join(self.dir, "series/9")))
        self.assertTrue(os.path.isfile(os.path.join(self.dir, "series/index.html")))
        home = self.read("index.html")
        self.assertEqual(home.count("Trending on Filmytell") + home.count("New releases"), 1,
                         "sections not stacked on re-run")
        self.assertNotIn("/series/9/", home)
        self.assertNotEqual(first_home, home)

    def test_catalogue_failure_changes_nothing(self):
        self.run_build([(MOVIE, None)])
        before = self.read("index.html")

        def broken(api, timeout):
            raise sp.CatalogueError("HTTP 502")
        sp.fetch_catalogue = broken
        with self.assertRaises(sp.CatalogueError):
            sp.build(self.dir, "https://api.invalid/", 1, "allow")
        self.assertEqual(self.read("index.html"), before)
        self.assertTrue(os.path.isfile(os.path.join(self.dir, "movie/39/index.html")))

    def many_movies(self, n, start=100):
        return [(dict(MOVIE, id=start + i, title=f"Film {i}"), None) for i in range(n)]

    def test_empty_or_sharply_smaller_catalogue_keeps_pages(self):
        self.run_build(self.many_movies(8))
        page = os.path.join(self.dir, "movie/100/index.html")
        self.assertTrue(os.path.isfile(page))
        with self.assertRaises(sp.CatalogueError):
            self.run_build([])  # success:true but no titles
        with self.assertRaises(sp.CatalogueError):
            self.run_build(self.many_movies(2))  # 8 -> 2
        self.assertTrue(os.path.isfile(page), "pages kept after a suspicious answer")
        sp.fetch_catalogue = fake_catalogue(self.many_movies(2))
        result = sp.build(self.dir, "https://api.invalid/", 1, "allow", allow_large_removal=True)
        self.assertEqual(len(result["removed"]), 6, "explicit override removes them")

    def test_manifest_can_never_delete_other_files(self):
        os.makedirs(os.path.join(self.dir, ".well-known"))
        for name in ("assetlinks.json", "apple-app-site-association"):
            open(os.path.join(self.dir, ".well-known", name), "w").write("{}")
        open(os.path.join(os.path.dirname(self.dir), "outside.txt"), "w").write("x")
        self.run_build([(MOVIE, None)])
        manifest = os.path.join(self.dir, sp.MANIFEST)
        data = json.load(open(manifest))
        data["files"] += [".well-known/assetlinks.json", ".well-known/apple-app-site-association",
                          "index.html", "about-us.html", "../outside.txt", "/etc/passwd",
                          "main.dart.js", "movie/../index.html"]
        json.dump(data, open(manifest, "w"))
        self.run_build([(MOVIE, None)])
        for rel in (".well-known/assetlinks.json", ".well-known/apple-app-site-association",
                    "index.html", "about-us.html"):
            self.assertTrue(os.path.isfile(os.path.join(self.dir, rel)), rel)
        self.assertTrue(os.path.isfile(os.path.join(os.path.dirname(self.dir), "outside.txt")))
        os.remove(os.path.join(os.path.dirname(self.dir), "outside.txt"))

    def test_incomplete_new_and_updated_content(self):
        broken = [({"id": 7, "contentType": "MOVIE"}, None),              # no title
                  ({"title": "No id", "contentType": "MOVIE"}, None),     # no id
                  ({"id": "x", "title": "Bad id", "contentType": "MOVIE"}, None),
                  ({"id": 8, "title": "Odd type", "contentType": "AUDIO"}, None)]
        result = self.run_build([(MOVIE, None)] + broken)
        self.assertEqual(result["titles"], 1, "incomplete items skipped, valid one kept")
        updated = dict(MOVIE, description="A new synopsis.")
        new = dict(MOVIE, id=40, title="Brand New")
        self.run_build([(updated, None), (new, None)])
        self.assertIn("A new synopsis.", self.read("movie/39/index.html"))
        self.assertTrue(os.path.isfile(os.path.join(self.dir, "movie/40/index.html")))
        self.assertIn("/movie/40/", self.read("sitemap.xml"))

    def test_title_route_switch_skips_signed_in_visitors(self):
        self.run_build([(MOVIE, None)])
        movie = self.read("movie/39/index.html")
        self.assertIn("flutter.isUserLoggedIn", movie)
        self.assertLess(movie.index("flutter.isUserLoggedIn"), movie.index("flutter_bootstrap.js\" async"))
        category = self.read("movies/index.html")
        self.assertNotIn("flutter.isUserLoggedIn", category)
        self.assertIn('"/movies"', category)

    def test_detail_api_fills_pages_and_lastmod(self):
        detail_movie = {
            "id": 39, "type": "MOVIE", "title": "NIRBHAYA", "description": "Detail synopsis.",
            "releaseDate": "2026-12-11", "releaseTime": "09:00:00",
            "posterUrlList": ["https://cdn.example/d39.jpg"], "trailerUrl": None,
            "trailerRuntime": None, "durationSeconds": 5400, "price": 49, "isPaid": True,
            "coinsPerPart": None, "rentlDuration": "24 hours", "genreList": ["Drama"],
            "languageList": ["Hindi"],
            "castList": [{"name": "Asha", "role": "Actor", "image": None}],
            "crewList": [{"name": "Raj", "role": "Director", "image": None},
                         {"name": "Meera", "role": None, "image": None}],
            "lastModified": "2026-01-01T03:30:00Z",
        }
        # Same numeric id, different record (short_master vs content_list).
        mini7 = dict(MINI, id="39", title="Mini Thirty-Nine")
        detail_mini = {"id": 39, "type": "MINI_SERIES", "title": "Mini Thirty-Nine",
                       "description": None, "releaseDate": None, "trailerUrl": None,
                       "durationSeconds": None, "price": 5, "coinsPerPart": 5,
                       "posterUrlList": [], "castList": [], "crewList": [],
                       "lastModified": "not-a-date"}
        self.details = {("MOVIE", 39): (sp.DETAIL_OK, detail_movie),
                        ("MINI_SERIES", 39): (sp.DETAIL_OK, detail_mini)}
        # SERIES 9 is not in self.details -> "unavailable" -> no page
        result = self.run_build([(MOVIE, None), (SERIES, None), (mini7, "MINI_SERIES")])
        self.assertEqual(result["detail"], {"mode": "used", "ok": 2, "unavailable": 1, "error": 0, "skipped_cap": 0})
        self.assertEqual(sorted(self.detail_calls),
                         [("MINI_SERIES", 39), ("MOVIE", 39), ("SERIES", 9)], "one call per title")
        self.assertFalse(os.path.exists(os.path.join(self.dir, "series/9")),
                         "unavailable title not advertised")
        movie = self.read("movie/39/index.html")
        self.assertIn("Detail synopsis.", movie)
        self.assertIn("https://cdn.example/d39.jpg", movie)
        film = [json.loads(b.replace("<\\/", "</")) for b in
                re.findall(r'<script type="application/ld\+json">(.*?)</script>', movie, re.S)][-1]
        self.assertEqual(film["duration"], "PT90M")
        self.assertEqual(film["actor"], [{"@type": "Person", "name": "Asha"}])
        self.assertEqual(film["director"], [{"@type": "Person", "name": "Raj"}])
        self.assertNotIn("trailer", film, "no trailer advertised when trailerUrl is null")
        mini = self.read("miniseries/39/index.html")
        self.assertIn("Mini Thirty-Nine", mini)
        self.assertNotIn("NIRBHAYA", mini.split("<!-- seo:main:start -->")[1].split("<!-- seo:main:end -->")[0])
        self.assertNotIn("Price", mini, "coins per part is not shown as a price")
        root = ET.fromstring(self.read("sitemap.xml"))
        ns = "{http://www.sitemaps.org/schemas/sitemap/0.9}"
        lastmods = {u.find(ns + "loc").text: getattr(u.find(ns + "lastmod"), "text", None) for u in root}
        self.assertEqual(lastmods["https://filmytell.com/movie/39/"], "2026-01-01T03:30:00Z")
        self.assertIsNone(lastmods["https://filmytell.com/miniseries/39/"], "invalid lastModified omitted")

    def test_detail_api_not_deployed_keeps_list_data(self):
        result = self.run_build([(MOVIE, None), (SERIES, None)])
        self.assertEqual(result["detail"]["mode"], "not-deployed")
        self.assertEqual(len(self.detail_calls), 1, "stops after the first answer")
        self.assertTrue(os.path.isfile(os.path.join(self.dir, "series/9/index.html")))
        self.assertNotIn("<lastmod>", self.read("sitemap.xml"))

    def test_detail_api_failing_is_not_hammered(self):
        self.details = {}
        errors = {(k, i): (sp.DETAIL_ERROR, None) for k, i in [("MOVIE", 100 + n) for n in range(8)]}
        self.details.update(errors)
        result = self.run_build(self.many_movies(8))
        self.assertEqual(result["detail"]["mode"], "failing")
        self.assertEqual(len(self.detail_calls), 3)
        self.assertEqual(result["titles"], 8, "list data kept on transient errors")

    def test_detail_requests_are_capped_per_run(self):
        titles = [sp.normalise(dict(MOVIE, id=100 + n)) for n in range(5)]
        self.details = {("MOVIE", 100 + n): (sp.DETAIL_OK, dict(MOVIE, id=100 + n)) for n in range(5)}
        out, stats = sp.enrich_with_detail(titles, "https://api.invalid/", 1, max_requests=2)
        self.assertEqual(len(self.detail_calls), 2)
        self.assertEqual(stats["skipped_cap"], 3)
        self.assertEqual(len(out), 5, "titles past the cap keep their list data")

    def test_content_id_alias(self):
        raw = dict(MOVIE)
        raw["contentId"] = raw.pop("id")
        self.assertEqual(sp.normalise(raw)["id"], MOVIE["id"])

    def test_fetch_detail_status_mapping(self):
        import http.server
        import threading
        answers = {
            "ok": (200, {"id": 7, "type": "MOVIE", "title": "Dawn", "lastModified": None}),
            "envelope": (200, {"success": True, "data": {"id": 7}}),
            "gone": (404, {"message": "Content unavailable"}),
            "route404": (404, {"timestamp": "x", "status": 404, "error": "Not Found", "path": "/x"}),
            "bad": (400, {"message": "Invalid type or ID"}),
            "auth": (401, {"message": "Unauthorized access. Please login again.", "success": False}),
            "boom": (500, {"message": "error"}),
            "html": (200, None),
        }

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                key = self.path.split("/")[1]
                code, body = answers[key]
                raw = b"<html>" if body is None else json.dumps(body).encode()
                self.send_response(code)
                self.end_headers()
                self.wfile.write(raw)

            def log_message(self, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            base = f"http://127.0.0.1:{server.server_port}/"
            got = {k: self._real_detail(base + k + "/", 5, "MOVIE", 7)[0] for k in answers}
        finally:
            server.shutdown()
        self.assertEqual(got, {"ok": sp.DETAIL_OK, "envelope": sp.DETAIL_NO_ENDPOINT,
                               "gone": sp.DETAIL_UNAVAILABLE, "route404": sp.DETAIL_NO_ENDPOINT,
                               "bad": sp.DETAIL_UNAVAILABLE, "auth": sp.DETAIL_NO_ENDPOINT,
                               "boom": sp.DETAIL_ERROR, "html": sp.DETAIL_ERROR})

    def test_parsing_helpers(self):
        self.assertEqual(sp.iso_instant("2026-01-01T03:30:00Z"), "2026-01-01T03:30:00Z")
        self.assertEqual(sp.iso_instant("2026-01-01T09:00:00+05:30"), "2026-01-01T03:30:00Z")
        for bad in (None, "", "null", "2026-01-01", "garbage", "2026-01-01T03:30:00", "2999-01-01T00:00:00Z"):
            self.assertIsNone(sp.iso_instant(bad), bad)
        self.assertEqual(sp.names("['Hindi', 'Marathi']"), ["Hindi", "Marathi"])
        self.assertEqual(sp.names("[{'language': 'Korean', 'fileUrl': None}]", "language"), ["Korean"])
        self.assertEqual(sp.names("[]"), [])
        self.assertEqual(sp.names("None"), [])
        self.assertEqual(sp.iso_date("1796800103000"), "2026-12-09")
        self.assertIsNone(sp.iso_date("not a date"))
        self.assertIsNone(sp.normalise({"id": 5, "title": "x", "contentType": "PODCAST"}))
        self.assertIn("&lt;script&gt;", sp.esc("<script>"))


if __name__ == "__main__":
    unittest.main()
