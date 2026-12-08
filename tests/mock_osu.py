"""Tiny fake osu! API for comparing mostplayed.sh and mostplayed.ps1 output."""
import json, re, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs, unquote

N = 230
seen_429 = set()


def beatmapset(i, extended):
    s = {"id": 500 + i // 2, "artist": "Artist %d" % i, "title": "Title %d" % i,
         "artist_unicode": "アーティスト %d" % i, "title_unicode": "Title %d" % i,
         "creator": "Host%d" % i, "user_id": 9000 + i, "status": "ranked", "source": "" if i % 2 else "Some Game, The",
         "genre_id": [3, 4, 99, None][i % 4], "language_id": [3, 2, 14][i % 3], "favourite_count": i * 3,
         "covers": {"card": "x"}, "preview_url": "y"}
    if i == 0:
        s["artist"] = "西野カナ"
        s["title"] = 'Say "Hi", friend ☆'
    if i == 6:
        s["title"] = "Tab\there"
    if extended:
        s["bpm"] = [120, 130.01, 174.5][i % 3]
        s["ranked_date"] = "2014-07-31T19:02:23Z" if i % 2 else "2021-05-20T14:28:04+00:00"
        s["submitted_date"] = "2014-05-05T21:00:00Z"
        s["last_updated"] = "2014-06-01T01:02:03Z"
        s["tags"] = "tag1 tag2, tag3" if i % 5 == 0 else "plain tags"
        if i == 7:
            s["ranked_date"] = None
    return s


def beatmap(i, extended):
    b = {"id": 1000 + i, "beatmapset_id": 500 + i // 2, "difficulty_rating": [3.1419, 5, 4.24715][i % 3],
         "mode": ["osu", "mania"][i % 2], "status": "ranked", "total_length": 83 + i, "user_id": 9000 + i,
         "version": "Insane" if i else "Hard, really"}
    if extended:
        b.update({"url": "https://osu.ppy.sh/beatmaps/%d" % (1000 + i), "is_scoreable": i != 1,
                  "beatmapset": beatmapset(i, True), "bpm": [100.01, 180, None][i % 3], "hit_length": 70 + i,
                  "cs": 4, "ar": 9.3, "accuracy": 8.5, "drain": 6, "max_combo": 900 + i,
                  "count_circles": 300, "count_sliders": 200, "count_spinners": 0,
                  "playcount": 410476 + i, "passcount": 65782, "checksum": "%032x" % (i * 7919),
                  "last_updated": "2014-05-18T17:14:24Z", "failtimes": {"fail": [0] * 100, "exit": [0] * 100}})
        b["owners"] = [[], [{"id": 7000 + i, "username": "Owner %d" % i}],
                       [{"id": 7000 + i, "username": "Owner %d" % i}, {"id": 8000 + i, "username": "Guest %d" % i}]][i % 3]
    return b


def score(i, k):
    sc = {"id": 1780000000 + i * 10 + k, "pp": [124.493, None, 250.696][(i + k) % 3],
          "accuracy": [0.99182, 1, 0.984733][(i + k) % 3], "rank": ["SH", "X", "A"][(i + k) % 3],
          "max_combo": 298 + i, "ended_at": "2020-08-08T22:55:01Z", "is_perfect_combo": k == 0,
          "total_score": 1000000 - k * 1000 if i % 7 else 500000,   # i % 7 == 0: ties
          "legacy_total_score": [15260331, 0][k % 2], "has_replay": k % 2 == 0, "passed": True,
          "mods": [[{"acronym": "DT"}, {"acronym": "HD"}, {"acronym": "CL"}], [], [{"acronym": "DA", "settings": {"x": 1}}]][(i + k) % 3],
          "statistics": [{"great": 603, "ok": 3}, {"perfect": 900, "great": 50, "good": 3, "miss": 1}, {}][(i + k) % 3],
          "user": {"id": 77, "username": "Test User"}, "beatmap": {"id": 1000 + i}}
    if i == 4:
        del sc["ended_at"]
        sc["created_at"] = "2015-08-06T03:58:00+00:00"
    return sc


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        form = parse_qs(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode())
        if self.path == "/oauth/token" and form.get("client_id") == ["42"] and form.get("client_secret") == ["s3cr3t+/="] \
                and form.get("grant_type") == ["client_credentials"] and form.get("scope") == ["public"]:
            return self.send(200, {"token_type": "Bearer", "expires_in": 86400, "access_token": "TOK"})
        self.send(401, {"error": "invalid_client", "message": "Client authentication failed"})

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if self.headers.get("Authorization") != "Bearer TOK" or self.headers.get("x-api-version") != "20220705":
            return self.send(401, {"authentication": "basic"})
        m = re.fullmatch(r"/api/v2/users/([^/]+)", u.path)
        if m:
            name, key = unquote(m.group(1)), q.get("key", [""])[0]
            if (key, name) in (("username", "Test User"), ("id", "77")):
                return self.send(200, {"id": 77, "username": "Test User", "beatmap_playcounts_count": N + 3})
            return self.send(404, {"error": None})
        if u.path == "/api/v2/users/77/beatmapsets/most_played":
            off, lim = int(q.get("offset", ["0"])[0]), min(100, int(q.get("limit", ["5"])[0]))
            return self.send(200, [{"beatmap_id": 1000 + i, "count": 500 - i, "beatmap": beatmap(i, False),
                                    "beatmapset": beatmapset(i, False)} for i in range(off, min(N, off + lim))])
        if u.path == "/api/v2/beatmaps":
            ids = [int(x) - 1000 for x in q.get("ids[]", [])][:50]
            return self.send(200, {"beatmaps": [beatmap(i, True) for i in sorted(ids) if i != 2]})
        m = re.fullmatch(r"/api/v2/beatmaps/(\d+)/scores/users/77(/all)?", u.path)
        if m:
            i = int(m.group(1)) - 1000
            if i == 1:
                return self.send(500, {"error": "should not have been requested"})
            if i in (2, 3):
                return self.send(404, {"error": None})
            if i == 5:
                agent = self.headers.get("User-Agent", "") + str(m.group(2))
                if agent not in seen_429:
                    seen_429.add(agent)
                    return self.send(429, {"error": "Too Many Attempts."})
            if m.group(2):
                return self.send(200, {"scores": [score(i, k) for k in range(i % 4)]})
            return self.send(200, {"position": 15 + i, "score": score(i, 0)})
        self.send(404, {"error": "no route"})


ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), H).serve_forever()
