#!/usr/bin/env python3
"""Drives the real server over standard input and output, for live tests.

As a program: live.py <binary> <tool> '<json>' [<tool> '<json>' ...]
Pictures are saved as shot-<n>.png in the folder $SHOTS, or not at all.
"""
import base64, json, os, subprocess, sys, time


class Mcp:
    def __init__(self, binary, env=None):
        self.process = subprocess.Popen(
            [binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env={**os.environ, **(env or {})})
        self.id = 0
        self.shots = 0
        self.request("initialize", {
            "protocolVersion": "2025-06-18", "capabilities": {},
            "clientInfo": {"name": "live-test", "version": "1"}})
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def send(self, message):
        self.process.stdin.write(json.dumps(message).encode() + b"\n")
        self.process.stdin.flush()

    def request(self, method, params):
        self.id += 1
        self.send({"jsonrpc": "2.0", "id": self.id, "method": method, "params": params})
        while True:
            line = self.process.stdout.readline()
            if not line:
                raise RuntimeError("the server ended")
            message = json.loads(line)
            if message.get("id") == self.id:
                if "error" in message:
                    raise RuntimeError(message["error"])
                return message["result"]

    def call(self, tool, **arguments):
        """Returns (ok, text); the picture of a screenshot is in self.picture."""
        result = self.request("tools/call", {"name": tool, "arguments": arguments})
        texts = []
        for block in result["content"]:
            if block["type"] == "text":
                texts.append(block["text"])
            elif block["type"] == "image":
                self.picture = base64.b64decode(block["data"])
                folder = os.environ.get("SHOTS")
                if folder:
                    self.shots += 1
                    ending = block["mimeType"].split("/")[1]
                    with open(f"{folder}/shot-{self.shots}.{ending}", "wb") as file:
                        file.write(self.picture)
        return not result.get("isError", False), "\n".join(texts)

    def close(self):
        self.process.stdin.close()
        return self.process.wait(timeout=10)


if __name__ == "__main__":
    mcp = Mcp(sys.argv[1])
    for tool, arguments in zip(sys.argv[2::2], sys.argv[3::2]):
        if tool == "sleep":
            time.sleep(float(arguments))
            continue
        start = time.monotonic()
        ok, text = mcp.call(tool, **json.loads(arguments))
        print(f"{tool}: {'ok' if ok else 'ERROR'} {(time.monotonic() - start) * 1000:.0f} ms {text}", flush=True)
    print("exit", mcp.close())
