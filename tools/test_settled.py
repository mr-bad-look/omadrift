"""What "footprint": "settled" adds, for images of broad star images with
long spikes: measuring a star on the picture itself, and deciding which
stars can be lifted cleanly."""
import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import detect_stars as D  # noqa: E402
import image_settings as I  # noqa: E402
import star_depths as S  # noqa: E402
from test_detect_stars import Synthetic  # noqa: E402

BUILT_IN_ANGLES = (19, 44, 76, 101, 136, 163)
SETTINGS = {"spike_angles": [0, 30, 90, 150],
            "detect": {"footprint": "settled", "max_radius": 100, "max_spike": 400, "max_rough": 16,
                       "spike_floor": 1.3, "keep_still": [[900, 900]]}}


class Settled(unittest.TestCase):
    def setUp(self):
        S.configure(SETTINGS)
        D.configure(SETTINGS)

    def tearDown(self):
        for module in (S, D):
            module.configure({})
            module.SPIKE_ANGLES = BUILT_IN_ANGLES


def star(x, y, radius=40, plane="front", core=5.0, rays=(), rough=3, settled=True):
    return {"x": float(x), "y": float(y), "radius": float(radius), "plane": plane, "core": core,
            "rays": [tuple(r) for r in rays], "rough": rough, "settled": settled, "peak": 200}


def settle(stars):
    def near(x, y, reach):
        for st in stars:
            d2 = (st["x"] - x) ** 2 + (st["y"] - y) ** 2
            if d2 <= reach * reach:
                yield d2, st
    return S.settle(stars, near)


class Measuring(Settled):
    def test_the_centre_of_a_saturated_top(self):
        # A flat disc of radius 6 at (40.5, 30.5), found from any pixel of it.
        img = Synthetic(80, 60, lambda x, y: 255 if (x - 40.5) ** 2 + (y - 30.5) ** 2 <= 36 else 20)
        cx, cy, radius, top = D.plateau(img, 37, 33, reach=3)
        self.assertAlmostEqual(cx, 40.5, delta=0.3)
        self.assertAlmostEqual(cy, 30.5, delta=0.3)
        self.assertAlmostEqual(radius, 6, delta=0.5)
        self.assertEqual(top, 255)

    def test_directions_between_the_spike_lines(self):
        self.assertFalse(D.off_spikes(30, 9))
        self.assertFalse(D.off_spikes(214, 9), "30 + 180, a little off")
        self.assertTrue(D.off_spikes(60, 9))
        self.assertTrue(D.off_spikes(120, 9))

    def test_a_halo_ends_where_it_stands_clear_of_the_sky(self):
        # Sky of 50 with a halo falling off as 200 * exp(-r / 10): it stands
        # 30 above the sky at r = 10 * ln(200 / 30), about 19.
        img = Synthetic(300, 300, lambda x, y: 50 + 200 * math.exp(-math.hypot(x - 150, y - 150) / 10))
        radius, sky = D.Halo(img, 150, 150).crossing(30, 140)
        self.assertAlmostEqual(radius, 10 * math.log(200 / 30), delta=1.5)
        self.assertAlmostEqual(sky, 50, delta=2)

    def test_a_star_filling_the_reach_has_no_measured_halo(self):
        img = Synthetic(300, 300, lambda x, y: 50 + 200 * math.exp(-math.hypot(x - 150, y - 150) / 400))
        self.assertIsNone(D.Halo(img, 150, 150).crossing(30, 140))

    def test_calm_sky_and_a_cloud_rim(self):
        calm = Synthetic(300, 300, lambda x, y: 50)
        rim = Synthetic(300, 300, lambda x, y: 50 if x + y < 310 else 120)
        self.assertEqual(D.Halo(calm, 150, 150).rough(30), 0)
        self.assertGreater(D.Halo(rim, 150, 150).rough(30), 40)

    def test_a_spike_is_followed_to_its_end(self):
        # A line 3 px wide to the right of (60, 100), 30 above the sky as far as x = 260.
        img = Synthetic(400, 200, lambda x, y: 40 + (30 if abs(y - 100) <= 1 and 60 <= x <= 260 else 0))
        length = D.spike_end(img, 60, 100, 0, 20, 3200, 1.2)
        self.assertAlmostEqual(length, 200, delta=12)
        self.assertEqual(D.spike_end(img, 60, 100, 90, 20, 3200, 1.2), 0, "none downwards")


