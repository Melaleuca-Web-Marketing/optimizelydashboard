import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('installer', Path(__file__).resolve().parents[1] / 'scripts/install-nginx.py')
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class NginxIncludeTests(unittest.TestCase):
    HTTP = "server {\n  listen 80;\n  return 301 https://$host$request_uri;\n}\n"
    HTTPS = ("server {\n  listen 443 ssl http2;\n"
             "  server_name usifhqtsagrqt01.melaleuca.net;\n"
             + installer.INCLUDE + "\n" + installer.ANCHOR + "\n"
             "  location / { proxy_pass http://127.0.0.1:3000; }\n}\n")

    def test_accepts_the_existing_https_include(self):
        installer.verify_include(self.HTTP + self.HTTPS)

    def test_rejects_a_missing_duplicate_or_misplaced_include(self):
        for source in [
            '',
            self.HTTP + self.HTTPS.replace(installer.INCLUDE, ''),
            self.HTTP + self.HTTPS.replace(installer.INCLUDE, installer.INCLUDE + "\n" + installer.INCLUDE),
            self.HTTP.replace('  listen 80;', '  listen 80;\n' + installer.INCLUDE)
              + self.HTTPS.replace(installer.INCLUDE, ''),
            self.HTTPS.replace('  location / {', '  location = /campaign-monitor { return 404; }\n  location / {'),
        ]:
            with self.subTest(source=source), self.assertRaises(ValueError):
                installer.verify_include(source)


if __name__ == '__main__':
    unittest.main()
