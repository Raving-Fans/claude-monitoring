// Erzeugt tests/fixtures/cloud-cache.v8: ein synthetischer React-Query-Cache wie ihn die
// Claude-Desktop-App in IndexedDB ablegt (nur erfundene Daten). Aufruf: node tests/make_cloud_fixture.js
const v8 = require('v8'); const fs = require('fs'); const path = require('path');
const sparse = []; sparse[3] = 'x';               // erzeugt das Tag fuer duenn besetzte Arrays
const s = (id, extra) => Object.assign({
  type: 'session', id, title: 'Titel', session_status: 'idle', lifecycle_status: 'active',
  environment_kind: 'anthropic_cloud', created_at: '2026-11-16T11:47:23.437357Z', updated_at: '2026-11-16T11:47:43.807525Z',
  worker_status: 'idle', connection_status: 'disconnected', status_bucket: 'idle', origin: 'desktop_app', unread: false,
  session_context: { model: 'claude-opus-5-5', sources: [{ type: 'git_repository', url: 'https://github.com/Beispiel/repo' }] },
  post_turn_summary: { status_category: 'done' },
}, extra);
const shared = { tagged_id: 'geteilt' };
const cache = {
  timestamp: 1794565926502, buster: 'conversations_v2:1',
  clientState: {
    mutations: sparse,
    queries: [
      { queryKey: ['account'], state: { data: { email_address: 'test@example.com', a: shared, b: shared } } },
      { queryKey: ['sessions_api_list_sessions', { orgUuid: 'org', statuses: ['active', 'paused'] }],
        state: { dataUpdatedAt: 1794566000000, data: { pages: [ { data: [
          s('session_frage', { title: 'Prüfung der Größe', status_bucket: 'blocked', post_turn_summary: { status_category: 'need_input' }, unread: true }),
          s('session_laeuft', { title: 'Läuft 🚀 gerade', session_status: 'running', worker_status: 'running' }),
          s('session_fertig', { title: 'Fertig und ungelesen', unread: true }),
          s('session_gelesen', { title: 'Fertig und gelesen' }),
          s('session_archiv', { title: 'Archiviert', lifecycle_status: 'archived', unread: true }),
          s('session_routine', { title: 'Nachtlauf', origin: 'scheduled_task', unread: true }),
        ], has_more: false } ], pageParams: [null] } } },
    ],
  },
};
const out = path.join(__dirname, 'fixtures', 'cloud-cache.v8');
fs.writeFileSync(out, v8.serialize(cache));
console.log('geschrieben', out, fs.statSync(out).size, 'Bytes');
