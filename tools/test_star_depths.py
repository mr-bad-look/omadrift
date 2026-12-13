import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import star_depths as S  # noqa: E402

NEBULA = 2300.0


def row(dist, lo, hi):
    return {"dist_pc": str(dist), "dist_lo": str(lo), "dist_hi": str(hi)}


class Rate(unittest.TestCase):
    def test_perspective(self):
        self.assertEqual(S.rate(NEBULA, NEBULA), 0)
        self.assertAlmostEqual(S.rate(NEBULA / 2, NEBULA), 1)       # half as far: twice as fast
        self.assertAlmostEqual(S.rate(NEBULA * 2, NEBULA), -0.5)    # twice as far: lags by half
        self.assertIsNone(S.rate(0, NEBULA))

    def test_takes_the_end_nearer_the_nebula(self):
        # 1000 pc, sure to within 900-1150: moves as if at 1150.
        self.assertAlmostEqual(S.confident_rate(row(1000, 900, 1150), NEBULA), NEBULA / 1150 - 1)
        # Behind, 4000 (3500-4600): as if at 3500.
        self.assertAlmostEqual(S.confident_rate(row(4000, 3500, 4600), NEBULA), NEBULA / 3500 - 1)

    def test_range_spanning_the_nebula_stays(self):
        self.assertEqual(S.confident_rate(row(2000, 1500, 2600), NEBULA), 0.0)

    def test_nearest_are_capped(self):
        self.assertEqual(S.confident_rate(row(50, 48, 52), NEBULA), S.MAX_RATE)

    def test_range_from_parallax_precision(self):
        r = {"dist_pc": "1000", "dist_lo": "", "dist_hi": "", "parallax_over_error": "10"}
        self.assertAlmostEqual(S.confident_rate(r, NEBULA), NEBULA / (1000 / 0.9) - 1)


class Anchor(unittest.TestCase):
    def avm(self, value, note=None):
        text = "<avm:Distance><rdf:Seq><rdf:li>%s</rdf:li></rdf:Seq></avm:Distance>" % value
        return text + ("<avm:Distance.Notes>%s</avm:Distance.Notes>" % note if note is not None else "")

    def test_light_years_as_the_standard_has_them(self):
        self.assertAlmostEqual(S.anchor_from(self.avm(7500, "distance in light-years")), 7500 / 3.26156)
        self.assertAlmostEqual(S.anchor_from(self.avm(7500)), 7500 / 3.26156)

    def test_a_note_that_only_sounds_like_a_unit(self):
        # "only", "roughly" and "supply" hold "ly"; none of them names a unit.
        self.assertAlmostEqual(S.anchor_from(self.avm(7500, "roughly; the only estimate")), 7500 / 3.26156)

    def test_parsecs_where_the_note_says_so(self):
        self.assertAlmostEqual(S.anchor_from(self.avm(2300, "distance in pc")), 2300)
        self.assertAlmostEqual(S.anchor_from(self.avm(2300, "2300 parsecs")), 2300)

    def test_no_distance_is_an_error(self):
        self.assertRaises(ValueError, S.anchor_from, "<x/>")
        self.assertRaises(ValueError, S.anchor_from, self.avm(0))


    def test_settings_give_the_distance_where_the_image_has_none(self):
        # No image is read when the settings say how far: 7,600 light-years.
        self.assertAlmostEqual(S.anchor_pc("/no/such/image.tif", {"distance_ly": 7600}), 7600 / 3.26156)

    def test_gum31s_settings_give_what_its_image_does(self):
        # Exactly, not nearly: the bands' rates are worked out from it.
        self.assertEqual(S.anchor_pc("/no/such/image.tif", {"distance_ly": 7500}), S.anchor_from(self.avm(7500)))


