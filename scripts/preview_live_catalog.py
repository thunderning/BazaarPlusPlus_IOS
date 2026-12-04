"""Serve a loopback-only preview backed by disposable copies of the game cache."""

import argparse
import json
import sqlite3
import tempfile
from contextlib import closing
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from uuid import uuid4

PIRANHA = "840b6bc5-4786-40bc-b864-cc5c2b78641a"
CHUM = "c7435ab5-dd8b-4c78-a5a4-6b2795dacaf3"
NEW_CARD = "5ba93d88-4cd0-4d5b-9d89-7589604bec05"
SKILL = "813b4dd8-3fd3-4824-be6e-bce2b1f175a3"
TRANSLATION = "catalog-refresh-fixture"


class Fixture:
    def __init__(self, source, work):
        self.lock = Lock()
        self.revision = str(uuid4())
        self.updated = False
        self.replaced_art = False
        self.game = work / "GameData.db"
        self.zh = work / "zh-CN.bytes"
        for original, copy in ((source / "GameData.db", self.game), (source / "translations/zh-CN.bytes", self.zh)):
            with closing(sqlite3.connect(original.resolve().as_uri() + "?mode=ro", uri=True)) as source_db:
                with closing(sqlite3.connect(copy)) as dest_db:
                    source_db.backup(dest_db)

    def snapshot(self):
        with closing(sqlite3.connect(self.game)) as game, closing(sqlite3.connect(self.zh)) as zh:
            templates = [json.loads(raw) for (raw,) in game.execute("SELECT Data FROM cards")]
            translations = dict(zh.execute("SELECT hash, text FROM translation"))
        return json.dumps({"templates": templates, "translations": translations}, ensure_ascii=False).encode()

    def update(self):
        if self.updated:
            return
        with closing(sqlite3.connect(self.game)) as game, game:
            (raw,) = game.execute("SELECT Data FROM cards WHERE lower(Id)=?", (PIRANHA,)).fetchone()
            card = json.loads(raw)
            card["Tiers"]["Bronze"]["Attributes"]["DamageAmount"] = 37
            encoded = json.dumps(card).encode()
            game.execute("UPDATE cards SET Data=? WHERE lower(Id)=?", (encoded, PIRANHA))
            game.execute("DELETE FROM cards WHERE lower(Id)=?", (CHUM,))
            card.update(Id=NEW_CARD, InternalName="Piranha Drill",
                        ArtKey="catalog-refresh-fixture-art")
            card["Localization"]["Title"] = {"Key": TRANSLATION, "Text": "Piranha Drill"}
            game.execute("INSERT INTO cards VALUES (?, ?)", (NEW_CARD, json.dumps(card).encode()))
        with closing(sqlite3.connect(self.zh)) as zh, zh:
            zh.execute("INSERT INTO translation VALUES (?, ?)", (TRANSLATION, "新食人鱼"))
        self.revision = str(uuid4())
        self.updated = True


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, fixture, *args, **kwargs):
        self.fixture = fixture
        super().__init__(*args, **kwargs)

    def do_GET(self):
        if self.path.startswith("/current-art/"):
            with self.fixture.lock:
                current = f"/current-art/{self.fixture.revision}/"
                if self.path == current + SKILL:
                    card = SKILL
                elif self.path == current + NEW_CARD and self.fixture.updated:
                    card = "6146cacd-202c-489f-88c0-f77ef3e0fda6" if self.fixture.replaced_art else PIRANHA
                else:
                    card = None
            if card is None:
                self.send_error(404)
                return
            data = (Path(self.directory) / "art" / f"{card}.webp").read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "image/webp")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if self.path != "/current-catalog.json":
            return super().do_GET()
        with self.fixture.lock:
            revision = self.fixture.revision
            unchanged = self.headers.get("X-Catalog-Revision") == revision
            data = b"" if unchanged else self.fixture.snapshot()
        self.send_response(304 if unchanged else 200)
        self.send_header("ETag", f'"{revision}"')
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data:
            self.wfile.write(data)

    def do_POST(self):
        with self.fixture.lock:
            if self.path == "/test/revise":
                self.fixture.update()
            elif self.path == "/test/revise-art" and self.fixture.updated:
                self.fixture.replaced_art = True
                self.fixture.revision = str(uuid4())
            else:
                self.send_error(404)
                return
        self.send_response(204)
        self.end_headers()

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("cache", type=Path)
    parser.add_argument("--port", type=int, default=8125)
    opts = parser.parse_args()
    with tempfile.TemporaryDirectory() as scratch:
        fixture = Fixture(opts.cache, Path(scratch))
        handler = partial(Handler, fixture, directory=opts.panel)
        with ThreadingHTTPServer(("127.0.0.1", opts.port), handler) as server:
            print(f"Fixture preview at http://127.0.0.1:{opts.port}/", flush=True)
            server.serve_forever()
