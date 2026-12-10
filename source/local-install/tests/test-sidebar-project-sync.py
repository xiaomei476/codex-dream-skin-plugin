import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'Sync-MagpieThreads.py'
WORK = SCRIPT.parents[2] / 'work' / 'sidebar-project-sync'
PROJECTS = 'local-projects'
ORDER = 'project-order'
SIDEBAR = 'unified-sidebar-project-order-v1'
MAPPING = 'app-server-project-id-by-legacy-project-id-by-host'
ASSIGNMENTS = 'thread-project-assignments'


class SidebarProjectSyncTest(unittest.TestCase):
    def setUp(self):
        WORK.mkdir(parents=True, exist_ok=True)
        workspace = tempfile.TemporaryDirectory(dir=WORK)
        self.addCleanup(workspace.cleanup)
        self.profile = Path(workspace.name)
        self.homes = [self.profile / '.codex', self.profile / '.codex-magpie-live']
        for home in self.homes:
            home.mkdir()
            with self.connect(home) as db:
                db.execute('create table settings (scope text, key text, value text, primary key(scope, key))')

    def connect(self, home):
        return sqlite3.connect(home / '.codex-global-state.sqlite', factory=ClosingConnection)

    def write(self, home, key, value, scope='global'):
        with self.connect(home) as db:
            db.execute('insert or replace into settings values (?, ?, ?)', (scope, key, json.dumps(value)))

    def read(self, home, key, scope='global'):
        with self.connect(home) as db:
            row = db.execute('select value from settings where scope=? and key=?', (scope, key)).fetchone()
        return json.loads(row[0]) if row else None

    def sync(self, *args):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            cwd=WORK,
            env={**os.environ, 'USERPROFILE': str(self.profile)},
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_first_sync_merges_new_projects_from_both_sides(self):
        self.write(self.homes[0], PROJECTS, {'one': {'name': 'One'}})
        self.write(self.homes[1], PROJECTS, {'two': {'name': 'Two'}})
        self.sync()
        for home in self.homes:
            self.assertEqual(self.read(home, PROJECTS), {'one': {'name': 'One'}, 'two': {'name': 'Two'}})

    def test_removal_from_either_side_survives_later_syncs_and_stale_copy(self):
        chats = {}
        for index, deleted in enumerate(('one', 'two')):
            with self.subTest(home=self.homes[index].name):
                current = self.homes[index]
                other = self.homes[1 - index]
                project = {'name': deleted, 'rootPaths': ['D:/fixture']}
                self.write(current, PROJECTS, {deleted: project})
                self.write(current, ORDER, [deleted])
                self.write(current, MAPPING, {'local:' + str(current): {deleted: 'server-' + deleted}})
                chats['chat-' + deleted] = {'projectId': deleted}
                self.write(current, ASSIGNMENTS, chats)
                self.sync()

                self.write(other, SIDEBAR, ['codex:project:' + deleted, 'chatgpt:project:keep'], 'electron-owner-atoms:signed-out')
                self.write(current, PROJECTS, {})
                self.sync()
                self.write(other, PROJECTS, {deleted: project})
                self.sync()
                for home in self.homes:
                    self.assertEqual(self.read(home, PROJECTS), {})
                    self.assertEqual(self.read(home, ORDER), [])
                    for mapping in self.read(home, MAPPING).values():
                        self.assertNotIn(deleted, mapping)
                    self.assertEqual(self.read(home, ASSIGNMENTS), chats)
                self.assertEqual(self.read(other, SIDEBAR, 'electron-owner-atoms:signed-out'), ['chatgpt:project:keep'])

    def test_delete_one_and_add_same_path_with_new_id(self):
        project = {'name': 'Same name', 'rootPaths': ['D:/fixture']}
        self.write(self.homes[0], PROJECTS, {'old': project})
        self.sync()
        self.write(self.homes[1], PROJECTS, {'new': project})
        self.sync()
        for home in self.homes:
            self.assertEqual(self.read(home, PROJECTS), {'new': project})

    def test_running_peer_does_not_lose_project_it_has_never_loaded(self):
        official, magpie = self.homes
        self.write(official, PROJECTS, {'one': {'name': 'One'}})
        self.sync()
        self.write(magpie, PROJECTS, {'one': {'name': 'One'}, 'two': {'name': 'Two'}})
        self.sync('--running', 'official')
        self.assertEqual(self.read(official, PROJECTS), {'one': {'name': 'One'}})
        self.write(official, PROJECTS, {'one': {'name': 'One'}, 'three': {'name': 'Three'}})
        self.sync()
        self.assertEqual(self.read(official, PROJECTS), {
            'one': {'name': 'One'}, 'two': {'name': 'Two'}, 'three': {'name': 'Three'},
        })

    def test_deleted_project_is_removed_when_running_peer_restarts(self):
        official, magpie = self.homes
        self.write(official, PROJECTS, {'one': {'name': 'One'}})
        self.sync()
        self.write(magpie, PROJECTS, {})
        self.sync('--running', 'official')
        self.assertEqual(self.read(official, PROJECTS), {'one': {'name': 'One'}})
        self.assertEqual(self.read(magpie, PROJECTS), {})
        self.sync('--running', 'magpie')
        self.assertEqual(self.read(official, PROJECTS), {})

    def test_restoring_older_profile_neither_revives_nor_deletes_other_projects(self):
        official, magpie = self.homes
        self.write(official, PROJECTS, {'old': {'name': 'Old'}})
        self.sync()
        saved = self.profile / 'snapshot.sqlite'
        with self.connect(official) as db, ClosingConnection(saved) as snapshot:
            db.backup(snapshot)
        self.write(magpie, PROJECTS, {'new': {'name': 'New'}})
        self.sync()
        with self.connect(official) as db, ClosingConnection(saved) as snapshot:
            snapshot.backup(db)
        self.write(magpie, PROJECTS, {'old': {'name': 'Old'}, 'new': {'name': 'New'}})
        self.sync()
        for home in self.homes:
            self.assertEqual(self.read(home, PROJECTS), {'new': {'name': 'New'}})

    def test_unreadable_project_state_cannot_delete_peer_projects(self):
        self.write(self.homes[0], PROJECTS, {'one': {'name': 'One'}})
        self.sync()
        with self.connect(self.homes[1]) as db:
            db.execute('update settings set value=? where key=?', ('{broken', PROJECTS))
        self.assertIn('sync skipped', self.sync())
        self.assertEqual(self.read(self.homes[0], PROJECTS), {'one': {'name': 'One'}})

    def test_missing_project_row_after_first_sync_is_not_a_deletion(self):
        self.write(self.homes[0], PROJECTS, {'one': {'name': 'One'}})
        self.sync()
        with self.connect(self.homes[1]) as db:
            db.execute('delete from settings where key=?', (PROJECTS,))
        self.assertIn('sync skipped', self.sync())
        self.assertEqual(self.read(self.homes[0], PROJECTS), {'one': {'name': 'One'}})

    def test_failed_peer_write_rolls_back_official_addition(self):
        self.write(self.homes[0], PROJECTS, {'one': {'name': 'One'}})
        self.write(self.homes[1], PROJECTS, {'two': {'name': 'Two'}})
        with self.connect(self.homes[1]) as db:
            db.execute("create trigger block_project_sync before update on settings "
                       "when old.key='local-projects' begin select raise(abort, 'blocked'); end")
        self.assertIn('sync skipped', self.sync())
        self.assertEqual(self.read(self.homes[0], PROJECTS), {'one': {'name': 'One'}})
        self.assertEqual(self.read(self.homes[1], PROJECTS), {'two': {'name': 'Two'}})
        with self.connect(self.homes[1]) as db:
            db.execute('drop trigger block_project_sync')
        self.sync()
        for home in self.homes:
            self.assertEqual(self.read(home, PROJECTS), {'one': {'name': 'One'}, 'two': {'name': 'Two'}})


class ClosingConnection(sqlite3.Connection):
    def __exit__(self, *args):
        try:
            return super().__exit__(*args)
        finally:
            self.close()


if __name__ == '__main__':
    unittest.main()
