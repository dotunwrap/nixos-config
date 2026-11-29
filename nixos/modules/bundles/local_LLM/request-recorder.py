#!/usr/bin/env python3
"""Record the conversations the local LLM router serves: prompt, reply, tokens, timings.

Sits in front of llama-swap, owns the public port, forwards bytes untouched, and appends
one JSONL record per request to a per-day file under --log-dir.
"""

import argparse
import http.client
import http.server
import json
import sys
import threading
import time
from datetime import datetime
from pathlib import Path

RECORDED = ("/chat/completions", "/completions", "/responses", "/messages", "/completion")

# A request that names an unloaded model waits out a cold load; systemd ends that, not us.
UPSTREAM_TIMEOUT = 3600 * 3

SKIP_REQUEST = {"connection", "content-length", "host", "accept-encoding"}
SKIP_RESPONSE = {"connection", "content-length", "transfer-encoding", "keep-alive"}
KEPT_REQUEST_FIELDS = (
    "model",
    "messages",
    "input",
    "system",
    "instructions",
    "prompt",
    "max_tokens",
    "max_output_tokens",
    "temperature",
    "top_p",
    "reasoning_effort",
    "chat_template_kwargs",
    "enable_thinking",
    "stream",
)


def text_of(content):
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ""
    parts = []
    for part in content:
        if isinstance(part, dict):
            if part.get("image_url"):
                parts.append("<image>")
            else:
                parts.append(part.get("text") or "")
        else:
            parts.append(str(part))
    return "".join(parts)


def without_image_bytes(message):
    content = message.get("content")
    if not isinstance(content, list):
        return message
    parts = []
    for part in content:
        image = part.get("image_url") if isinstance(part, dict) else None
        if isinstance(image, dict) and str(image.get("url", "")).startswith("data:"):
            parts.append({"type": "image_url", "omitted_base64_bytes": len(str(image["url"]))})
        else:
            parts.append(part)
    return {**message, "content": parts}


class Reply:
    def __init__(self):
        self.content = []
        self.reasoning = []
        self.tool_calls = []
        self.usage = None
        self.finish = None
        self.unparsed = None
        self.has_output = False
        self._in_loading_banner = False

    def _note_reasoning(self, text):
        if not text:
            return
        self.reasoning.append(text)
        if self.has_output:
            return
        # llama-swap's sendLoadingState streams a banner framed by ━━━━━ into reasoning_content
        # while the backend starts; ignore those chunks so ttft_ms measures the model, not the banner.
        if not self._in_loading_banner and (
            text.startswith("━━━━━\n") or "llama-swap loading model:" in text
        ):
            if text.count("━━━━━") < 2:
                self._in_loading_banner = True
            return
        if self._in_loading_banner:
            if "━━━━━" in text:
                self._in_loading_banner = False
            return
        if text.strip():
            self.has_output = True

    def add_delta(self, delta):
        content = delta.get("content") or ""
        if content:
            self.content.append(content)
            self._in_loading_banner = False
            self.has_output = True
        self._note_reasoning(delta.get("reasoning_content") or delta.get("reasoning") or "")
        for position, call in enumerate(delta.get("tool_calls") or []):
            self._in_loading_banner = False
            self.has_output = True
            # Non-streamed messages carry no index: the position in the list is the call's slot.
            index = call.get("index")
            if index is None:
                index = position
            while len(self.tool_calls) <= index:
                self.tool_calls.append({"name": "", "arguments": ""})
            function = call.get("function") or {}
            slot = self.tool_calls[index]
            slot["name"] = slot["name"] or call.get("name") or function.get("name") or ""
            slot["arguments"] += call.get("arguments") or function.get("arguments") or ""

    def feed(self, payload):
        try:
            chunk = json.loads(payload)
        except (ValueError, TypeError):
            text = payload if isinstance(payload, str) else payload.decode("utf-8", "replace")
            self.unparsed = ((self.unparsed or "") + text)[:4000]
            return
        if chunk.get("error") or chunk.get("object") == "error":
            self.unparsed = json.dumps(chunk.get("error") or chunk)[:4000]
        for choice in chunk.get("choices") or []:
            self.add_delta(choice.get("delta") or choice.get("message") or {})
            self.finish = choice.get("finish_reason") or self.finish
        kind = chunk.get("type")
        if kind == "response.output_text.delta":
            text = chunk.get("delta") or ""
            if text:
                self.content.append(text)
                self._in_loading_banner = False
                self.has_output = True
        elif kind == "content_block_delta":
            delta = chunk.get("delta") or {}
            text = delta.get("text") or ""
            if text:
                self.content.append(text)
                self._in_loading_banner = False
                self.has_output = True
            self._note_reasoning(delta.get("thinking") or "")
        elif kind == "message_start":
            message = chunk.get("message") or {}
            if message.get("usage"):
                self.usage = {**(self.usage or {}), **message["usage"]}
        elif kind == "message_delta":
            self.finish = (chunk.get("delta") or {}).get("stop_reason") or self.finish
            if chunk.get("usage"):
                self.usage = {**(self.usage or {}), **chunk["usage"]}
        if isinstance(chunk.get("response"), dict):
            self.usage = chunk["response"].get("usage") or self.usage
        if kind not in ("message_start", "message_delta"):
            self.usage = chunk.get("usage") or self.usage
        self.finish = chunk.get("stop_reason") or self.finish

    def record(self):
        out = {}
        if self.content:
            out["content"] = "".join(self.content)
        if any(self.reasoning):
            out["reasoning"] = "".join(self.reasoning)
        if self.tool_calls:
            out["tool_calls"] = self.tool_calls
        if self.usage:
            out["usage"] = self.usage
        if self.finish:
            out["finish_reason"] = self.finish
        if self.unparsed:
            out["unparsed"] = self.unparsed
        return out


