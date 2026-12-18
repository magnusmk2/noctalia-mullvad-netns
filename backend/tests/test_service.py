import os
import sys
import unittest

sys.dont_write_bytecode = True  # keep __pycache__ out of the source tree

HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.dirname(HERE)


def lines(path):
    with open(path) as fh:
        return fh.read().splitlines()


class ServiceUnitTests(unittest.TestCase):
    """m4: the boot unit starts on either file; the rest is the v1 unit."""

    def test_only_the_condition_differs_from_v1(self):
        v1 = lines(os.path.join(HERE, "fixtures", "mullvad-netns.v1.service"))
        new = lines(os.path.join(BACKEND, "mullvad-netns.service"))
        self.assertEqual([l for l in v1 if not l.startswith("ConditionPathExists")],
                         [l for l in new if not l.startswith("ConditionPathExists")])
        self.assertEqual([l for l in v1 if l.startswith("ConditionPathExists")],
                         ["ConditionPathExists=/etc/wireguard/mullvad.conf"])

    def test_triggering_conditions(self):
        conds = [l for l in lines(os.path.join(BACKEND, "mullvad-netns.service"))
                 if l.startswith("ConditionPathExists")]
        self.assertEqual(sorted(conds), [
            "ConditionPathExists=|/etc/wireguard/mullvad-device.conf",
            "ConditionPathExists=|/etc/wireguard/mullvad.conf"])


if __name__ == "__main__":
    unittest.main()
