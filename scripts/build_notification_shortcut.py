"""Build an iOS 27 template for shortcuts sign. Use 通用版 for user-selected apps."""
import argparse
import json
import plistlib
import re
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "docs/shortcuts/jd-prototype/ShoppingApps.json"
BASE = ROOT / "docs/shortcuts/ios27-sms/sms-keywords.plist"
FIRST_APP = "先选一个常用的 App 收取件码。添加后可在这条快捷指令的“自动化”中随时增减通知来源。"


def action(identifier, **parameters):
    return {"WFWorkflowActionIdentifier": "is.workflow.actions." + identifier,
            "WFWorkflowActionParameters": parameters}


def build(app=None):
    source = app["bundleID"] if app else "user-selected"

    def identifier(role):
        key = f"com.zhouwei.shouxia/{source}/{role}"
        return str(uuid.uuid5(uuid.NAMESPACE_URL, key)).upper()

    workflow = plistlib.loads(BASE.read_bytes())
    words = [item["WFTriggerSerializedParameters"]["WFMessageConditions"]["Value"]
             ["WFActionParameterFilterTemplates"][0]["Values"]["Text"]
             for item in workflow["WFWorkflowTriggers"]]
    workflow["WFWorkflowName"] = f"收下{app['name']}通知收码" if app else "收下通知收码"
    workflow.pop("WFWorkflowHasShortcutInputVariables", None)
    workflow["WFWorkflowTriggers"] = [{
        "WFTriggerIdentifier": "WFNotificationTrigger",
        "WFTriggerUUID": identifier("notification"),
        "WFTriggerSerializedParameters": {
            "Conditions": {"WFSerializationType": "WFContentPredicateTableTemplate",
                           "Value": {"WFActionParameterFilterPrefix": 1,
                                     "WFContentPredicateBoundedDate": False,
                                     "WFActionParameterFilterTemplates": []}},
        },
    }]
    if app:
        params = workflow["WFWorkflowTriggers"][0]["WFTriggerSerializedParameters"]
        params["SelectedApps"] = {"Name": app["name"], "BundleIdentifier": app["bundleID"],
                                  "TeamIdentifier": app["teamID"]}
    else:
        # Ask once during import. Additional sources are native notification triggers
        # sharing the same trigger type and the same set of actions.
        workflow["WFWorkflowHasShortcutInputVariables"] = True
        workflow["WFWorkflowImportQuestions"] = [{
            "Category": "Trigger", "ParameterKey": "SelectedApps",
            "Text": FIRST_APP, "TriggerUUID": identifier("notification"),
        }]
    fields = ("Title", "Subtitle", "Body")
    notification = {
        "WFSerializationType": "WFTextTokenString",
        "Value": {
            "string": "\n".join("\ufffc" for _ in fields),
            "attachmentsByRange": {
                "{%d, 1}" % (index * 2): {
                    "Type": "TriggerOutput", "TriggerIdentifier": "WFNotificationTrigger",
                    "Aggrandizements": [{"Type": "WFPropertyVariableAggrandizement",
                                         "PropertyName": field}],
                } for index, field in enumerate(fields)
            },
        },
    }
    # Keep the existing intent parameter connected to full text, not the matched word.
    original, save = workflow["WFWorkflowActions"]
    text_id = original["WFWorkflowActionParameters"]["UUID"]
    pattern = "|".join(re.escape(word) for word in words)
    matches = {"WFSerializationType": "WFTextTokenAttachment",
               "Value": {"Type": "ActionOutput", "OutputUUID": identifier("match"),
                         "OutputName": "匹配项"}}
    workflow["WFWorkflowActions"] = [
        action("gettext", UUID=text_id, WFTextActionText=notification),
        action("text.match", UUID=identifier("match"), WFMatchTextPattern=pattern,
               text=save["WFWorkflowActionParameters"]["text"]),
        action("conditional", GroupingIdentifier=identifier("group"), WFControlFlowMode=0,
               WFCondition=100, WFInput={"Type": "Variable", "Variable": matches}),
        save,
        action("conditional", GroupingIdentifier=identifier("group"),
               WFControlFlowMode=2, UUID=identifier("end")),
    ]
    if not app:
        workflow["WFWorkflowActions"].insert(0, action(
            "comment", UUID=identifier("setup"),
            WFCommentActionText="添加来源时，在本快捷指令的“自动化”中再添加一条“通知”，选择另一个 App 并启用。"
            "不再需要时移除对应的触发器，保留下方操作。建议先用 3～5 个常用 App，按需增减。"
            "命中关键词时，收下会在本机识别通知的标题、副标题和正文。"
        ))
    return workflow


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", help="通用版 or an existing preset name")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    app = None
    if args.name != "通用版":
        app = next((a for a in json.loads(CATALOG.read_text()) if a["name"] == args.name), None)
        if app is None:
            parser.error("unknown preset")
    with args.output.open("xb") as output:
        plistlib.dump(build(app), output, fmt=plistlib.FMT_BINARY)
