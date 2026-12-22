"""Smoke test: every page renders and a deploy reaches the Proxmox client.

Guards issue #13, where a rewrite of game_servers.py dropped STATS and get_server and
error.html crashed for want of `categories`. No Proxmox needed: the client is mocked.
Run from proxmox-deployer/:  python -m unittest discover tests
"""
import json
import os
import tempfile
import unittest
from unittest import mock

os.environ['DATABASE_URL'] = 'sqlite:///' + os.path.join(tempfile.mkdtemp(), 'test.db')

from app import create_app  # noqa: E402
from app.game_servers import GAME_SERVERS  # noqa: E402


class Smoke(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.c = create_app().test_client()

    def test_pages_render(self):
        pages = ['/', '/servers', '/servers?category=coop', '/servers?search=rim',
                 '/deployments', '/settings', '/api/stats', '/api/servers']
        for url in pages + [f'/server/{k}' for k in GAME_SERVERS]:
            self.assertEqual(self.c.get(url).status_code, 200, url)

    def test_install_scripts_match_catalog_keys(self):
        # A script under a stale key never runs: the game deploys as an empty container.
        from app.install_scripts import INSTALL_SCRIPTS
        orphans = set(INSTALL_SCRIPTS) - set(GAME_SERVERS) - {'linuxgsm'}  # linuxgsm: API-only
        self.assertFalse(orphans)

    def test_unknown_server_is_404_not_500(self):
        self.assertEqual(self.c.get('/server/nope').status_code, 404)

    def test_health_and_pwa_assets(self):
        r = self.c.get('/health')
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.get_json()['status'], 'ok')

        assets = [
            '/manifest.webmanifest', '/sw.js', '/offline.html',
            '/icons/icon-192.png', '/icons/icon-512.png',
            '/icons/icon-maskable-512.png', '/icons/apple-touch-icon-180.png',
            '/icons/favicon-32.png', '/favicon.ico',
            '/static/vendor/bootstrap/bootstrap.min.css',
            '/static/vendor/bootstrap/bootstrap.bundle.min.js',
            '/static/vendor/bootstrap-icons/bootstrap-icons.min.css',
            '/static/vendor/bootstrap-icons/fonts/bootstrap-icons.woff2',
        ]
        for url in assets:
            self.assertEqual(self.c.get(url).status_code, 200, url)

        manifest_response = self.c.get('/manifest.webmanifest')
        manifest = json.loads(manifest_response.get_data(as_text=True))
        self.assertEqual(manifest['display'], 'standalone')
        self.assertEqual(manifest['start_url'], '/')
        sizes = {(icon['sizes'], icon.get('purpose')) for icon in manifest['icons']}
        self.assertIn(('192x192', 'any'), sizes)
        self.assertIn(('512x512', 'any'), sizes)
        self.assertIn(('512x512', 'maskable'), sizes)
        self.assertIn('no-cache', manifest_response.headers['Cache-Control'])

        sw_response = self.c.get('/sw.js')
        self.assertEqual(sw_response.headers['Service-Worker-Allowed'], '/')
        self.assertIn('no-cache', sw_response.headers['Cache-Control'])

        html = self.c.get('/').get_data(as_text=True)
        self.assertIn('viewport-fit=cover', html)
        self.assertIn('rel="manifest"', html)
        self.assertIn('apple-touch-icon', html)
        self.assertIn('theme-color', html)
        self.assertIn('manifest.webmanifest', html)

    def test_deploy_reaches_proxmox(self):
        conn = self.c.post('/api/connections', json={
            'name': 'test', 'host': 'pve.invalid', 'username': 'root@pam', 'password': 'x'}).get_json()
        with mock.patch('app.routes.ProxmoxClient') as client:
            client.return_value.create_lxc.return_value = {'success': True, 'vmid': 123}
            client.return_value.provision_container.return_value = {'success': True}
            with mock.patch('time.sleep'):
                r = self.c.post('/api/deploy', json={
                    'connection_id': conn['id'], 'server_key': 'rimworldtogether',
                    'node': 'pve', 'template': 'local:vztmpl/debian-12.tar.zst'})
        self.assertEqual(r.status_code, 200, r.get_json())
        self.assertEqual(r.get_json()['vmid'], 123)


if __name__ == '__main__':
    unittest.main()
