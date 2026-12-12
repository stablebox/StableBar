from argparse import Namespace
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from toggle import toggle


DISPLAY = "11111111-2222-3333-4444-555555555555"
OTHER = "AAAAAAA1-2222-3333-4444-555555555555"
SETTINGS = f"""return {{
    monitorGapOverrides = {{
        {{
            monitorDisplayUUID = "{DISPLAY}",
            outerGapBottom = 6.0,
            outerGapTop = 0.0,
        }},
        {{
            monitorDisplayUUID = "{OTHER}",
            outerGapTop = 12.0,
        }},
    }},
}}
"""


class ToggleTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.settings = Path(directory.name) / "settings.luau"
        self.settings.write_text(SETTINGS)
        self.args = Namespace(display=DISPLAY, pinned_gap=27, stablebar="StableBar", config=None)
        self.displays = [DISPLAY, OTHER]

    def query(self, command):
        self.assertEqual(command[-1], "--query")
        return json.dumps({"configuration": {"bar": {"revealOnHover": {"displays": self.displays}}}})

    def save(self, command, **kwargs):
        self.assertEqual(command[-1], "--persist")
        self.displays = json.loads(command[-2])[0]["properties"]["revealOnHover"]["displays"]

    def test_pin_and_unpin_only_the_selected_display(self):
        with patch("toggle.subprocess.check_output", self.query), patch("toggle.subprocess.run", self.save):
            toggle(self.args, self.settings)
            self.assertEqual(self.displays, [OTHER])
            self.assertEqual(self.settings.read_text(), SETTINGS.replace("outerGapTop = 0.0", "outerGapTop = 27.0"))
            toggle(self.args, self.settings)
            self.assertCountEqual(self.displays, [DISPLAY, OTHER])
            self.assertEqual(self.settings.read_text(), SETTINGS)

    def test_roll_back_bar_when_omniwm_settings_changed(self):
        concurrent_edit = SETTINGS + "-- concurrent edit\n"

        def save_and_edit(command, **kwargs):
            self.save(command, **kwargs)
            self.settings.write_text(concurrent_edit)

        with patch("toggle.subprocess.check_output", self.query), patch("toggle.subprocess.run", save_and_edit):
            with self.assertRaisesRegex(ValueError, "settings changed"):
                toggle(self.args, self.settings)
        self.assertEqual(self.displays, [DISPLAY, OTHER])
        self.assertEqual(self.settings.read_text(), concurrent_edit)


if __name__ == "__main__":
    unittest.main()
