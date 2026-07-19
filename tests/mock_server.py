#!/usr/bin/env python3
"""测试用假 LLM 端点。故意把 SSE 切在 JSON 中间来暴露跨 chunk 拼接 bug。

路由：
  /openai            非流式 / 流式（按请求体 stream 字段）
  /anthropic         同上，anthropic 格式
  /error             返回 400 + API 风格错误体
  /slow              5 秒后才响应（测超时/异步不卡）
  /truncate          流式发一半就断开（测中途失败保留已显示内容）
最后一次收到的请求体写到 /tmp/gloss_last_request.json，供 params 透传验证。
"""
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPLY = "这是一段用来验证跨 chunk 拼接的中文译文" * 12  # ~450 字符


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        req = json.loads(body)
        with open("/tmp/gloss_last_request.json", "w") as f:
            json.dump({"path": self.path, "headers": dict(self.headers), "body": req}, f)

        path = self.path
        if path == "/error":
            return self.send_json(400, {"error": {"type": "invalid_request_error",
                                                  "message": "temperature: unsupported parameter for this model"}})
        if path == "/slow":
            time.sleep(5)
            return self.send_json(200, {"choices": [{"message": {"content": "慢"}}]})

        if path == "/stall":
            # 先正常吐几片，然后挂住不动：测"空闲超时"而不是"总时长超时"
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for ch in "先出几个字再挂住":
                ev = json.dumps({"choices": [{"delta": {"content": ch}}]}, ensure_ascii=False)
                self.wfile.write(f"data: {ev}\n\n".encode())
                self.wfile.flush()
                time.sleep(0.05)
            time.sleep(30)
            return

        stream = req.get("stream", False)
        anthro = path.startswith("/anthropic")
        if not stream:
            if anthro:
                return self.send_json(200, {"stop_reason": "end_turn", "content": [
                    {"type": "thinking", "thinking": "不该被当成译文"},
                    {"type": "text", "text": "你好"}]})
            return self.send_json(200, {"choices": [{"message": {"content": "你好"}}]})

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        truncate = path == "/truncate"

        def raw(s):
            self.wfile.write(s.encode() if isinstance(s, str) else s)
            self.wfile.flush()

        if not anthro:
            raw('data: {"choices":[{"delta":{"role":"assistant"}}]}\n\n')  # 首片只有 role
        pending = ""
        chars = list(REPLY)
        for i, ch in enumerate(chars):
            if truncate and i > 20:
                raw(pending)  # 先把攒着的发出去，再断开——要测的是"已显示的内容保留"
                return  # 不发终止标记，连接直接断
            if anthro:
                ev = json.dumps({"type": "content_block_delta", "index": 0,
                                 "delta": {"type": "text_delta", "text": ch}}, ensure_ascii=False)
                pending += "event: content_block_delta\n" + f"data: {ev}\n\n"
            else:
                ev = json.dumps({"choices": [{"delta": {"content": ch}}]}, ensure_ascii=False)
                pending += f"data: {ev}\n\n"
            # 攒够一批后从**中间**切开发送：切点常落在 JSON 内部甚至 UTF-8 多字节序列里
            if len(pending) > 300:
                # 按**字节**切，切点可能落在 UTF-8 多字节序列中间——真实网络就是这样
                b = pending.encode()
                cut = len(b) // 2
                raw(b[:cut])
                time.sleep(0.02)
                raw(b[cut:])
                pending = ""
        if pending:
            raw(pending)
        if anthro:
            raw('event: message_stop\ndata: {"type":"message_stop"}\n\n')
        else:
            raw("data: [DONE]\n\n")

    def send_json(self, code, obj):
        b = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8777
    # 必须多线程：/slow 与 /stall 会长时间阻塞，单线程 server 会让后续用例排队,
    # 表现为"插件超时"，其实是测试夹具自己堵住了
    ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
