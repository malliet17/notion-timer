#!/bin/bash
# Queries Notion task database and generates task-data.json for the dashboard widget
# Run via cron/automation every 30 min
set -euo pipefail

NOTION_KEY=$(cat ~/.config/notion/api_key)
DATA_SOURCE="f5bb3a76-a1bd-4dd9-9ae1-a9896102ca12"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT="$REPO_DIR/task-data.json"
TMPFILE=$(mktemp)

# Fetch task data from Notion
HTTP_CODE=$(curl -s -o "$TMPFILE" -w "%{http_code}" -X POST "https://api.notion.com/v1/data_sources/$DATA_SOURCE/query" \
  -H "Authorization: Bearer $NOTION_KEY" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d '{"page_size": 100}')

if [ "$HTTP_CODE" != "200" ]; then
  echo "ERROR: Notion API returned HTTP $HTTP_CODE" >&2
  cat "$TMPFILE" >&2
  rm -f "$TMPFILE"
  exit 1
fi

# Process into dashboard JSON
python3 -I - "$TMPFILE" "$OUTPUT" << 'PYEOF'
import json, sys
from datetime import date, timedelta, datetime, timezone

tmpfile, output = sys.argv[1], sys.argv[2]
with open(tmpfile) as f:
    raw = json.load(f)

results = raw.get('results', [])
today = date.today()
today_str = today.isoformat()
dow = today.weekday()
week_start = today - timedelta(days=dow)

tasks = []
for r in results:
    props = r.get('properties', {})
    t = {'name': '', 'status': '', 'focus': '', 'date': '', 'urgency': ''}
    for pn, pv in props.items():
        pt = pv.get('type', '')
        if pt == 'title':
            tarr = pv.get('title', [])
            t['name'] = tarr[0]['plain_text'] if tarr else ''
        elif pn == 'Status' and pt == 'status':
            s = pv.get('status')
            t['status'] = s.get('name', '') if s else ''
        elif pn == 'Focus' and pt == 'select':
            s = pv.get('select')
            t['focus'] = s.get('name', '') if s else ''
        elif pn == 'Date' and pt == 'date':
            dtobj = pv.get('date')
            t['date'] = dtobj.get('start', '') if dtobj else ''
        elif pn == 'Urgency' and pt == 'select':
            s = pv.get('select')
            t['urgency'] = s.get('name', '') if s else ''
    tasks.append(t)

total = len(tasks)
done = sum(1 for t in tasks if t['status'] == 'Done')
not_started = sum(1 for t in tasks if t['status'] == 'Not Started')
in_progress = sum(1 for t in tasks if t['status'] == 'In Progress')
backlog = sum(1 for t in tasks if t['status'] == 'Backlog')
overdue = sum(1 for t in tasks if t['date'] and t['date'] < today_str and t['status'] not in ('Done', 'Archive'))

# Today = items due today + overdue (past due items not yet done)
today_due = [t for t in tasks if t['date'] == today_str]
overdue_active = [t for t in tasks if t['date'] and t['date'] < today_str and t['status'] not in ('Done', 'Archive')]
today_tasks = sorted(
    today_due + overdue_active,
    key=lambda x: (x['status'] == 'Done', x['date'] == today_str, x['name'])
)
today_done = sum(1 for t in today_tasks if t['status'] == 'Done')

week_days = {}
for i in range(7):
    d = (week_start + timedelta(days=i)).isoformat()
    day_tasks = [t for t in tasks if t['date'] == d]
    week_days[d] = {'total': len(day_tasks), 'done': sum(1 for t in day_tasks if t['status'] == 'Done')}

cal_dots = {}
for t in tasks:
    if t['date']:
        cal_dots[t['date']] = cal_dots.get(t['date'], 0) + 1

upcoming = []
for i in range(1, 8):
    d = (today + timedelta(days=i)).isoformat()
    for t in tasks:
        if t['date'] == d and t['status'] not in ('Done', 'Archive'):
            upcoming.append({'name': t['name'], 'date': d, 'focus': t['focus'], 'status': t['status']})

data = {
    'updated': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    'summary': {
        'total': total, 'done': done, 'not_started': not_started,
        'in_progress': in_progress, 'backlog': backlog, 'overdue': overdue,
        'pct': round(done / total * 100) if total > 0 else 0
    },
    'today': {
        'date': today_str,
        'weekday': today.strftime('%A'),
        'total': len(today_tasks),
        'done': today_done,
        'tasks': [{'name': t['name'], 'status': t['status'], 'focus': t['focus']} for t in today_tasks]
    },
    'week': {
        'number': today.isocalendar()[1],
        'progress_pct': round(((dow + 1) / 7) * 100),
        'days': week_days
    },
    'upcoming': upcoming[:8],
    'calendar_dots': cal_dots
}

with open(output, 'w') as f:
    json.dump(data, f, indent=2)
    f.write('\n')

print(f"Generated {output}: {len(tasks)} tasks, {done} done, {len(today_tasks)} today")
PYEOF

rm -f "$TMPFILE"

# Commit and push if changed
cd "$REPO_DIR"
if git diff --quiet task-data.json 2>/dev/null; then
  echo "No changes"
else
  git add task-data.json
  git commit -m "Update task data $(date +%H:%M)" --no-verify -q
  git push origin main -q
  echo "Pushed"
fi
