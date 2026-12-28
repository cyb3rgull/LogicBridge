import unittest

from air2hlsl import Types


class LayoutTests(unittest.TestCase):
    def test_quoted_matrix(self):
        types = Types('''%"metal::matrix<float, 3>" = type { [3 x <3 x float>] }
%outer.1 = type { i8, %"metal::matrix<float, 3>", float }''')
        self.assertEqual(types.field_offset('%outer.1', 1), (16, '%"metal::matrix<float, 3>"'))
        self.assertEqual(types.field_offset('%outer.1', 2), (64, 'float'))
        self.assertEqual(types.layout('%outer.1'), (80, 16))


if __name__ == '__main__':
    unittest.main()
