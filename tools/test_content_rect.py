import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import content_rect as C  # noqa: E402


def grid(rows):
    """A mask from strings: '#' is content, '.' is empty."""
    return [ch == "#" for row in rows for ch in row], len(rows[0]), len(rows)


class Credit(unittest.TestCase):
    def test_element_and_list_forms(self):
        xmp = """<photoshop:Credit>Image: NASA, STScI;
            Processing: A. Person &amp; B. Other</photoshop:Credit>
            <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Gum 31</rdf:li></rdf:Alt></dc:title>"""
        self.assertEqual(C.credit_from_xmp(xmp), {
            "title": "Gum 31", "credit": "Image: NASA, STScI; Processing: A. Person & B. Other"})

    def test_attribute_form(self):
        self.assertEqual(C.credit_from_xmp('<rdf:Description photoshop:Credit="ESO/J. Doe"/>'), {"credit": "ESO/J. Doe"})

    def test_none_and_overlong(self):
        self.assertEqual(C.credit_from_xmp("no metadata here"), {})
        self.assertEqual(len(C.credit_from_xmp("<photoshop:Credit>" + "x" * 900 + "</photoshop:Credit>")["credit"]), 400)


class LargestRectangle(unittest.TestCase):
    def test_all_content(self):
        mask, w, h = grid(["####", "####", "####"])
        self.assertEqual(C.largest_rectangle(mask, w, h), (0, 0, 4, 3))

    def test_jagged_edges(self):
        # Notches on the left and bottom right, like a mosaic's footprint.
        mask, w, h = grid([
            "..######",
            "########",
            "########",
            "######..",
        ])
        self.assertEqual(C.largest_rectangle(mask, w, h), (2, 0, 6, 3))   # 18 cells beats the full-width 16

    def test_tall_beats_wide(self):
        mask, w, h = grid([
            "#..##",
            "#..##",
            "#####",
            "#..##",
            "#..##",
        ])
        self.assertEqual(C.largest_rectangle(mask, w, h), (3, 0, 2, 5))

    def test_empty(self):
        mask, w, h = grid(["...", "..."])
        self.assertEqual(C.largest_rectangle(mask, w, h), (0, 0, 0, 0))


class Parsing(unittest.TestCase):
    DZI = '''<?xml version="1.0" encoding="UTF-8"?>
<Image xmlns="http://schemas.microsoft.com/deepzoom/2008" Format="jpg" Overlap="0" TileSize="512">
  <Size Height="28406" Width="45680" />
</Image>'''

    def test_dzi(self):
        self.assertEqual(C.parse_dzi(self.DZI), {"width": 45680, "height": 28406, "tile": 512, "format": "jpg"})

    def test_overlap_refused(self):
        with self.assertRaises(ValueError):
            C.parse_dzi(self.DZI.replace('Overlap="0"', 'Overlap="1"'))

    def test_ppm_with_comment(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "x.ppm")
            with open(path, "wb") as f:
                f.write(b"P6\n#vips2ppm - test\n2 1\n255\n" + bytes([0, 0, 0, 40, 9, 200]))
            w, h, px = C.read_ppm(path)
            self.assertEqual((w, h), (2, 1))
            self.assertEqual(C.content_mask(px, w, h), [False, True])


if __name__ == "__main__":
    unittest.main()
