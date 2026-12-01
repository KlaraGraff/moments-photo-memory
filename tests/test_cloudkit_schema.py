import importlib.util
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("cloudkit_schema", ROOT / "scripts" / "cloudkit_schema.py")
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class CloudKitSchemaTests(unittest.TestCase):
    def test_the_deployed_schema_matches_the_sync_layer(self):
        """A failure means SyncSchema.swift changed: regenerate the schema and
        deploy it to Production before shipping (see the script)."""
        self.assertEqual(MODULE.main(), 0)

    def test_every_field_kind_has_a_cloudkit_type(self):
        swift = MODULE.SWIFT.read_text()
        kinds = set(MODULE.re.findall(r'SyncFieldSpec\("\w+", \.(\w+)', swift))
        self.assertTrue(kinds)
        self.assertLessEqual(kinds, set(MODULE.KINDS))


if __name__ == "__main__":
    unittest.main()
