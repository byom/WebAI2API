"""
WebAI2API  -  End-to-end API smoke test.

What this script does
---------------------
1. Reads the prompt text from ``prompt.txt`` (same folder).
2. Auto-detects the server base URL and auth token from
   ``data/config.yaml`` (falling back to ``config.example.yaml``).
3. Calls ``GET /v1/models`` to list available models.
4. Picks a model (CLI --model wins, otherwise the first one returned by
   the server) and sends the prompt to ``POST /v1/chat/completions``
   with ``stream: true`` (uses the server heartbeat / keepalive).
5. Prints streamed deltas live and extracts any images returned
   (base64 data-URL, http(s) URLs and markdown images), saving them
   next to this script under ``test_output/``.

Usage
-----
    python test_api.py
    python test_api.py --model gemini-3-pro
    python test_api.py --base-url http://localhost:3000 --api-key sk-xxx
    python test_api.py --no-stream

Requires: requests, pyyaml  (installed automatically by test.bat)
"""

from __future__ import annotations

import argparse
import base64
import binascii
import json
import re
import sys
import time
from pathlib import Path
from typing import Any

import requests

try:
    import yaml  # type: ignore
except ImportError:  # pragma: no cover
    yaml = None


ROOT = Path(__file__).resolve().parent
PROMPT_FILE = ROOT / "prompt.txt"
OUTPUT_DIR = ROOT / "test_output"


# ---------------------------------------------------------------------------
# Config loading
# ---------------------------------------------------------------------------
def _load_yaml(path: Path) -> dict[str, Any] | None:
    """Load a YAML file, tolerating missing PyYAML with a tiny fallback."""
    if not path.is_file():
        return None
    text = path.read_text(encoding="utf-8")
    if yaml is not None:
        return yaml.safe_load(text) or {}
    # Minimal fallback parser: only reads ``server.port`` and ``server.auth``.
    result: dict[str, Any] = {"server": {}}
    in_server = False
    for raw in text.splitlines():
        line = raw.rstrip()
        if not line or line.lstrip().startswith("#"):
            continue
        if not line.startswith(" "):
            in_server = line.split(":", 1)[0].strip() == "server"
            continue
        if in_server and ":" in line:
            key, _, value = line.strip().partition(":")
            value = value.split("#", 1)[0].strip().strip('"').strip("'")
            if key in ("port", "auth") and value:
                result["server"][key] = int(value) if key == "port" else value
    return result


def detect_server_config() -> tuple[str, str]:
    """Return (base_url, api_key) from the project config files."""
    for candidate in (ROOT / "data" / "config.yaml", ROOT / "config.example.yaml"):
        cfg = _load_yaml(candidate)
        if not cfg:
            continue
        server = (cfg.get("server") or {})
        port = server.get("port", 3000)
        auth = server.get("auth", "sk-change-me-to-your-secure-key")
        print(f"[config] loaded from: {candidate.relative_to(ROOT)}")
        return f"http://127.0.0.1:{port}", str(auth)
    # Defaults if nothing found.
    return "http://127.0.0.1:3000", "sk-change-me-to-your-secure-key"


# ---------------------------------------------------------------------------
# HTTP helpers
# ---------------------------------------------------------------------------
def fetch_models(base_url: str, api_key: str) -> list[dict[str, Any]]:
    resp = requests.get(
        f"{base_url}/v1/models",
        headers={"Authorization": f"Bearer {api_key}"},
        timeout=15,
    )
    resp.raise_for_status()
    payload = resp.json()
    if isinstance(payload, dict) and isinstance(payload.get("data"), list):
        return payload["data"]
    if isinstance(payload, list):
        return payload
    return []


def chat_completions(
    base_url: str,
    api_key: str,
    model: str,
    prompt: str,
    stream: bool,
) -> str:
    """Send the prompt and return the full concatenated assistant text."""
    body = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "stream": stream,
    }
    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    url = f"{base_url}/v1/chat/completions"

    print(f"\n[request] POST {url}")
    print(f"[request] model={model!r}  stream={stream}")
    print(f"[request] prompt length = {len(prompt)} chars")

    if not stream:
        resp = requests.post(url, headers=headers, json=body, timeout=600)
        resp.raise_for_status()
        data = resp.json()
        content = (
            data.get("choices", [{}])[0]
            .get("message", {})
            .get("content", "")
        )
        print("\n---- response ----")
        print(content)
        return content or ""

    # Streaming (SSE) mode -----------------------------------------------
    full_text: list[str] = []
    started = time.time()
    last_tick = started
    with requests.post(
        url, headers=headers, json=body, stream=True, timeout=(15, 600)
    ) as resp:
        resp.raise_for_status()
        print("\n---- stream ----")
        for raw in resp.iter_lines(decode_unicode=True):
            if raw is None:
                continue
            if raw == "":
                continue
            if raw.startswith(":"):
                now = time.time()
                if now - last_tick > 5:
                    print(f"[heartbeat] {raw.strip()}  (elapsed {now - started:.1f}s)")
                    last_tick = now
                continue
            if not raw.startswith("data:"):
                continue
            payload = raw[5:].strip()
            if payload == "[DONE]":
                break
            try:
                chunk = json.loads(payload)
            except json.JSONDecodeError:
                print(f"[warn] non-JSON SSE payload: {payload[:80]}")
                continue
            delta = (
                chunk.get("choices", [{}])[0]
                .get("delta", {})
                .get("content")
            )
            if delta:
                print(delta, end="", flush=True)
                full_text.append(delta)
    print()
    return "".join(full_text)


