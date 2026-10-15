import importlib.util
import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / 'scripts/package-platform-config.py'
spec = importlib.util.spec_from_file_location('platform_config', SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class PublicConfigurationTests(unittest.TestCase):
    def config(self, url='https://account.example.test', environment='production'):
        return {'FigmanServiceURL': url, 'FigmanServiceEnvironment': environment}

    def test_secure_production_and_explicit_loopback_test(self):
        self.assertEqual(module.validate(self.config())['FigmanServiceEnvironment'], 'production')
        for host in ('127.0.0.1', 'localhost'):
            expected = 'http://' + host + ':4319'
            self.assertEqual(module.validate(self.config(expected + '/', 'test'))['FigmanServiceURL'], expected)

    def test_rejects_secret_unknown_missing_or_nonstring_fields(self):
        cases = [dict(self.config(), client_secret='synthetic-secret'), dict(self.config(), token='synthetic'), {'FigmanServiceURL': 'https://safe.test'}, self.config(environment=True), self.config(environment='staging')]
        for value in cases:
            with self.subTest(value=list(value)), self.assertRaises(ValueError):
                module.validate(value)

    def test_rejects_insecure_ambiguous_and_credential_urls(self):
        for url in ('http://public.example.test', 'https://user:pass@safe.test', 'https://@safe.test', 'https://safe.test/path', 'https://safe.test//', 'https://safe.test?', 'https://safe.test#', 'https://safe.test?token=x', 'https://safe.test#secret', 'https://safe.test:444', 'http://127.0.0.1:0', 'https://safe%2etest', 'https://safe.test/../', 'https://safe.test\\evil', 'https://safe.test\n', 'http://127.0.0.2:4319', 'http://evil.localhost:4319'):
            with self.subTest(url=url), self.assertRaises(ValueError):
                module.validate(self.config(url, 'test'))
        with self.assertRaises(ValueError):
            module.validate(self.config('http://127.0.0.1:4319', 'production'))

    def test_atomic_packaging_preserves_unrelated_metadata_and_rejection_does_not_echo_secret(self):
        with tempfile.TemporaryDirectory() as temp:
            folder=Path(temp);source=folder/'public.json';destination=folder/'Info.plist'
            destination.write_bytes(plistlib.dumps({'CFBundleIdentifier':'local.figman.fixture'}))
            source.write_text(json.dumps(self.config('http://127.0.0.1:4319','test')))
            result=subprocess.run([sys.executable,str(SCRIPT),str(source),str(destination)],capture_output=True,text=True)
            self.assertEqual(result.returncode,0)
            original=destination.read_bytes();saved=plistlib.loads(original)
            self.assertEqual(saved['CFBundleIdentifier'],'local.figman.fixture')
            self.assertEqual(saved['FigmanServiceEnvironment'],'test')
            source.write_text(json.dumps(dict(self.config(),secret='NEVER-ECHO-SYNTHETIC')))
            rejected=subprocess.run([sys.executable,str(SCRIPT),str(source),str(destination)],capture_output=True,text=True)
            self.assertNotEqual(rejected.returncode,0)
            self.assertNotIn('NEVER-ECHO-SYNTHETIC',rejected.stdout+rejected.stderr)
            self.assertEqual(destination.read_bytes(),original)


if __name__ == '__main__':
    unittest.main()
