#!/bin/bash
# Queries Notion task database and generates task-data.json for the dashboard widget
# Run via cron/automation every 30 min

set -euo pipefail

NOTION_KEY=$(cat ~/.config/notion/api_key)
DATA_SOURCE="f5bb3a76-a1bd-4dd9-9ae1-a9896102ca12"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT="$REPO_DIR/task-data.json"

# Query all tasks
RESPONSE=$(curl -s -X POST "https://api.notion.com/v1/data_sources/$DATA_SOURCE/query" \
  -H "Authorization: Bearer $NOTION_KEY" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d '{"page_size": 100}')

# Generate JSON data file
python3 -c "
import json, sys
from datetime import date, timedelta, datetime

raw = json.loads('''$RESPONSE''')
results = raw.get('results', [])
today = date.today()
today_str = today.isoformat()
week_start = today - timedelta(days=today.weekday())

# Parse all tasks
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

# Overall summary
total = len(tasks)
done = sum(1 for t in tasks if t['status'] == 'Done')
not_started = sum(1 for t in tasks if t['status'] == 'Not Started')
in_progress = sum(1 for t in tasks if t['status'] == 'In Progress')
backlog = sum(1 for t in tasks if t['status'] == 'Backlog')

# Today
today_tasks = [t for t in tasks if t['date'] == today_str]
today_done = sum(1 for t in today_tasks if t['status'] == 'Done')

# This week
week_days = {}
for i in range(7):
    d = (week_start + timedelta(days=i)).isoformat()
    day_tasks = [t for t in tasks if t['date'] == d]
    week_days[d] = {
        'total': len(day_tasks),
        'done': sum(1 for t in day_tasks if t['status'] == 'Done')
    }

# Calendar dots (task density per day)
cal_dots = {}
for t in tasks:
    if t['date']:
        cal_dots[t['date']] = cal_dots.get(t['date'], 0) + 1

# Upcoming (next 7 days, not done)
upcoming = []
for i in range(8):
    d = (today + timedelta(days=i)).isoformat()
    for t in tasks:
        if t['date'] == d and t['status'] != 'Done' and t['status'] != 'Archive':
            upcoming.append({'name': t['name'], 'date': d, 'focus': t['focus'], 'status': t['status']})

# Overdue
overdue = sum(1 for t in tasks if t['date'] and t['date'] < today_str and t['status'] not in ('Done', 'Archive'))

# Focus breakdown
focus_counts = {}
for t in tasks:
    if t['focus']:
        focus_counts[t['focus']] = focus_counts.get(t['focus'], 0) + 1

data = {
    'updated': datetime.utcnow().isoformat() + 'Z',
    'summary': {
        'total': total,
        'done': done,
        'not_started': not_started,
        'in_progress': in_progress,
        'backlog': backlog,
        'overdue': overdue,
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
        'year': today.year,
        'progress_pct': round(((today.weekday() + 1) / 7) * 100),
        'days': week_days
    },
    'upcoming': upcoming[:8],
    'calendar_dots': cal_dots,
    'focus': focus_counts
}

print(json.dumps(data, indent=2))
" > "$OUTPUT"

echo "Updated $OUTPUT at $(date)"

# Auto-commit and push if in a git repo
cd "$REPO_DIR"
if git diff --quiet "$OUTPUT" 2>/dev/null; then
  echo "No changes to task-data.json"
else
  git add task-data.json
  git commit -m "Update task data $(date +%Y-%m-%dT%H:%M)" --no-verify
  git push origin main
  echo "Pushed updated task-data.json"
fi