class Avm(unittest.TestCase):
    ELEMENTS = """<rdf:Description>
      <avm:Spatial.ReferenceValue><rdf:Seq><rdf:li>159.2126</rdf:li><rdf:li>-58.6200</rdf:li></rdf:Seq></avm:Spatial.ReferenceValue>
      <avm:Spatial.ReferenceDimension><rdf:Seq><rdf:li>14575.0</rdf:li><rdf:li>8441.0</rdf:li></rdf:Seq></avm:Spatial.ReferenceDimension>
      <avm:Spatial.ReferencePixel><rdf:Seq><rdf:li>7299.61</rdf:li><rdf:li>4191.47</rdf:li></rdf:Seq></avm:Spatial.ReferencePixel>
      <avm:Spatial.Scale><rdf:Seq><rdf:li>-8.33367e-06</rdf:li><rdf:li>8.33367e-06</rdf:li></rdf:Seq></avm:Spatial.Scale>
      %s
    </rdf:Description>"""
    AS_ELEMENTS = ("<avm:Spatial.Rotation>-102.98</avm:Spatial.Rotation>"
                   "<avm:Spatial.CoordsystemProjection>TAN</avm:Spatial.CoordsystemProjection>")

    def test_single_values_written_as_attributes(self):
        text = ('<rdf:Description avm:Spatial.Equinox="J2000"\n   avm:Spatial.Rotation="-102.98"\n'
                '   avm:Spatial.CoordsystemProjection="TAN"\n   avm:Spatial.Quality="Full">' + self.ELEMENTS % "")
        tags = S.avm_from(text)
        self.assertEqual(tags["Rotation"], ["-102.98"])
        self.assertEqual(tags["CoordsystemProjection"], ["TAN"])
        self.assertEqual(tags["ReferenceValue"], ["159.2126", "-58.6200"])
        self.assertEqual(tags, S.avm_from(self.ELEMENTS % self.AS_ELEMENTS))

    def test_the_element_is_read_before_an_attribute(self):
        text = '<rdf:Description avm:Spatial.Rotation="5">' + self.ELEMENTS % self.AS_ELEMENTS
        self.assertEqual(S.avm_from(text)["Rotation"], ["-102.98"])

    def test_a_list_in_one_attribute(self):
        tags = S.avm_from("<rdf:Description avm:Spatial.Scale='-8.3e-06, 8.3e-06' avm:Spatial.ReferencePixel=\"10;20\"/>")
        self.assertEqual(tags["Scale"], ["-8.3e-06", "8.3e-06"])
        self.assertEqual(tags["ReferencePixel"], ["10", "20"])

    def test_sky_mapping_from_attribute_form(self):
        text = '<rdf:Description avm:Spatial.Rotation="-102.98" avm:Spatial.CoordsystemProjection="TAN">' + self.ELEMENTS % ""
        wcs = S.Wcs(S.avm_from(text))
        # The reference pixel (1-based, from the bottom-left) is the reference position.
        ra, dec = wcs.to_sky(7299.61 - 1, 8441 - 4191.47)
        self.assertAlmostEqual(ra, 159.2126, places=6)
        self.assertAlmostEqual(dec, -58.6200, places=6)
        x, y = wcs.to_pixel(*wcs.to_sky(1234.5, 6789.25))
        self.assertAlmostEqual(x, 1234.5, places=4)
        self.assertAlmostEqual(y, 6789.25, places=4)

    def test_nothing_there(self):
        self.assertEqual(S.avm_from("<x/>"), {})


class Separation(unittest.TestCase):
    def test_across_ra_zero(self):
        self.assertAlmostEqual(S.separation(359.9, 0, 0.1, 0), 0.2, places=6)

    def test_shrinks_with_declination(self):
        self.assertAlmostEqual(S.separation(10, 60, 11, 60), 0.5, places=3)
        self.assertAlmostEqual(S.separation(10, -59, 10, -60), 1.0, places=6)


class Claim(unittest.TestCase):
    def star(self):
        return {"plane": None, "g": 99.0}

    def test_the_brightest_decides(self):
        st = self.star()
        S.claim(st, 15.0, 0.3)
        S.claim(st, 12.0, 1.5)
        S.claim(st, 17.0, 0.08)
        self.assertEqual((st["g"], st["rate"], st["plane"]), (12.0, 1.5, S.band(1.5)))

    def test_an_unsure_brighter_star_keeps_it_still(self):
        # Either order: the bright one has no rate to give, the faint one must not set it.
        for order in ([(18.0, 0.5), (11.0, None)], [(11.0, 0.0), (18.0, 0.5)]):
            st = self.star()
            for g, s in order:
                S.claim(st, g, s)
            self.assertIsNone(st["plane"])
            self.assertEqual(st["g"], 11.0)

    def test_a_fainter_unsure_star_changes_nothing(self):
        st = self.star()
        S.claim(st, 12.0, 0.5)
        S.claim(st, 16.0, None)
        self.assertEqual(st["plane"], S.band(0.5))


class Band(unittest.TestCase):
    def test_slow_stars_stay(self):
        self.assertIsNone(S.band(0.0))
        self.assertIsNone(S.band(0.049))
        self.assertIsNone(S.band(-0.049))
        self.assertIsNone(S.band(None))

    def test_every_moving_rate_has_a_band(self):
        r = -0.99
        while r <= S.MAX_RATE:
            if abs(r) >= S.MIN_RATE:
                self.assertIsNotNone(S.band(r), r)
            r += 0.01
        self.assertEqual(S.band(S.MAX_RATE), "nearest")

    def test_bands_in_drawing_order(self):
        # Farther first, so nearer stars are drawn over them.
        lows = [lo for _, _, lo, _ in S.PLANES]
        self.assertEqual(lows, sorted(lows))
        self.assertEqual([label for _, label, _, _ in S.PLANES], list(range(1, len(S.PLANES) + 1)))


