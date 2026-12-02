import copy, json, pathlib, sys, unittest
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import check_registry as cr

ROOT = pathlib.Path(__file__).resolve().parents[2]
GOOD = {"entries": [{"name": "m", "task": "t", "version": "1", "license": "MIT", "input": "IMAGE 1x1",
                     "sha256": "a" * 64, "url": "https://github.com/x/y/releases/download/models-v0.1.0/m.aar"}]}


class RegistryTests(unittest.TestCase):
    def test_real_registry_is_well_formed(self):
        self.assertEqual(cr.check_entries(json.load(open(ROOT / "models/registry.json"))), [])

    def test_detects_bad_entries(self):
        r = copy.deepcopy(GOOD)
        r["entries"][0].update(sha256="XYZ", url="http://x/REPLACE", license="")
        r["entries"].append(dict(r["entries"][0]))
        msgs = " | ".join(cr.check_entries(r))
        for needle in ("sha256", "https", "licence" if False else "license", "duplicate"):
            self.assertIn(needle, msgs)

    def test_release_digest_comparison(self):
        ok = cr.check_release(GOOD, {"m.aar": "a" * 64}, "models-v0.1.0")
        self.assertEqual(ok, [])
        self.assertIn("!= published", cr.check_release(GOOD, {"m.aar": "b" * 64}, "models-v0.1.0")[0])
        self.assertIn("not found", cr.check_release(GOOD, {}, "models-v0.1.0")[0])
        self.assertEqual(cr.check_release(GOOD, {}, "models-v9"), [], "other releases are not this check's business")

    def test_published_digests_strips_prefix(self):
        class R:
            def __enter__(s): return s
            def __exit__(s, *a): pass
            def read(s, n=-1): return json.dumps({"assets": [{"name": "m.aar", "digest": "sha256:" + "c" * 64}]}).encode()
        self.assertEqual(cr.published_digests("t", opener=lambda req, timeout: R()), {"m.aar": "c" * 64})


if __name__ == "__main__":
    unittest.main()
