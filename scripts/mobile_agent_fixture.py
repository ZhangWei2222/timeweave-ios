"""Loopback model and simulator-only shopping receipt. No real credentials or ledgers."""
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
        if "电量" in question:
            return "device_status", {}
        if "iPhone duo" in question:
            return "load_skill", {"name": "shopping-research"}
        if question.startswith("帮我比价"):
            return "search_products", {"query": question.removeprefix("帮我比价").strip()}
        if "最近七天" in question:
            return "time_summary", {"days": 7}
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
            rows = json.loads(result["output"])
            assert [row.get("price") for row in rows] == [None, "21.9", None]
            assert [row["source"] for row in rows] == ["淘宝", "京东", "拼多多"]
            return "只有一家有效报价，不能判断哪家更便宜。"
        assert result["status"] == "declined"
        return "没有查询价格。"
    if result["name"] == "time_summary":
        assert result["status"] == "succeeded" and "没有已完成的记录" in result["output"]
        return "测试账本没有已完成的记录。"
    raise ValueError("unexpected receipt")


class ScriptedModel(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        tools = {tool["function"]["name"] for tool in request["tools"]}
        assert "get_time_analysis_snapshot" not in tools
        assert "web_lookup" not in tools
        messages = request["messages"]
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
            threading.Thread(target=model.serve_forever, daemon=True).start()
            env = {k: v for k, v in os.environ.items() if not k.startswith("SELFWEAVE_")}
            env.update(SELFWEAVE_MODEL_BASE_URL=f"http://127.0.0.1:{model.server_port}",
                       SELFWEAVE_MODEL_API_KEY="local-fixture", SELFWEAVE_MODEL_NAME="scripted")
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
                        "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG TIMEWEAVE_AGENT_INTEGRATION",
                        "CODE_SIGN_IDENTITY=-", "test"
                    ], cwd=root, check=True)
                finally:
                    server.terminate()
                    model.shutdown()


if __name__ == "__main__":
    main()