class Spikes(unittest.TestCase):
    def test_masks_reach_past_the_measured_spike(self):
        rays = S.spike_rays({"peak": 170, "rays": [[19, 100], [199, 40]]})
        self.assertEqual(rays, [(19, 135.0, 10), (199, 60.0, 10)])
        self.assertEqual(S.spike_rays({"peak": 80, "rays": [[44, 20]]})[0][2], 8)
        self.assertEqual(S.spike_rays({"peak": 80, "rays": []}), [])

    def test_star_under_a_spike(self):
        # A spike pointing right (angle 0), 100 long and 10 wide.
        self.assertTrue(S.on_ray(60, 3, 0, 100, 10, 2))
        self.assertTrue(S.on_ray(103, 0, 0, 100, 10, 4), "just past the tip, by its radius")
        self.assertFalse(S.on_ray(60, 12, 0, 100, 10, 2), "beside it")
        self.assertFalse(S.on_ray(-60, 0, 0, 100, 10, 2), "behind the star")
        self.assertTrue(S.on_ray(0, 60, 90, 100, 10, 2), "y is down: 90 degrees points down")


    def test_base_cleared_along_measured_spikes_only(self):
        rays = S.clear_rays({"peak": 170, "rays": [[19, 100], [199, 40], [44, 30]]})
        self.assertEqual({a: length for a, length, _ in rays}, {19: 1.6 * 100 + 20, 199: 1.6 * 40 + 20, 44: 1.6 * 30 + 20})
        self.assertEqual(S.clear_rays({"peak": 50, "rays": []}), [])

    def test_a_spike_far_longer_than_the_rest_is_dropped(self):
        # It ran along another star's spike: not this star's to take.
        rays = dict(S.own_rays({"rays": [[19, 30], [199, 28], [44, 400], [224, 26]]}))
        self.assertNotIn(44, rays)
        self.assertEqual(rays[19], 30)

    def test_spike_along_another_stars_spike_is_left(self):
        # A bright star at the origin with a 1000 px spike along the 19
        # degree line; a moving star 500 px along it, with its own spikes on
        # that line and on the 76 degree line.
        import math
        u = (math.cos(math.radians(19)), math.sin(math.radians(19)))
        n = (-u[1], u[0])
        def at(along, across):
            return along * u[0] + across * n[0], along * u[1] + across * n[1]
        bright = {"x": 0.0, "y": 0.0, "rays": [[19, 1000], [199, 1000]]}
        x, y = at(500, 2)
        mover = {"x": x, "y": y, "rays": [[19, 30], [199, 30], [76, 30], [256, 30]]}
        x, y = at(500, 40)
        aside = {"x": x, "y": y, "rays": [[19, 30], [199, 30]]}
        lines = S.SpikeLines([bright, mover, aside])
        mover["crossed"] = lines.crossed(mover)
        self.assertEqual(mover["crossed"], {19})
        self.assertEqual(lines.crossed(aside), set(), "40 px off the line")
        self.assertEqual(sorted(a for a, _ in S.own_rays(mover)), [76, 256])
        x, y = at(1200, 0)
        self.assertEqual(lines.crossed({"x": x, "y": y, "rays": []}), set(), "past the spike's end")

    def test_clear_only_label_is_no_band(self):
        self.assertNotIn(S.CLEAR_ONLY, [label for _, label, _, _ in S.PLANES])


class Bands(unittest.TestCase):
    def test_each_strip_gets_the_shapes_reaching_into_it(self):
        import tempfile
        shapes = [(10, 20, "<a/>"), (2040, 2060, "<b/>"), (3000, 3010, "<c/>")]
        with tempfile.TemporaryDirectory() as d:
            n = S.write_bands(shapes, 100, 4000, os.path.join(d, "p"))
            self.assertEqual(n, 2)
            first, second = (open(os.path.join(d, f"p-{k:02d}.svg")).read() for k in range(2))
        self.assertIn("<a/>", first)
        self.assertIn("<b/>", first)      # straddles the edge: in both
        self.assertIn("<b/>", second)
        self.assertNotIn("<c/>", first)
        self.assertIn("<c/>", second)
        self.assertIn('height="1952" viewBox="0 2048 100 1952"', second)

    def test_strips_cover_the_image(self):
        self.assertEqual(S.band_ranges(28406)[-1], (26624, 1782))
        self.assertEqual(sum(h for _, h in S.band_ranges(28406)), 28406)


class Dust(unittest.TestCase):
    def test_even_field_is_clear(self):
        self.assertEqual(set(S.dust_map([5] * 400, 20, 20)), {1.0})

    def test_starless_patch_is_dusty(self):
        counts = [8] * 900
        for y in range(10, 20):
            for x in range(10, 20):
                counts[y * 30 + x] = 0
        through = S.dust_map(counts, 30, 30)
        self.assertLess(through[15 * 30 + 15], 0.2)
        self.assertEqual(through[2 * 30 + 2], 1.0)

    def test_empty_border_counts_as_clear(self):
        self.assertEqual(set(S.dust_map([0] * 100, 10, 10)), {1.0})


if __name__ == "__main__":
    unittest.main()
