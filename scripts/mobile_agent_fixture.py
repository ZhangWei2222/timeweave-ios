"""Loopback model and simulator-only page and price receipts. No real credentials or ledgers."""
import argparse
import http.server
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading


def plan(messages):
    last = messages[-1]
    if last["role"] == "user":
        question = last["content"]
        if question == "接着说":
            assert any(m["role"] == "assistant" and "倒计时" in m["content"] for m in messages)
            return "刚才的倒计时已取消。"
        if "电量" in question:
            return "device_status", {}
        if "iPhone duo" in question:
            return "load_skill", {"name": "shopping-research"}
        if question.startswith("帮我比价"):
            return "search_products", {"query": question.removeprefix("帮我比价").strip()}
        if "最近七天" in question:
            return "time_summary", {"days": 7}
        if "步行" in question:
            return "inspect_page", {"query": "核对路线页的预计步行时间"}
        raise ValueError("unexpected question")
    assert last["role"] == "tool"
    result = json.loads(last["content"])
    if result["name"] == "shopping-research":
        assert "同款" in result["content"]
        return "search_products", {"query": "iPhone duo"}
    if result["name"] == "device_status":
        assert result["status"] == "succeeded" and "电量" in result["output"]
        return "timer", {"title": "倒计时", "durationSeconds": 300}
    if result["name"] == "timer":
        assert result["status"] == "declined"
        return "已读取手机状态，未启动倒计时。"
    if result["name"] == "search_products":
        if result["status"] == "succeeded":
            assert result["outcome"] == "partial"
            rows = json.loads(result["output"])
            assert [row.get("price") for row in rows] == [None, "21.9", None]
            assert "样本原文" not in result["output"] and "base64" not in result["output"]
            assert [row["source"] for row in rows] == ["淘宝", "京东", "拼多多"]
            return "只有一家有效报价，不能判断哪家更便宜。"
        assert result["status"] == "declined"
        return "没有查询价格。"
    if result["name"] == "inspect_page":
        reviewed = json.loads(result["output"])
        assert result["outcome"] == "completed" and reviewed["goal_confirmed"]
        assert reviewed["summary"] == "预计步行 15 分钟"
        assert not ({"lines", "jpeg", "image_base64"} & reviewed.keys())
        return "页面显示预计步行 15 分钟。"
    if result["name"] == "time_summary":
        assert result["status"] == "succeeded" and "没有已完成的记录" in result["output"]
        return "测试账本没有已完成的记录。"
    raise ValueError("unexpected receipt")


