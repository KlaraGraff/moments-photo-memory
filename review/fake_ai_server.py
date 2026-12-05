#!/usr/bin/env python3
"""Review run only: a fake OpenAI-compatible service on 127.0.0.1.

The model name in each request picks the answer, so a UI test can walk the
app through every kind of failure by typing a model name in Settings:

  ok        200, a valid answer (nothing to add)
  e401      401, wrong key (OpenAI's body)
  e402      402, balance used up (DeepSeek's documented status)
  e403      403, country or region not supported (OpenAI)
  e404      404, no such model (OpenAI)
  e429q     429, quota used up (OpenAI: error.type insufficient_quota)
  e429r     429, rate limited, with Retry-After
  e500      500, server error
  e502html  502, an HTML page from a gateway
  e503      503, overloaded
  badjson   200, prose instead of the JSON the app asked for
  slow      takes the request and answers only after 130 seconds

Statuses and error codes follow the providers' public error pages
(platform docs "Error codes"); the message texts are typical examples.
Every request is logged (time, path, model, which kind of request) to the
file given as the second argument. Nothing real is sent or stored.
"""
import hashlib
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
LOG = sys.argv[2] if len(sys.argv) > 2 else "/tmp/fake-ai.log"


def error(message, type_, code):
    return {"error": {"message": message, "type": type_, "param": None, "code": code}}


OK_CONTENT = json.dumps({"placeName": "", "placeDescription": "", "memory": "", "memoryScope": "photo"})

CASES = {
    "ok": (200, {"id": "chatcmpl-review", "object": "chat.completion", "choices": [
        {"index": 0, "message": {"role": "assistant", "content": OK_CONTENT}, "finish_reason": "stop"}]}, {}),
    "e401": (401, error("Incorrect API key provided: sk-revie************0000. You can find your API key at https://platform.openai.com/account/api-keys.",
                        "invalid_request_error", "invalid_api_key"), {}),
    "e402": (402, error("Insufficient Balance", "unknown_error", "invalid_request_error"), {}),
    "e403": (403, error("Country, region, or territory not supported", "request_forbidden", "unsupported_country_region_territory"), {}),
    "e404": (404, error("The model `e404` does not exist or you do not have access to it.", "invalid_request_error", "model_not_found"), {}),
    "e429q": (429, error("You exceeded your current quota, please check your plan and billing details. For more information on this error, read the docs: https://platform.openai.com/docs/guides/error-codes/api-errors.",
                         "insufficient_quota", "insufficient_quota"), {}),
    "e429r": (429, error("Rate limit reached for e429r in organization org-review on requests per min (RPM): Limit 3, Used 3, Requested 1. Please try again in 20s.",
                         "requests", "rate_limit_exceeded"), {"Retry-After": "20"}),
    "e500": (500, error("The server had an error while processing your request. Sorry about that!", "server_error", None), {}),
    "e502html": (502, "<html>\r\n<head><title>502 Bad Gateway</title></head>\r\n<body>\r\n<center><h1>502 Bad Gateway</h1></center>\r\n<hr><center>nginx</center>\r\n</body>\r\n</html>\r\n", {}),
    "e503": (503, error("The server is overloaded or not ready yet.", "server_error", "server_is_overloaded"), {"Retry-After": "5"}),
    "badjson": (200, {"id": "chatcmpl-review", "object": "chat.completion", "choices": [
        {"index": 0, "message": {"role": "assistant", "content": "Sure! The cafe sounds lovely."}, "finish_reason": "stop"}]}, {}),
}


def log(line):
    with open(LOG, "a", encoding="utf-8") as handle:
        handle.write(time.strftime("%H:%M:%S ") + line + "\n")


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = {}
        model = str(body.get("model", ""))
        messages = body.get("messages") or []
        system = ""
        if messages and isinstance(messages[0], dict):
            system = str(messages[0].get("content", ""))
        kind = "memory" if "placeName" in system or "memory" in system.lower() else "other"
        if "chapter" in system.lower() or "trip" in system.lower() and "kind" in system.lower():
            kind = "chapter-judge"
        user = ""
        if messages and isinstance(messages[-1], dict):
            user = str(messages[-1].get("content", ""))
        words = hashlib.sha1(user.encode("utf-8")).hexdigest()[:8]
        if model == "slow":
            log(f"POST {self.path} model=slow kind={kind} words={words}/{len(user)} -> waiting 130 s")
            time.sleep(130)
            model = "ok"
        status, payload, headers = CASES.get(model, CASES["e404"])
        log(f"POST {self.path} model={model} kind={kind} words={words}/{len(user)} auth={'yes' if self.headers.get('Authorization') else 'no'} -> {status} system[:70]={system[:70]!r}")
        data = payload.encode() if isinstance(payload, str) else json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html" if isinstance(payload, str) else "application/json")
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers.items():
            self.send_header(name, value)
        self.end_headers()
        try:
            self.wfile.write(data)
        except OSError as problem:
            log(f"  could not answer: {problem}")

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    log(f"listening on 127.0.0.1:{PORT}")
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
