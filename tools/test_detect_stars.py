import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import detect_stars as D  # noqa: E402


class Synthetic(D.Plane):
    """A small image drawn from a function, in place of a raw file."""

    def __init__(self, w, h, f):
        self.w, self.h = w, h
        self.d = bytes(max(0, min(255, int(round(f(x, y))))) for y in range(h) for x in range(w))


def gaussian(cx, cy, peak, sigma):
    return lambda x, y: peak * math.exp(-((x - cx) ** 2 + (y - cy) ** 2) / (2 * sigma ** 2))


class Judge(unittest.TestCase):
    def verdict(self, f, x=40, y=40):
        img = Synthetic(80, 80, f)
        return D.judge(img, x, y, img.at(x, y))[0]

    def test_point_source_is_a_star(self):
        self.assertTrue(self.verdict(gaussian(40, 40, 120, 1.0)))

    def test_faint_but_sharp_star(self):
        self.assertTrue(self.verdict(gaussian(40, 40, 40, 0.9)))

    def test_star_beside_a_neighbour(self):
        a, b = gaussian(40, 40, 120, 1.0), gaussian(44, 40, 150, 1.0)
        self.assertTrue(self.verdict(lambda x, y: a(x, y) + b(x, y)))

    def test_saturated_star_with_flat_top(self):
        # Clipped at 165: a saturated core over a bright sky, as in this image.
        g = gaussian(40, 40, 900, 2.5)
        self.assertTrue(self.verdict(lambda x, y: min(165, g(x, y))))

    def test_filament_is_not_a_star(self):
        # A bright ridge along a diagonal, with a slight bump so it has a peak.
        ridge = lambda x, y: 90 * math.exp(-((x - y) ** 2) / 8) * (1 + 0.1 * math.exp(-((x - 40) ** 2 + (y - 40) ** 2) / 50))
        self.assertFalse(self.verdict(ridge))

    def test_soft_nebula_knot_is_not_a_star(self):
        self.assertFalse(self.verdict(gaussian(40, 40, 60, 6.0)))

    def test_broad_knot_flat_on_top_is_not_saturated_star(self):
        # Nearly flat for several pixels, but it fades slowly: not a clipped star.
        self.assertFalse(self.verdict(gaussian(40, 40, 120, 10.0)))

    def test_too_faint(self):
        self.assertFalse(self.verdict(gaussian(40, 40, 12, 1.0)))


class Footprint(unittest.TestCase):
    def test_kept_short_of_a_comparable_neighbour(self):
        a, b = gaussian(40, 40, 120, 1.2), gaussian(46, 40, 110, 1.2)
        img = Synthetic(80, 80, lambda x, y: a(x, y) + b(x, y))
        star, info = D.judge(img, 40, 40, img.at(40, 40))
        alone, _ = D.footprint(img, 40, 40, img.at(40, 40), info, [])
        near, _ = D.footprint(img, 40, 40, img.at(40, 40), info, [(36, 110)])
        self.assertLessEqual(near, 0.6 * 6 + 1e-9)
        self.assertLess(near, alone)


if __name__ == "__main__":
    unittest.main()
