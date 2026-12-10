"""Merge thread/project bookkeeping between the official and the Magpie desktop.

Both desktops share one thread database (CODEX_SQLITE_HOME), but each home keeps
its own sidebar state: which thread is projectless, which project it belongs to,
which root it hints at.  A conversation started on one side is therefore missing
from the other side's sidebar until that id exists in its own state.

This runs before a desktop starts. Projects present at the last sync can be
deleted from either side. Remember deleted IDs so an older copy cannot restore
them later. The two sidebars and the sync state are written in one transaction.
"""
from contextlib import closing
import argparse
import json
import os
from pathlib import Path
import sqlite3

LIST_KEYS = ('projectless-thread-ids', 'pinned-thread-ids')
DICT_KEYS = ('thread-project-assignments', 'thread-workspace-root-hints',
             'thread-projectless-output-directories')
PROJECTS_KEY = 'local-projects'
ORDER_KEY = 'project-order'
SIDEBAR_ORDER_KEY = 'unified-sidebar-project-order-v1'
MAP_KEY = 'app-server-project-id-by-legacy-project-id-by-host'
SYNC_KEY = 'dreamskin-project-sync-v1'


def state_uri(home):
    return (Path(home) / '.codex-global-state.sqlite').as_uri() + '?mode=rw'


def read(conn, schema):
    keys = LIST_KEYS + DICT_KEYS + (PROJECTS_KEY, ORDER_KEY, MAP_KEY, SYNC_KEY)
    rows = conn.execute(
        f"select key, value from {schema}.settings where scope='global' and key in (%s)"
        % ','.join('?' * len(keys)), keys)
    return {key: json.loads(value) for key, value in rows}


def write(conn, schema, scope, key, value):
    conn.execute(
        f'insert into {schema}.settings (scope, key, value) values (?, ?, ?) '
        'on conflict(scope, key) do update set value=excluded.value',
        (scope, key, json.dumps(value, ensure_ascii=False)))


def union_list(a, b):
    out = []
    for item in (a or []) + (b or []):
        if item not in out:
            out.append(item)
    return out


def union_dict(a, b):
    out = dict(b or {})
    out.update(a or {})
    return out


def read_project_state(settings):
    state = settings.get(SYNC_KEY, {'seen': [], 'deleted': []})
    if not isinstance(state, dict) or any(
        not isinstance(state.get(key), list) or not all(isinstance(i, str) for i in state[key])
        for key in ('seen', 'deleted')
    ):
        raise ValueError('invalid project sync history')
    projects = settings.get(PROJECTS_KEY, {})
    if not isinstance(projects, dict) or not all(isinstance(p, dict) for p in projects.values()):
        raise ValueError('invalid project list')
    if state['seen'] and PROJECTS_KEY not in settings:
        raise ValueError('project list missing after initialization')
    return projects, set(state['seen']), set(state['deleted'])

def merge_project_settings(current, projects, order, buckets, deleted, home):
    updates = {PROJECTS_KEY: projects, ORDER_KEY: order}
    mapping = {
        host: {pid: server_id for pid, server_id in (bucket or {}).items() if pid not in deleted}
        for host, bucket in (current.get(MAP_KEY) or {}).items()
    }
    if buckets or mapping:
        hosts = [k for k in mapping if k.startswith('local:')]
        host = hosts[0] if hosts else ('local:' + home)
        updates[MAP_KEY] = {**mapping, host: buckets}
    return updates


def prune_sidebar_order(conn, schema, deleted):
    if not deleted:
        return
    keys = {'codex:project:' + pid for pid in deleted}
    rows = conn.execute(f'select scope, value from {schema}.settings where key=?', (SIDEBAR_ORDER_KEY,)).fetchall()
    for scope, value in rows:
        order = json.loads(value)
        if not isinstance(order, list) or not all(isinstance(item, str) for item in order):
            raise ValueError('invalid sidebar project order')
        pruned = [item for item in order if item not in keys]
        if pruned != order:
            write(conn, schema, scope, SIDEBAR_ORDER_KEY, pruned)


def merge_settings(conn, official, magpie, running):
    left = read(conn, 'main')
    right = read(conn, 'magpie')
    left_projects, left_seen, left_deleted = read_project_state(left)
    right_projects, right_seen, right_deleted = read_project_state(right)
    # Absence means deletion only on a side that previously held this ID.
    old_deletions = left_deleted | right_deleted
    deleted = old_deletions | (left_seen - left_projects.keys()) | (right_seen - right_projects.keys())
    projects = {pid: value for pid, value in union_dict(left_projects, right_projects).items() if pid not in deleted}

    merged = {}
    for key in LIST_KEYS:
        merged[key] = union_list(left.get(key), right.get(key))
    for key in DICT_KEYS:
        merged[key] = union_dict(left.get(key), right.get(key))
    order = [pid for pid in union_list(right.get(ORDER_KEY), left.get(ORDER_KEY)) if pid not in deleted]

    # The legacy -> app-server project mapping is bucketed per CODEX_HOME. A
    # project created on one desktop only knows the app-server id from that
    # home's bucket, so every project id has to reach the bucket of the other
    # home as well, otherwise its conversations are not grouped under it.
    buckets = {}
    for source in (left.get(MAP_KEY), right.get(MAP_KEY)):
        for bucket in (source or {}).values():
            buckets.update(bucket or {})

    buckets = {pid: server_id for pid, server_id in buckets.items() if pid not in deleted}
    for side, schema, home, current, current_projects in (
        ('official', 'main', official, left, left_projects),
        ('magpie', 'magpie', magpie, right, right_projects),
    ):
        updates = dict(merged)
        # An open desktop can overwrite its persisted project list with its
        # in-memory copy. Wait until it is next started to write project keys.
        if side not in running:
            updates.update(merge_project_settings(current, projects, order, buckets, deleted, home))
            prune_sidebar_order(conn, schema, deleted)
            current_projects = projects
        updates[SYNC_KEY] = {'seen': sorted(current_projects.keys() - deleted), 'deleted': sorted(deleted)}
        for key, value in updates.items():
            if current.get(key) != value:
                write(conn, schema, 'global', key, value)
    return len(projects), len(deleted - old_deletions)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--running', choices=('official', 'magpie'), action='append', default=[])
    running = set(parser.parse_args().running)
    official = os.path.join(os.environ['USERPROFILE'], '.codex')
    magpie = os.path.join(os.environ['USERPROFILE'], '.codex-magpie-live')
    try:
        with closing(sqlite3.connect(state_uri(official), uri=True, timeout=3)) as conn, conn:
            conn.execute('attach database ? as magpie', (state_uri(magpie),))
            conn.execute('begin immediate')
            projects, deleted = merge_settings(conn, official, magpie, running)
    except (sqlite3.Error, ValueError, TypeError, AttributeError) as error:
        # A locked, missing or invalid profile must not trigger deletions or stop startup.
        print('sync skipped: ' + (str(error) if type(error) is ValueError else type(error).__name__))
        return 0
    print(f'sidebars synced: {projects} projects, {deleted} new deletions')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
