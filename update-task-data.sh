#!/bin/bash
# Queries Notion task database and generates task-data.json for the dashboard widget
# Run via cron/automation every 10 min
set -euo pipefail

NOTION_KEY=$(cat ~/.config/notion/api_key)
DATABASE_ID="4419c057-17af-801b-a87a-f36244df855e"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT="$REPO_DIR/task-data.json"

# Fetch all pages (with pagination) and process into dashboard JSON
python3 -I - "$NOTION_KEY" "$DATABASE_ID" "$OUTPUT" << 'PYEOF'
import json, sys, urllib.request, urllib.error
from datetime import date, timedelta, datetime, timezone

api_key, db_id, output = sys.argv[1], sys.argv[2], sys.argv[3]

def notion_query(cursor=None):
    body = {"page_size": 100}
    if cursor:
        body["start_cursor"] = cursor
    data = json.dumps(body).encode()
    req = urllib.request.Request(
        f"https://api.notion.com/v1/databases/{db_id}/query",
        data=data,
        headers={
            "Authorization": f"Bearer {api_key}",
            "Notion-Version": "2022-06-28",
            "Content-Type": "application/json"
        },
        method="POST"
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read())
    except urllib.error.HTTPError as e:
        body = e.read().decode()
        print(f"ERROR: Notion API returned HTTP {e.code}", file=sys.stderr)
        print(body, file=sys.stderr)
        sys.exit(1)

# Paginate through all results
all_results = []
cursor = None
while True:
    page = notion_query(cursor)
    all_results.extend(page.get("results", []))
    if not page.get("has_more"):
        break
    cursor = page.get("next_cursor")

today = date.today()
today_str = today.isoformat()
dow = today.weekday()
week_start = today - timedelta(days=dow)

tasks = []
for r in all_results:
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
in_progress = sum(1 for t in tasks if t['status'] in ('In Progress', 'In progress'))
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