class Selecting(Settled):
    def test_a_clean_star_moves_with_a_mask_along_every_spike_line(self):
        st = star(500, 500, radius=40, rays=[(0, 90), (180, 80), (30, 100), (210, 70)])
        self.assertEqual(settle([st]), {})
        self.assertEqual(st["plane"], "front")
        rays = dict(st["rays"])
        self.assertEqual(sorted(rays), [0, 30, 90, 150, 180, 210, 270, 330])
        self.assertEqual(rays[30], 100, "as measured")
        self.assertEqual(rays[90], 1.3 * 40, "not measured: the least a spike is taken to be")

    def test_a_spike_measured_far_longer_than_the_rest_is_cut_back(self):
        st = star(500, 500, radius=40, rays=[(0, 60), (180, 60), (30, 60), (210, 380)])
        settle([st])
        self.assertEqual(dict(st["rays"])[210], 120, "twice the median")

    def test_too_large_or_unmeasured_stays(self):
        big = star(500, 500, radius=130)
        vast = star(2500, 500, radius=60, settled=False)
        long = star(4500, 500, radius=60, rays=[(0, 500)])
        self.assertEqual(settle([big, vast, long]), {"too_large": 2, "spikes_too_long": 1})
        self.assertEqual([st["plane"] for st in (big, vast, long)], [None, None, None])
        self.assertEqual(big["band"], "front", "the band it would have moved in is kept for the record")

    def test_uneven_sky_stays(self):
        st = star(500, 500, rough=30)
        self.assertEqual(settle([st]), {"uneven_sky": 1})
        self.assertEqual(st["why"], "uneven_sky")

    def test_a_listed_star_stays(self):
        st = star(905, 897)
        other = star(960, 900)
        self.assertEqual(settle([st, other]).get("listed"), 1)
        self.assertIsNone(st["plane"])

    def test_under_a_bright_stars_spike_stays(self):
        bright = star(1000, 1000, radius=90, plane=None, core=15, rays=[(0, 800), (180, 800)])
        under = star(1300, 1010, radius=40)
        beyond = star(1700, 1010, radius=40)
        aside = star(1300, 1200, radius=40)
        self.assertEqual(settle([bright, under, beyond, aside]), {"under_a_spike": 1})
        self.assertIs(under["by"], bright)
        self.assertEqual(beyond["plane"], "front", "on the faint far part of the spike")
        self.assertEqual(aside["plane"], "front")

    def test_tangled_with_a_star_that_has_a_halo_stays(self):
        a = star(500, 500, radius=40)
        neighbour = star(560, 500, radius=40, plane=None)
        self.assertEqual(settle([a, neighbour]), {"tangled": 1})
        b = star(2500, 500, radius=40)
        dot = star(2530, 500, radius=12, plane=None, core=1.5)
        self.assertEqual(settle([b, dot]), {}, "a faint star in the halo is no tangle: it rides along")

    def test_two_stars_moving_in_step_are_no_tangle(self):
        a, b = star(500, 500), star(560, 500)
        self.assertEqual(settle([a, b]), {})

    def test_a_halo_is_as_wide_as_its_core_says(self):
        # Measured small beside a brighter neighbour, but with a core of 9.
        a = star(500, 500, radius=40)
        neighbour = star(570, 500, radius=14, plane=None, core=9.0)
        self.assertEqual(settle([a, neighbour]), {"tangled": 1})
        self.assertEqual(neighbour["radius"], 54)

    def test_a_spike_through_another_star_stays(self):
        a = star(500, 500, radius=40, rays=[(0, 300), (180, 60)])
        other = star(650, 505, radius=40, plane=None)
        self.assertEqual(settle([a, other]), {"spike_over_a_star": 1})

    def test_whose_spike_passes_through(self):
        bright = star(0, 0, radius=90, rays=[(30, 1000)])
        lines = S.SpikeLines([bright])
        c, s = math.cos(math.radians(30)), math.sin(math.radians(30))
        on = star(400 * c - 10 * s, 400 * s + 10 * c)
        self.assertEqual(S.through(lines, on, 30), id(bright))
        self.assertIsNone(S.through(lines, star(900 * c, 900 * s), 30), "past the bright part")
        self.assertIsNone(S.through(lines, star(400 * c - 80 * s, 400 * s + 80 * c), 30), "80 px off the line")
        self.assertIsNone(S.through(lines, star(-400 * c, -400 * s), 30), "behind the star")

    def test_spike_masks(self):
        st = star(500, 500, radius=40, rays=[(0, 100)])
        (angle, length, width), = S.spike_rays(st)
        self.assertEqual((angle, width), (0, 10))
        self.assertAlmostEqual(length, 100 * 1.15 + 10)
        self.assertEqual(S.clear_rays(st), S.spike_rays(st))


class BuiltIn(unittest.TestCase):
    def test_the_built_in_way_is_untouched_by_what_settled_adds(self):
        self.assertEqual(S.T["footprint"], "median")
        self.assertEqual(I.DETECT["fill"], "texture")
        self.assertEqual((I.DETECT["sky_shrink"], I.DETECT["sky_window"], I.DETECT["detect_scale"]), (4, 17, 2))
        self.assertEqual(I.DETECT["match_radius"], 3.0)
        self.assertEqual((I.DETECT["check_mags"], I.DETECT["check_half"], I.DETECT["check_within"]), ([12, 16], 7, 2))
        self.assertEqual((I.DETECT["flat_core_max"], I.DETECT["flat_asym_max"], I.DETECT["flat_fall"]), (18, 0.35, 0.65))
        self.assertEqual(S.SPIKE_ANGLES, BUILT_IN_ANGLES)
        self.assertEqual(S.spike_rays({"peak": 170, "rays": [[19, 100]]}), [(19, 135.0, 10)])

    def test_settings_are_checked(self):
        for bad in ({"detect": {"keep_still": [[1, 2, 3]]}}, {"detect": {"keep_still": [5]}},
                    {"detect": {"keep_still": "all"}}, {"detect": {"check_mags": [16]}}):
            self.assertRaises(ValueError, I.check, bad)
        self.assertEqual(I.tuning({"detect": {"keep_still": [[10, 20.5]]}})["keep_still"], [[10, 20.5]])


if __name__ == "__main__":
    unittest.main()
