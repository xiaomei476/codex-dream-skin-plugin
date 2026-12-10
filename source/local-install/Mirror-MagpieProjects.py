"""Mirror the official desktop's local projects into the Magpie home.

The app-server thread database is already shared (CODEX_SQLITE_HOME), so only the
desktop-side project bookkeeping has to be carried over: the project list, its
order, the thread -> project assignments and the legacy-id -> app-server-project
mapping for this host.
"""
import argparse
import json
import os
import sqlite3
import sys

KEYS = ('local-projects', 'project-order', 'thread-project-assignments',
        'app-server-project-id-by-legacy-project-id-by-host')


def read_settings(home):
    path = os.path.join(home, '.codex-global-state.sqlite')
    if not os.path.isfile(path):
        return {}
    conn = sqlite3.connect('file:' + path + '?mode=ro', uri=True)
    try:
        rows = conn.execute(
            "select key, value from settings where scope='global' and key in (%s)"
            % ','.join('?' * len(KEYS)), KEYS).fetchall()
    finally:
        conn.close()
    data = {}
    for key, value in rows:
        try:
            data[key] = json.loads(value)
        except ValueError:
            pass
    return data


def write_settings(home, updates):
    path = os.path.join(home, '.codex-global-state.sqlite')
    conn = sqlite3.connect(path)
    try:
        with conn:
            for key, value in updates.items():
                conn.execute(
                    'insert into settings (scope, key, value) values (?, ?, ?) '
                    'on conflict(scope, key) do update set value=excluded.value',
                    ('global', key, json.dumps(value, ensure_ascii=False)))
    finally:
        conn.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--official', required=True)
    parser.add_argument('--magpie', required=True)
    args = parser.parse_args()

    official = read_settings(args.official)
    magpie = read_settings(args.magpie)

    official_projects = official.get('local-projects') or {}
    magpie_projects = dict(magpie.get('local-projects') or {})
    imported = {pid: value for pid, value in official_projects.items()
                if pid not in magpie_projects}
    magpie_projects.update(imported)

    order = [pid for pid in (official.get('project-order') or []) if pid in magpie_projects]
    order += [pid for pid in (magpie.get('project-order') or []) if pid in magpie_projects and pid not in order]
    order += [pid for pid in magpie_projects if pid not in order]

    official_host = 'local:' + os.path.abspath(args.official)
    magpie_host = 'local:' + os.path.abspath(args.magpie)
    mappings = dict(magpie.get('app-server-project-id-by-legacy-project-id-by-host') or {})
    official_map = (official.get('app-server-project-id-by-legacy-project-id-by-host') or {}).get(official_host, {})
    host_map = dict(mappings.get(magpie_host) or {})
    for pid in imported:
        if pid in official_map:
            host_map[pid] = official_map[pid]
    mappings[magpie_host] = host_map

    assignments = dict(magpie.get('thread-project-assignments') or {})
    for thread_id, value in (official.get('thread-project-assignments') or {}).items():
        if value.get('projectId') in imported:
            assignments.setdefault(thread_id, value)

    updates = {
        'local-projects': magpie_projects,
        'project-order': order,
        'thread-project-assignments': assignments,
        'app-server-project-id-by-legacy-project-id-by-host': mappings,
    }
    write_settings(args.magpie, updates)

    legacy_json = os.path.join(args.magpie, '.codex-global-state.json')
    if os.path.isfile(legacy_json):
        try:
            with open(legacy_json, encoding='utf-8') as handle:
                state = json.load(handle)
        except ValueError:
            state = {}
        state['local-projects'] = magpie_projects
        state['project-order'] = order
        state['thread-project-assignments'] = assignments
        state['app-server-project-id-by-legacy-project-id-by-host'] = mappings
        with open(legacy_json, 'w', encoding='utf-8') as handle:
            json.dump(state, handle, ensure_ascii=False)

    print('projects: %d total, %d imported' % (len(magpie_projects), len(imported)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