class ScriptedModel(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if request.get("response_format") == {"type": "json_object"}:
            self.server.shopping_calls += 1
            assert request["model"] == "qwen3.8-flash"
            assert self.headers["Authorization"] == "Bearer local-fixture"
            assert not request.get("tools") and len(request["messages"]) == 2
            parts = request["messages"][1]["content"]
            assert [part["text"] for part in parts[1::2]] == ["淘宝", "京东", "拼多多"]
            assert len(parts) == 7 and all(x["image_url"]["url"].startswith("data:image/jpeg;base64,/9j/") for x in parts[2::2])
            offers = [dict(source=source, status=state, price=price, title="天然水", spec="550ml × 24瓶",
                           terms="", evidence="样本原文 ¥" + price)
                      for source, state, price in [("淘宝", "unknown", ""), ("京东", "match", "21.9"), ("拼多多", "missing", "")]]
            return self.reply({"role": "assistant", "content": json.dumps({"offers": offers}, ensure_ascii=False)})
        if request["model"] == "visual-fixture":
            self.server.visual_calls += 1
            assert self.headers["Authorization"] == "Bearer local-visual"
            assert set(request) == {"model", "max_tokens", "messages"}
            system, task = request["messages"]
            assert system["role"] == "system" and task["role"] == "user"
            goal, image = task["content"]
            assert goal["text"] == "核对路线页的预计步行时间"
            assert image["image_url"]["url"].startswith("data:image/jpeg;base64,/9j/")
            page = {"schema_version": 1, "state": "ready", "summary": "预计步行 15 分钟",
                    "lines": [{"text": "预计用时 15 分钟", "x": 0.40, "y": 0.34, "width": 0.49, "height": 0.28}]}
            return self.reply({"role": "assistant", "content": json.dumps(page, ensure_ascii=False)})
        tools = {tool["function"]["name"] for tool in request["tools"]}
        assert "get_time_analysis_snapshot" not in tools
        assert "web_lookup" not in tools
        messages = request["messages"]
        # The first conversation includes a device round-trip. Changing the
        # picker while it waits must not reroute the continuation.
        first_chat = any(m["role"] == "user" and "电量" in m["content"] for m in messages)
        expected = "qwen4-max" if first_chat else "qwen3.7-plus"
        if messages[-1]["content"] == "接着说":
            expected = "qwen3.8-flash"
        if any(m["role"] == "user" and "550ml" in m["content"] for m in messages):
            expected = "qwen3.8-flash"
        assert request["model"] == expected, (request["model"], expected)
        step = plan(messages)
        response = {"role": "assistant"}
        if isinstance(step, tuple):
            name, arguments = step
            assert name in tools
            response["tool_calls"] = [
                {"id": f"call-{len(messages)}", "type": "function",
                 "function": {"name": name, "arguments": json.dumps(arguments, ensure_ascii=False)}}
            ]
        else:
            response["content"] = step
        self.reply(response)

    def reply(self, response):
        body = json.dumps({"choices": [{"message": response}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("agent", type=Path, help="selfweave-agent checkout")
    parser.add_argument("simulator", help="isolated, disposable iOS simulator UDID")
    parser.add_argument("--result", type=Path, required=True, help="new .xcresult bundle")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="tw-agent-") as temp:
        binary = Path(temp) / "server"
        subprocess.run(["go", "build", "-o", binary, "./cmd/selfweave-server"], cwd=args.agent, check=True)
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), ScriptedModel) as model:
            model.visual_calls = 0
            model.shopping_calls = 0
            threading.Thread(target=model.serve_forever, daemon=True).start()
            env = {k: v for k, v in os.environ.items() if not k.startswith("SELFWEAVE_")}
            env.update(SELFWEAVE_MODEL_BASE_URL=f"http://127.0.0.1:{model.server_port}",
                       SELFWEAVE_SERVER_ACCESS_TOKEN="simulator-fixture-0000000000000000",
                       SELFWEAVE_VISION_BASE_URL=f"http://127.0.0.1:{model.server_port}",
                       SELFWEAVE_VISION_API_KEY="local-visual", SELFWEAVE_VISION_MODEL="visual-fixture",
                       SELFWEAVE_MODEL_API_KEY="local-fixture", SELFWEAVE_MODEL_NAME="qwen-plus")
            with subprocess.Popen([binary, "--listen", "127.0.0.1:18791"], cwd=temp, env=env,
                                  stderr=subprocess.PIPE, text=True) as server:
                try:
                    started = server.stderr.readline()
                    if "listening on http://127.0.0.1:18791" not in started:
                        raise RuntimeError(started)
                    subprocess.run([
                        "xcodebuild", "-project", "TimeWeave.xcodeproj", "-scheme", "TimeWeaveLocalAnalysis",
                        "-destination", f"platform=iOS Simulator,id={args.simulator}",
                        "-derivedDataPath", str(Path(temp) / "derived"),
                        "-resultBundlePath", str(args.result.resolve()),
                        "-parallel-testing-enabled", "NO",
                        "-only-testing:TimeWeaveLocalAnalysisTests/LocalAnalysisUITests/testMobileAgentRoundTrip",
                        "-only-testing:TimeWeaveLocalAnalysisTests/LocalAnalysisUITests/testPriceCommandOffersLocalSearchBeforeFirstShortcutRun",
                        "-only-testing:TimeWeaveLocalAnalysisTests/LocalAnalysisUITests/testAssistantCompareAndPermissions",
                        "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG TIMEWEAVE_AGENT_INTEGRATION",
                        "CODE_SIGN_IDENTITY=-", "test"
                    ], cwd=root, check=True)
                    assert model.shopping_calls == 1, "one reviewed three-screen upload required"
                    assert model.visual_calls == 1, "expected only the explicitly approved upload"
                finally:
                    server.terminate()
                    model.shutdown()


if __name__ == "__main__":
    main()
