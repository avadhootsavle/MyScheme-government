"""Local myScheme replica preview server with read-only public scheme details."""
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs
from urllib.request import Request, urlopen
from pathlib import Path
import json

ROOT = Path(__file__).parent
DETAILS = ROOT / "scheme-details"
DETAILS.mkdir(exist_ok=True)
API_KEY = "tYTy5eEhlu9rFjyxuCr7ra7ACp4dv1RH8gWuHTDc"

class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ROOT), **kwargs)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/api/scheme-detail":
            slug = parse_qs(parsed.query).get("slug", [""])[0]
            if not slug or any(c not in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_" for c in slug):
                return self.send_error(400, "Invalid scheme slug")
            cached = DETAILS / (slug + ".json")
            try:
                if cached.exists():
                    payload = json.loads(cached.read_text(encoding="utf-8"))
                else:
                    req = Request(
                        "https://api.myscheme.gov.in/schemes/v6/public/schemes",
                        data=json.dumps([slug]).encode("utf-8"),
                        headers={
                            "Content-Type": "application/json",
                            "x-api-key": API_KEY,
                            "User-Agent": "myScheme-local-replica/1.0",
                        },
                        method="POST",
                    )
                    with urlopen(req, timeout=20) as response:
                        source = json.loads(response.read().decode("utf-8"))
                    record = next((item for item in source.get("data", []) if item.get("slug") == slug), None)
                    if record is None:
                        return self.send_error(404, "Scheme not found")
                    payload = {"slug": slug, "content": record.get("en", {})}
                    cached.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
                body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "public, max-age=3600")
                self.end_headers()
                self.wfile.write(body)
            except Exception as exc:
                body = json.dumps({"error": "Scheme details are temporarily unavailable", "detail": str(exc)}).encode()
                self.send_response(502)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            return
        return super().do_GET()

if __name__ == "__main__":
    address = ("127.0.0.1", 8000)
    print("myScheme replica at http://127.0.0.1:8000")
    ThreadingHTTPServer(address, Handler).serve_forever()