# ---------------------------------------------------------------------------
# Image / asset extraction
# ---------------------------------------------------------------------------
DATA_URL_RE = re.compile(r"data:(image/[a-zA-Z0-9.+-]+);base64,([A-Za-z0-9+/=\s]+)")
MARKDOWN_IMG_RE = re.compile(r"!\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
BARE_URL_RE = re.compile(r"https?://[^\s)>\]]+\.(?:png|jpe?g|gif|webp|bmp)", re.IGNORECASE)


def _ext_from_mime(mime: str) -> str:
    mime = (mime or "image/png").lower()
    if "jpeg" in mime or "jpg" in mime:
        return "jpg"
    if "png" in mime:
        return "png"
    if "webp" in mime:
        return "webp"
    if "gif" in mime:
        return "gif"
    return "bin"


def save_images_from_text(text: str) -> list[Path]:
    OUTPUT_DIR.mkdir(exist_ok=True)
    saved: list[Path] = []
    ts = time.strftime("%Y%m%d_%H%M%S")

    for idx, (mime, b64) in enumerate(DATA_URL_RE.findall(text)):
        clean = "".join(b64.split())
        try:
            blob = base64.b64decode(clean, validate=False)
        except (ValueError, binascii.Error) as err:
            print(f"[warn] failed to decode base64 image #{idx}: {err}")
            continue
        path = OUTPUT_DIR / f"{ts}_b64_{idx}.{_ext_from_mime(mime)}"
        path.write_bytes(blob)
        saved.append(path)
        print(f"[save] base64 image -> {path}")

    urls: list[str] = []
    urls.extend(MARKDOWN_IMG_RE.findall(text))
    urls.extend(BARE_URL_RE.findall(text))
    urls = [u for u in dict.fromkeys(urls) if not u.startswith("data:")]
    for idx, url in enumerate(urls):
        try:
            resp = requests.get(url, timeout=60)
            resp.raise_for_status()
            ext = url.rsplit(".", 1)[-1].split("?")[0][:4] or "bin"
            path = OUTPUT_DIR / f"{ts}_url_{idx}.{ext}"
            path.write_bytes(resp.content)
            saved.append(path)
            print(f"[save] url image   -> {path}  ({url})")
        except requests.RequestException as err:
            print(f"[warn] failed to download {url}: {err}")
    return saved


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
def pick_model(models: list[dict[str, Any]], preferred: str | None) -> str:
    if preferred:
        ids = [m.get("id") for m in models]
        if preferred not in ids:
            print(
                f"[warn] model {preferred!r} not in /v1/models list; "
                "sending request anyway (server will reject if invalid)."
            )
        return preferred
    if not models:
        raise SystemExit(
            "[X] The server returned an empty model list. "
            "Finish browser login in the WebUI first, then retry."
        )
    return models[0]["id"]


def main() -> int:
    parser = argparse.ArgumentParser(description="WebAI2API smoke test")
    parser.add_argument("--base-url", default=None, help="override http://host:port")
    parser.add_argument("--api-key", default=None, help="override server auth token")
    parser.add_argument("--model", default=None, help="specify model id to use")
    parser.add_argument(
        "--no-stream",
        action="store_true",
        help="disable SSE streaming (not recommended; may time out on long jobs)",
    )
    parser.add_argument(
        "--prompt-file",
        default=str(PROMPT_FILE),
        help="path to prompt file (default: prompt.txt)",
    )
    args = parser.parse_args()

    prompt_path = Path(args.prompt_file)
    if not prompt_path.is_file():
        print(f"[X] prompt file not found: {prompt_path}")
        return 2
    prompt = prompt_path.read_text(encoding="utf-8").strip()
    if not prompt:
        print(f"[X] prompt file is empty: {prompt_path}")
        return 2

    base_url, api_key = detect_server_config()
    if args.base_url:
        base_url = args.base_url.rstrip("/")
    if args.api_key:
        api_key = args.api_key
    print(f"[config] base_url = {base_url}")
    print(f"[config] api_key  = {api_key[:6]}***{api_key[-4:] if len(api_key) > 10 else ''}")

    # Step 1: health check via /v1/models ---------------------------------
    print("\n[step 1/2] GET /v1/models ...")
    try:
        models = fetch_models(base_url, api_key)
    except requests.HTTPError as err:
        print(f"[X] /v1/models failed: HTTP {err.response.status_code} - {err.response.text[:200]}")
        return 1
    except requests.RequestException as err:
        print(f"[X] cannot reach server at {base_url}: {err}")
        print("    Is the WebAI2API server running? Start it via: start.bat")
        return 1

    if models:
        preview = ", ".join(m.get("id", "?") for m in models[:5])
        print(f"[ok ] server returned {len(models)} model(s). Sample: {preview}"
              + (" ..." if len(models) > 5 else ""))
    else:
        print("[warn] server returned 0 models - no worker has finished login yet.")

    model_id = pick_model(models, args.model)
    print(f"[info] using model: {model_id}")

    # Step 2: send the prompt --------------------------------------------
    print("\n[step 2/2] POST /v1/chat/completions ...")
    try:
        text = chat_completions(
            base_url=base_url,
            api_key=api_key,
            model=model_id,
            prompt=prompt,
            stream=not args.no_stream,
        )
    except requests.HTTPError as err:
        print(f"[X] request failed: HTTP {err.response.status_code} - {err.response.text[:300]}")
        return 1
    except requests.RequestException as err:
        print(f"[X] request failed: {err}")
        return 1

    if not text:
        print("[X] server returned empty content.")
        return 1

    saved = save_images_from_text(text)
    print("\n============================================================")
    print(f"[done] text length : {len(text)} chars")
    print(f"[done] images saved: {len(saved)} file(s) under {OUTPUT_DIR}")
    print("============================================================")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n[abort] interrupted by user.")
        sys.exit(130)
