"""Check template wiring without selecting an app, running Shortcuts or going online."""
import json
import plistlib
import unittest

from build_notification_shortcut import CATALOG, build


class NotificationShortcutTests(unittest.TestCase):
    def test_one_blank_source_question_linked_to_the_notification_trigger(self):
        workflow = build()
        trigger, = workflow["WFWorkflowTriggers"]
        question, = workflow["WFWorkflowImportQuestions"]
        self.assertEqual(trigger["WFTriggerIdentifier"], "WFNotificationTrigger")
        self.assertNotIn("SelectedApps", trigger["WFTriggerSerializedParameters"])
        self.assertEqual(question["TriggerUUID"], trigger["WFTriggerUUID"])
        self.assertEqual(question["Category"], "Trigger")
        self.assertEqual(question["ParameterKey"], "SelectedApps")
        self.assertNotIn("DefaultValue", question)
        self.assertEqual(plistlib.loads(plistlib.dumps(workflow)), workflow)

    def test_fields_follow_any_notification_and_save_full_text_once(self):
        workflow = build()
        actions = workflow["WFWorkflowActions"]
        _, text, match, branch, save, end = [a["WFWorkflowActionParameters"] for a in actions]
        fields = text["WFTextActionText"]["Value"]["attachmentsByRange"]
        self.assertEqual([v["Aggrandizements"][0]["PropertyName"] for v in fields.values()],
                         ["Title", "Subtitle", "Body"])
        for field in fields.values():
            self.assertEqual(field["Type"], "TriggerOutput")
            self.assertEqual(field["TriggerIdentifier"], "WFNotificationTrigger")
            self.assertNotIn("TriggerUUID", field)
        self.assertEqual(match["WFMatchTextPattern"], "取件|包裹|快件|取货|提货|自提|开柜|驿站")
        self.assertEqual(branch["WFInput"]["Variable"]["Value"]["OutputUUID"], match["UUID"])
        self.assertEqual(branch["WFCondition"], 100)
        self.assertEqual(branch["GroupingIdentifier"], end["GroupingIdentifier"])
        self.assertEqual(save["AppIntentDescriptor"]["AppIntentIdentifier"], "SavePickupMessageIntent")
        for action in (match, save):
            self.assertEqual(action["text"]["Value"]["attachmentsByRange"]["{0, 1}"]["OutputUUID"],
                             text["UUID"])

    def test_archived_preset_can_still_be_rebuilt(self):
        app = json.loads(CATALOG.read_text())[0]
        legacy = build(app)
        self.assertFalse(legacy["WFWorkflowImportQuestions"])
        self.assertEqual(legacy["WFWorkflowTriggers"][0]["WFTriggerSerializedParameters"]
                         ["SelectedApps"]["BundleIdentifier"], app["bundleID"])


if __name__ == "__main__":
    unittest.main()