class RecordLog:
    def __init__(self, log_dir, lock):
        self.log_dir = log_dir
        self.lock = lock
        self.date = None
        self.handle = None

    def write(self, record, date):
        with self.lock:
            if date != self.date:
                if self.handle:
                    self.handle.close()
                self.date = date
                path = self.log_dir / f"requests-{date}.jsonl"
                self.handle = open(path, "a", encoding="utf-8", buffering=1)
            self.handle.write(json.dumps(record, ensure_ascii=False) + "\n")


def request_of(body, full):
    if not body:
        return None
    messages = body.get("messages") or []
    if not full:
        return {
            "messages": len(messages),
            "last_user": text_of(messages[-1].get("content"))[-4000:] if messages else None,
        }
    out = {}
    for key, value in body.items():
        if key in KEPT_REQUEST_FIELDS:
            out[key] = [without_image_bytes(m) for m in value] if key == "messages" else value
    return out


def prompt_of(body):
    if not body:
        return None
    messages = body.get("messages") or body.get("input") or []
    return {
        "messages": len(messages),
        "chars": sum(
            len(text_of(m.get("content"))) for m in messages if isinstance(m, dict)
        ),
        "tools": len(body.get("tools") or []),
    }


class Recorder(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    log_message = lambda *a, **k: None
    timeout = 60

    def read_body(self):
        if "chunked" in (self.headers.get("Transfer-Encoding") or "").lower():
            chunks = []
            while True:
                size = int(self.rfile.readline().split(b";")[0].strip() or b"0", 16)
                if size == 0:
                    while self.rfile.readline().strip():
                        pass
                    return b"".join(chunks)
                chunks.append(self.rfile.read(size))
                self.rfile.readline()
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def handle_request(self):
        body = self.read_body()
        try:
            request_json = json.loads(body) if body else None
        except ValueError:
            request_json = None

        headers = {
            key: value
            for key, value in self.headers.items()
            if key.lower() not in SKIP_REQUEST and key.lower() != "transfer-encoding"
        }
        headers["Accept-Encoding"] = "identity"
        headers["Connection"] = "close"

        started = time.monotonic()
        try:
            upstream = http.client.HTTPConnection(*self.upstream, timeout=UPSTREAM_TIMEOUT)
            upstream.request(self.command, self.path, body=body, headers=headers)
            response = upstream.getresponse()
        except (OSError, http.client.HTTPException) as error:
            message = json.dumps({"error": {"message": f"recorder: {error}", "type": "proxy_error"}})
            self.send_response(502)
            self.send_header("Content-Type", "application/json")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(message.encode())
            self.record({"method": self.command, "path": self.path, "status": 502, "error": str(error)})
            return

        streamed = "text/event-stream" in (response.getheader("Content-Type") or "")
        self.close_connection = True
        self.send_response(response.status)
        for key, value in response.getheaders():
            if key.lower() not in SKIP_RESPONSE:
                self.send_header(key, value)
        self.send_header("Connection", "close")
        self.end_headers()

        reply = Reply()
        ttft_ms = None
        aborted = False
        try:
            if streamed:
                while True:
                    line = response.readline()
                    if not line:
                        break
                    chunk_at = time.monotonic()
                    self.wfile.write(line)
                    self.wfile.flush()
                    text = line.decode("utf-8", "replace")
                    if text.startswith("data:"):
                        data = text[5:].strip()
                        if data and data != "[DONE]":
                            reply.feed(data)
                            if ttft_ms is None and reply.has_output:
                                ttft_ms = int((chunk_at - started) * 1000)
            else:
                payload = response.read()
                ttft_ms = int((time.monotonic() - started) * 1000)
                self.wfile.write(payload)
                reply.feed(payload.decode("utf-8", "replace"))
        except (BrokenPipeError, ConnectionResetError):
            aborted = True
        finally:
            upstream.close()

        if aborted or any(path in self.path for path in RECORDED):
            entry = {
                "ts": datetime.now().astimezone().isoformat(timespec="seconds"),
                "method": self.command,
                "path": self.path,
                "status": response.status,
                "model": request_json.get("model") if isinstance(request_json, dict) else None,
                "stream": streamed,
                "ttft_ms": ttft_ms,
                "ms": int((time.monotonic() - started) * 1000),
                "prompt": prompt_of(request_json),
                "request": request_of(request_json, self.full_bodies),
                "client": self.client_address[0],
                "reply": reply.record(),
            }
            if aborted:
                entry["aborted"] = True
            self.record(entry)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = handle_request

    def record(self, entry):
        try:
            self.app.write(entry, datetime.now().astimezone().strftime("%Y-%m-%d"))
        except Exception as error:
            sys.stderr.write(f"recorder: dropped a record: {error}\n")


def host_port(value):
    host, _, port = value.partition(":")
    return host, int(port)


def main():
    parser = argparse.ArgumentParser(description="Record router traffic as JSONL.")
    parser.add_argument("--listen", required=True, metavar="HOST:PORT")
    parser.add_argument("--upstream", required=True, metavar="HOST:PORT")
    parser.add_argument("--log-dir", required=True)
    parser.add_argument(
        "--request-bodies",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="store each request's messages as well as the reply",
    )
    args = parser.parse_args()

    Recorder.upstream = host_port(args.upstream)
    Recorder.full_bodies = args.request_bodies
    Recorder.app = RecordLog(Path(args.log_dir), threading.Lock())

    server = http.server.ThreadingHTTPServer(host_port(args.listen), Recorder)
    server.daemon_threads = True
    print(f"recorder: {args.listen} -> {args.upstream}, logging to {args.log_dir}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
