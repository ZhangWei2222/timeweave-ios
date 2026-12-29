#!/usr/bin/env python3
"""Build 时序比价.shortcut on macOS. Requires Python 3.9+ and Shortcuts."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
from uuid import uuid4

NAME = "时序比价"
BUNDLE = "com.zhangwei2222.timeweave"
INTENT = "CompareShoppingScreensIntent"
TICKET_INTENT = "ShoppingTicketIntent"
INSPECT_INTENT = "InspectShoppingPageIntent"
ACTIONS = "is.workflow.actions."
STORES = (
    ("taobao", "淘宝", "com.taobao.taobao4iphone", "taobao://s.taobao.com?q="),
    ("jd", "京东", "com.360buy.jdmobile", "openapp.jdmobile://virtual?params="),
    ("pdd", "拼多多", "com.xunmeng.pinduoduo",
     "pinduoduo://yangkeduo.com/search_result.html?search_key="),
)


def uid():
    return str(uuid4()).upper()


def attachment(variable):
    return {"WFSerializationType": "WFTextTokenAttachment", "Value": variable}


def text(prefix="", variable=None):
    value = {"string": prefix}
    if variable is not None:
        # Shortcuts indexes text attachments by UTF-16 NSRange.
        offset = len(prefix.encode("utf-16-le")) // 2
        value.update(string=prefix + "\ufffc", attachmentsByRange={"{%d, 1}" % offset: variable})
    return {"WFSerializationType": "WFTextTokenString", "Value": value}


def jd_parameters(query):
    # Shortcuts serializes a Dictionary to JSON when coerced to text. Never
    # interpolate a user-controlled string into a JSON literal.
    values = {"des": text("productList"), "keyWord": text(variable=query),
              "from": text("search"), "category": text("jump")}
    items = [{"WFItemType": 0, "WFKey": text(k), "WFValue": v} for k, v in values.items()]
    return {"WFSerializationType": "WFDictionaryFieldValue",
            "Value": {"WFDictionaryFieldValueItems": items}}


def workflow(team, *, retry_missing=False):
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("请提供 10 位开发团队标识。")
    actions = []

    def add(action, output=None, **params):
        if output:
            params["UUID"] = uid()
        actions.append({"WFWorkflowActionIdentifier": ACTIONS + action,
                        "WFWorkflowActionParameters": params})
        if output:
            return {"Type": "ActionOutput", "OutputName": output, "OutputUUID": params["UUID"]}

    def branch(ref, condition, **params):
        group = uid()
        add("conditional", GroupingIdentifier=group, WFControlFlowMode=0, WFCondition=condition,
            WFInput={"Type": "Variable", "Variable": attachment(ref)}, **params)
        return group

    def stop(message):
        add("alert", WFAlertActionTitle=NAME, WFAlertActionMessage=message,
            WFAlertActionCancelButtonShown=False)
        add("exit")

    def encode(ref, label):
        encoded = add("urlencode", "URL Encoded Text", WFEncodeMode="Encode",
                      WFInput=text(variable=ref))
        # URL encoders may preserve punctuation valid in a URL but ambiguous
        # in a parameter. Do not re-encode existing percent escapes.
        for char in ":,/@;+$":
            encoded = add("text.replace", "Updated Text", WFInput=text(variable=encoded),
                          WFReplaceTextFind=char, WFReplaceTextReplace=f"%{ord(char):02X}",
                          WFReplaceTextRegularExpression=False)
        # Compare plain text, not a Match Text collection coerced by If.
        # Use a positive condition so a missing value never passes the guard.
        marker = add("text.replace", "Updated Text", WFInput=text(variable=encoded),
                     WFReplaceTextFind=r"\A(?:[A-Za-z0-9._~!'()*-]|%[0-9A-Fa-f]{2})+\z",
                     WFReplaceTextReplace="VALID", WFReplaceTextRegularExpression=True)
        group = branch(marker, 4, WFConditionalActionString="VALID")
        add("conditional", GroupingIdentifier=group, WFControlFlowMode=1)
        stop(text(f"{label}编码检查未通过，已停止。请核对本机编码结果：\n", encoded))
        add("conditional", GroupingIdentifier=group, WFControlFlowMode=2)
        return encoded

    supplied = {"Type": "ExtensionInput"}
    source = branch(supplied, 100)  # has any value
    add("gettext", "Text", WFTextActionText=text(variable=supplied))
    add("conditional", GroupingIdentifier=source, WFControlFlowMode=1)
    add("ask", "Provided Input", WFInputType="Text", WFAllowsMultilineText=False,
        WFAskActionPrompt="想比较哪件商品？请输入商品名、型号和规格。")
    raw = add("conditional", "If Result", GroupingIdentifier=source, WFControlFlowMode=2)
    query = add("text.replace", "Updated Text", WFInput=text(variable=raw),
                WFReplaceTextFind=r"^\s+|\s+$", WFReplaceTextReplace="",
                WFReplaceTextRegularExpression=True)
    ticket = uid()
    actions.append({
        "WFWorkflowActionIdentifier": BUNDLE + "." + TICKET_INTENT,
        "WFWorkflowActionParameters": {
            "UUID": ticket,
            "AppIntentDescriptor": {"BundleIdentifier": BUNDLE, "Name": "时序",
                                    "TeamIdentifier": team, "AppIntentIdentifier": TICKET_INTENT},
            "query": text(variable=query),
        },
    })
    keyword = encode(query, "商品名")
    jd = add("dictionary", "Dictionary", WFItems=jd_parameters(query))
    params = encode(add("detect.text", "Text", WFInput=attachment(jd)), "京东搜索参数")

    def capture(name, bundle, delay):
        add("delay", WFDelayTime=delay)
        app = add("getcurrentapp", "Current App", WFVisibleAppScope="Current")
        app["Aggrandizements"] = [
            {"Type": "WFPropertyVariableAggrandizement", "PropertyName": "Bundle Identifier"}
        ]
        # Only the positive branch may capture. A missing app, an empty
        # identifier or a switch to another app must stop the shortcut.
        group = branch(app, 4, WFConditionalActionString=bundle)
        add("takescreenshot", "Screenshot")
        add("conditional", GroupingIdentifier=group, WFControlFlowMode=1)
        stop(f"当前前台应用不是{name}，已停止比价。请确认已安装{name}，运行中请勿切换应用。")
        return add("conditional", "If Result", GroupingIdentifier=group, WFControlFlowMode=2)

    photos = {}
    for key, name, bundle, prefix in STORES:
        add("openurl", WFInput=text(prefix, params if key == "jd" else keyword),
            **{"Show-WFInput": True})
        image = capture(name, bundle, 5)
        if retry_missing:
            # A background App Intent decides locally. Only a positive retry
            # may take a second screenshot, with a fresh foreground check.
            probe = uid()
            actions.append({
                "WFWorkflowActionIdentifier": BUNDLE + "." + INSPECT_INTENT,
                "WFWorkflowActionParameters": {
                    "UUID": probe,
                    "AppIntentDescriptor": {"BundleIdentifier": BUNDLE, "Name": "时序",
                                            "TeamIdentifier": team, "AppIntentIdentifier": INSPECT_INTENT},
                    "query": text(variable=query), "source": text(name), "image": attachment(image),
                },
            })
            retry = branch({"Type": "ActionOutput", "OutputName": "Result", "OutputUUID": probe},
                           4, WFConditionalActionString="retry")
            capture(name, bundle, 3)
            add("conditional", GroupingIdentifier=retry, WFControlFlowMode=1)
            add("getvariable", WFVariable=attachment(image))
            image = add("conditional", "If Result", GroupingIdentifier=retry, WFControlFlowMode=2)
        photos[key] = attachment(image)

    actions.append({
        "WFWorkflowActionIdentifier": BUNDLE + "." + INTENT,
        "WFWorkflowActionParameters": {
            "AppIntentDescriptor": {"BundleIdentifier": BUNDLE, "Name": "时序",
                                    "TeamIdentifier": team, "AppIntentIdentifier": INTENT},
            "query": text(variable=query),
            "ticket": text(variable={"Type": "ActionOutput", "OutputName": "Result", "OutputUUID": ticket}),
            **photos,
        },
    })
    return {
        "WFWorkflowName": NAME,
        "WFWorkflowMinimumClientVersionString": "900", "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowClientVersion": "4018.0.4",
        "WFWorkflowIcon": {"WFWorkflowIconStartColor": 2071128575, "WFWorkflowIconGlyphNumber": 59726},
        "WFWorkflowTypes": [], "WFQuickActionSurfaces": [], "WFWorkflowImportQuestions": [],
        "WFWorkflowHasShortcutInputVariables": True,
        "WFWorkflowInputContentItemClasses": ["WFStringContentItem"],
        "WFWorkflowOutputContentItemClasses": [], "WFWorkflowHasOutputFallback": False,
        "WFWorkflowActions": actions,
    }


def sign(team, output, *, retry_missing=False):
    output = output.expanduser().absolute()
    if output.suffix != ".shortcut":
        raise ValueError("输出文件需要使用 .shortcut 后缀。")
    root = Path(__file__).resolve().parents[1]
    if output.resolve().is_relative_to(root):
        raise ValueError("请指定仓库以外的输出位置，避免提交个人签名文件。")
    data = plistlib.dumps(workflow(team, retry_missing=retry_missing), fmt=plistlib.FMT_BINARY, sort_keys=False)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as directory:
        source = Path(directory) / (NAME + ".shortcut")
        source.write_bytes(data)
        signed = Path(directory) / "signed.shortcut"
        subprocess.run(["/usr/bin/shortcuts", "sign", "--mode", "anyone",
                        "--input", str(source), "--output", str(signed)], check=True)
        signed.replace(output)


def main():
    parser = argparse.ArgumentParser(description="生成并签名 iPhone 快捷指令「时序比价」。")
    parser.add_argument("--team", required=True, help="时序的 Apple 开发团队标识")
    parser.add_argument("--output", required=True, type=Path, help="仓库外的时序比价.shortcut 路径")
    parser.add_argument("--retry-missing", action="store_true",
                        help="仅对未识别的平台延迟 3 秒再截屏一次，需时序构建 10 或更高版本")
    args = parser.parse_args()
    try:
        sign(args.team, args.output, retry_missing=args.retry_missing)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
    print(args.output)


if __name__ == "__main__":
    main()
