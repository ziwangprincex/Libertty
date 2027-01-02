const { h, clear, toast } = block;
const list = document.querySelector('nav');
const detail = document.querySelector('#detail');
const count = document.querySelector('#count');
const labels = { blocked: 'Waiting', done: 'Done', working: 'Working', error: 'Failed' };
let selected, revision, previous, rows = [];
let sending = false;
let teamMode = false;
let selectedRun, selectedTask, lastReport;
const drafts = new Map();

function renderList() {
  const pending = rows.filter(item => item.state === 'blocked' && !item.answered);
  count.textContent = pending.length + ' waiting · ' + rows.length + ' agents';
  clear(list, rows.map(item => h('button', {
    'aria-current': selected === item.id, onclick: () => show(item), title: item.cwd,
  }, h('b', item.title, h('em.' + item.state, item.answered ? 'Sent' : labels[item.state])),
  h('span', item.detail), h('small', item.host + ' · ' + item.cwd))));
}

async function show(item) {
  if (sending) return;
  selected = item?.id;
  revision = item?.revision;
  renderList();
  if (!item) {
    clear(detail, h('div.empty', 'No active agents. Start an agent in a terminal to see its activity here.'));
    return;
  }
  const id = item.id;
  const output = h('pre.selectable');
  const controls = h('footer');
  const open = () => block.call('reveal', { id }).catch(err => toast(err.message));
  clear(detail, h('header.bar', h('b', item.title), h('span.spacer'),
    h('button.button', { onclick: () => show(item) }, 'Refresh'),
    h('button.button', { onclick: open }, 'Open pane')), output, controls);
  try {
    const data = await block.call('detail', { id });
    if (teamMode || !output.isConnected) return;
    output.textContent = data.screen;
    output.scrollTop = output.scrollHeight;
    for (const choice of data.choices) {
      controls.append(h('button.button', { onclick: () => answer(id, 'choose', { key: choice.key }) }, choice.label));
    }
    if (data.reply) {
      const text = h('textarea.field', { placeholder: 'Reply to ' + item.title, rows: 3,
        oninput: e => drafts.set(id, e.target.value) });
      text.value = drafts.get(id) || '';
      controls.append(text, h('button.button.primary', { onclick: () => answer(id, 'reply', { text: text.value }) }, 'Send reply'));
    } else if (!data.choices.length && item.state === 'blocked') {
      controls.append(h('span', item.answered ? 'Response sent. Check the pane if it still needs input.' : 'Continue in the terminal to answer this prompt.'));
    }
  } catch (err) { output.textContent = err.message; }
}

async function answer(id, method, args) {
  if (sending || selected !== id) return;
  sending = true;
  try {
    await block.call(method, { id, ...args });
    drafts.delete(id);
    sending = false;
    await refresh(true);
  } catch (err) {
    sending = false;
    toast(err.message);
    await show(rows.find(item => item.id === id));
  }
}

async function refresh(advance = false) {
  try {
    const current = await block.call('list');
    if (teamMode || sending) return;
    const stamp = JSON.stringify(current);
    if (previous === stamp && !advance) return;
    previous = stamp;
    rows = current;
    const next = advance && rows.find(item => item.state === 'blocked' && !item.answered && item.id !== selected);
    const target = next || rows.find(item => item.id === selected) || rows[0];
    if (advance || !target || selected !== target.id || revision !== target.revision) await show(target);
    else renderList();
  } catch (err) { count.textContent = err.message; }
}
async function refreshTeams() {
  const runs = await block.call('teams');
  if (!teamMode) return;
  if (!runs.length) {
    clear(detail, h('div.empty', 'Choose Run Agent Team… from the command palette to start a plan.'));
    return;
  }
  const run = runs.find(r => r.id === selectedRun) || runs[0];
  selectedRun = run.id;
  const tasks = await block.call('report', { id: run.id });
  if (!teamMode || run.id !== selectedRun) return;
  const revision = JSON.stringify([runs, tasks, selectedTask]);
  if (lastReport === revision) return;
  const current = tasks.find(t => t.id === selectedTask) || tasks.find(t => t.state === 'running') || tasks[0];
  const picker = h('select.field', { 'aria-label': 'Team run', onchange: e => {
    selectedRun = e.target.value;
    selectedTask = null;
    update();
  } }, runs.map(r => h('option', { value: r.id, selected: r.id === run.id },
    new Date(r.date * 1000).toLocaleString() + ' · ' + r.id.slice(0, 6))));
  clear(list, picker, tasks.map(task => h('button', {
    'aria-current': current.id === task.id, onclick: () => { selectedTask = task.id; update(); },
  }, h('b', task.id, h('em.' + task.state, task.state)),
  task.reviewOf && h('span', 'Review · ' + task.reviewOf),
  task.needs?.length ? h('small', 'After ' + task.needs.join(', ')) : null)));
  count.textContent = tasks.filter(t => t.state === 'done').length + ' / ' + tasks.length + ' done';
  clear(detail, h('header.bar', h('b', current.id), h('span.spacer'),
    current.exitCode != null && h('span.muted', 'Exit ' + current.exitCode)),
    h('pre.selectable', [current.directory, current.session && 'Session ' + current.session,
      current.report || current.state].filter(Boolean).join('\n\n')));
  lastReport = revision;
}

async function update() {
  try {
    if (teamMode) await refreshTeams();
    else await refresh();
  } catch (err) { count.textContent = err.message; }
}

function switchView(teams) {
  if (sending) return;
  teamMode = teams;
  document.querySelector('#agents').classList.toggle('on', !teams);
  document.querySelector('#teams').classList.toggle('on', teams);
  previous = lastReport = revision = selected = null;
  count.textContent = '';
  clear(list);
  clear(detail);
  update();
}
document.querySelector('#agents').onclick = () => switchView(false);
document.querySelector('#teams').onclick = () => switchView(true);
block.call('startInTeams').then(switchView);
setInterval(() => { if (!document.hidden) update(); }, 1200);
