"""Resumable raw-page acquisition for the Forever importer."""
import hashlib
from http.client import HTTPException
import json
import os
import tempfile
import time
import urllib.error
import urllib.request
from datetime import timezone
from email.utils import parsedate_to_datetime
from pathlib import Path
from urllib.parse import urlsplit

MAX_AGE = 30 * 86400
TEMPORARY = {408, 429, 500, 502, 503, 504}


def atomic_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as f:
        temp = Path(f.name)
        try:
            json.dump(value, f, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
            f.close()
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def page_path(url):
    parts = urlsplit(url)
    if (parts.scheme != "https" or parts.netloc not in {"www.wowhead.com", "nether.wowhead.com"}
            or not parts.path.startswith("/forever/") or parts.query or parts.fragment
            or ".." in parts.path.split("/")):
        raise ValueError(f"unexpected Forever URL: {url}")
    return Path(parts.netloc) / parts.path.lstrip("/")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def retrieve(url):
    """Fetch a public tooltip or a raw page already available in Firecrawl's index."""
    opener = urllib.request.build_opener(NoRedirect())
    if urlsplit(url).hostname == "nether.wowhead.com":
        req = urllib.request.Request(url, headers={"User-Agent": "AHGold/1.0", "Accept": "application/json"})
        with opener.open(req, timeout=60) as response:
            if response.status != 200:
                raise ValueError(f"tooltip returned HTTP {response.status}")
            content = response.read().decode()
            tooltip = json.loads(content)
            if not isinstance(tooltip, dict) or not isinstance(tooltip.get("tooltip"), str) or not tooltip["tooltip"].strip():
                raise ValueError("missing spell tooltip")
            return content

    key = os.environ.get("FIRECRAWL_API_KEY")
    if not key:
        raise ValueError("set FIRECRAWL_API_KEY for indexed pages or supply a --pages archive")
    body = {"url": url, "formats": ["rawHtml"], "minAge": 1, "maxAge": 7 * 86400 * 1000}
    req = urllib.request.Request("https://api.firecrawl.dev/v2/scrape", data=json.dumps(body).encode(),
                                 headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"})
    with opener.open(req, timeout=90) as response:
        payload = json.load(response)
    data = payload.get("data") or {}
    meta = data.get("metadata") or {}
    if not payload.get("success") or meta.get("statusCode") != 200 or not data.get("rawHtml"):
        raise ValueError("no successful raw HTML in Firecrawl's index")
    return data["rawHtml"]


def retry_delay(exc, attempt):
    value = exc.headers.get("Retry-After") if isinstance(exc, urllib.error.HTTPError) else None
    if value:
        try:
            return max(0, int(value))
        except ValueError:
            try:
                when = parsedate_to_datetime(value)
                if when.tzinfo is None:
                    when = when.replace(tzinfo=timezone.utc)
                return max(0, when.timestamp() - time.time())
            except (TypeError, ValueError, OverflowError):
                pass
    return 2 ** (attempt + 1)


class PageCache:
    def __init__(self, directory, pages=None, transport=retrieve):
        self.directory = directory
        self.pages = pages
        self.transport = transport
        self.last_start = None
        self.last_url = None
        self.stats = {"requests": 0, "hits": 0, "archive": 0, "stale": []}

    def get(self, url):
        self.last_url = url
        relative = page_path(url)
        if self.pages:
            file = self.pages / relative
            if file.is_file():
                self.stats["archive"] += 1
                return file.read_text(encoding="utf-8")

            raise ValueError(f"missing archive page {relative}")

        path = self.directory / (hashlib.sha256(url.encode()).hexdigest() + ".json")
        old = None
        if path.is_file():
            try:
                entry = json.loads(path.read_text(encoding="utf-8"))
                if entry["url"] == url and isinstance(entry["raw"], str) and entry["raw"]:
                    if time.time() - entry["time"] < MAX_AGE:
                        self.stats["hits"] += 1
                        return entry["raw"]
                    old = entry["raw"]
            except (ValueError, KeyError, TypeError):
                pass
        try:
            content = self._request(url)
        except (ValueError, OSError) as exc:
            if old:
                self.stats["stale"].append({"url": url, "reason": str(exc)})
                return old
            raise ValueError(f"{url}: {exc}") from exc
        atomic_json(path, {"url": url, "time": time.time(), "raw": content})
        return content

    def _request(self, url):
        for attempt in range(3):
            if self.last_start is not None:
                time.sleep(max(0, self.last_start + 2 - time.monotonic()))
            self.last_start = time.monotonic()
            self.stats["requests"] += 1
            try:
                return self.transport(url)
            except urllib.error.HTTPError as exc:
                if exc.code not in TEMPORARY or attempt == 2:
                    raise
                delay = retry_delay(exc, attempt)
                if delay > 120:
                    raise OSError(f"HTTP {exc.code}: server requested {delay:g}s retry delay") from exc
                time.sleep(delay)
            except (OSError, HTTPException) as exc:
                if attempt == 2:
                    raise OSError(f"page request failed after three attempts: {exc}") from exc
                time.sleep(retry_delay(exc, attempt))
