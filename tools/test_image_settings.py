import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import detect_stars as D  # noqa: E402
import image_settings as I  # noqa: E402
import star_depths as S  # noqa: E402

GUM31_ANGLES = (19, 44, 76, 101, 136, 163)


class Files(unittest.TestCase):
    def test_every_file_in_the_repository_is_sound(self):
        # index.json is the catalogue the picker reads, not an image's settings.
        names = [f[:-5] for f in os.listdir(I.FOLDER) if f.endswith(".json") and f != "index.json"]
        self.assertIn("gum31", names)
        for name in names:
            self.assertIsInstance(I.load(name), dict, name)

    def test_gum31_is_the_built_in_values(self):
        s = I.load("gum31")
        self.assertEqual(tuple(s["spike_angles"]), GUM31_ANGLES)
        self.assertEqual(s["distance_ly"], 7500)
        self.assertEqual(I.tuning(s), I.DETECT)
        self.assertEqual(I.tuning({}), I.DETECT)

    def test_a_name_without_a_file_is_empty(self):
        self.assertEqual(I.load("no-such-image"), {})
        self.assertEqual(I.load(None), {})
        self.assertIsNone(I.path_for("../gum31"))
        self.assertIsNone(I.path_for(".hidden"))

    def test_a_named_file_must_exist_and_be_sound(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertRaises(OSError, I.load, os.path.join(d, "missing.json"))
            for bad in ({"spike_angles": [200]}, {"spike_angles": []}, {"distance_ly": 0}, {"distance_ly": "far"},
                        {"titel": "x"}, {"detect": {"no_such_value": 1}}, {"detect": []}, {"credit": 5}, []):
                path = os.path.join(d, "bad.json")
                with open(path, "w") as f:
                    json.dump(bad, f)
                self.assertRaises(ValueError, I.load, path)
            path = os.path.join(d, "good.json")
            with open(path, "w") as f:
                json.dump({"title": "T", "distance_ly": 7600, "spike_angles": [0, 30.5, 90]}, f)
            self.assertEqual(I.load(path)["spike_angles"], [0, 30.5, 90])

    def test_name_from_a_conventional_file_name(self):
        self.assertEqual(I.name_from("/somewhere/cosmic-cliffs-gaia.csv", "-gaia.csv"), "cosmic-cliffs")
        self.assertIsNone(I.name_from("/somewhere/stars.csv", "-gaia.csv"))
        self.assertEqual(I.name_from("/work/gum31/gum31", ""), "gum31")

    def test_lookup_for_the_shell(self):
        s = {"spike_angles": [0, 30.5], "distance_ly": 7600.0}
        self.assertEqual(I.shown(I.lookup(s, "spike_angles")), "0 30.5")
        self.assertEqual(I.shown(I.lookup(s, "distance_ly")), "7600")
        self.assertIsNone(I.lookup(s, "title"))
        for key, value in I.DETECT.items():
            self.assertEqual(I.lookup({}, "detect." + key), value)


class Configure(unittest.TestCase):
    def tearDown(self):
        S.configure({"spike_angles": list(GUM31_ANGLES)})
        D.configure({"spike_angles": list(GUM31_ANGLES)})

    def test_built_in_is_gum31(self):
        self.assertEqual(S.SPIKE_ANGLES, GUM31_ANGLES)
        self.assertEqual(D.SPIKE_ANGLES, GUM31_ANGLES)

    def test_no_settings_and_gum31s_change_nothing(self):
        for settings in ({}, I.load("gum31")):
            S.configure(settings)
            D.configure(settings)
            self.assertEqual(S.SPIKE_ANGLES, GUM31_ANGLES)
            self.assertEqual(D.SPIKE_ANGLES, GUM31_ANGLES)

    def test_an_images_own_spike_lines(self):
        S.configure({"spike_angles": [0, 60, 120]})
        D.configure({"spike_angles": [0, 60, 120]})
        self.assertEqual(S.SPIKE_ANGLES, (0, 60, 120))
        self.assertEqual(D.SPIKE_ANGLES, (0, 60, 120))
        # A spike along one of them, through a star 300 px down the line.
        bright = {"x": 0.0, "y": 0.0, "rays": [[60, 800], [240, 800]]}
        lines = S.SpikeLines([bright])
        import math
        x, y = 300 * math.cos(math.radians(60)), 300 * math.sin(math.radians(60))
        self.assertEqual(lines.crossed({"x": x, "y": y, "rays": []}), {60})


class SettingsArgument(unittest.TestCase):
    def test_flag_is_taken_out_of_the_arguments(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "other.json")
            with open(path, "w") as f:
                json.dump({"distance_ly": 1000}, f)
            argv = ["star_depths.py", "check", "a.csv", "--settings", path, "a.dzi"]
            self.assertEqual(S.settings_from(argv, "gum31"), {"distance_ly": 1000})
            self.assertEqual(argv, ["star_depths.py", "check", "a.csv", "a.dzi"])

    def test_by_name_without_the_flag(self):
        self.assertEqual(S.settings_from(["x"], "gum31")["distance_ly"], 7500)
        self.assertEqual(S.settings_from(["x"], "no-such-image"), {})
        self.assertEqual(S.settings_from(["x"], None), {})


if __name__ == "__main__":
    unittest.main()
