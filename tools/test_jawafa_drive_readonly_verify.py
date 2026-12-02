import hashlib
import unittest

from tools.jawafa_drive_readonly_verify import verify_inventory


DATA = b"example\n"
HASH = hashlib.sha256(DATA).hexdigest()


def verify(expected, manifest, drive, read_file=lambda _: DATA):
    inv = [{"schema_name": "dbo", "table_name": name} for name in expected]
    hashes = [{"file": f"dbo.{name}.csv", "sha256": HASH} for name in manifest]
    files = [{"name": f"dbo.{name}.csv", "id": str(i)} for i, name in enumerate(drive)]
    return verify_inventory(inv, hashes, files, read_file)


class DriveInventoryTest(unittest.TestCase):
    def test_exact_names_and_hashes_are_verified(self):
        self.assertTrue(verify(["A", "B"], ["B", "A"], ["A", "B"])["verified"])

    def test_equal_counts_and_valid_hash_can_still_omit_expected_table(self):
        result = verify(["Expected"], ["Different"], ["Different"])
        self.assertFalse(result["verified"])
        self.assertEqual(result["missing_from_drive"], ["dbo.Expected.csv"])
        self.assertEqual(result["extra_in_manifest"], ["dbo.Different.csv"])
        self.assertEqual(result["extra_in_drive"], ["dbo.Different.csv"])

    def test_duplicates_in_each_source_are_not_silently_collapsed(self):
        for source, args in {
            "inventory": (["A", "A"], ["A"], ["A"]),
            "manifest": (["A"], ["A", "A"], ["A"]),
            "drive": (["A"], ["A"], ["A", "A"]),
        }.items():
            with self.subTest(source=source):
                result = verify(*args)
                self.assertFalse(result["verified"])
                self.assertEqual(result["duplicate_files"][source], ["dbo.A.csv"])

    def test_hash_mismatch_fails(self):
        result = verify(["A"], ["A"], ["A"], lambda _: b"different")
        self.assertFalse(result["verified"])
        self.assertEqual(result["sha256_failures"][0]["error"], "sha256_mismatch")

    def test_empty_inventory_does_not_count_as_verified(self):
        self.assertFalse(verify([], [], [])["verified"])


if __name__ == "__main__":
    unittest.main()
