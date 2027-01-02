const filter = document.querySelector('input');
const list = document.querySelector('main');
const status = document.querySelector('[role=status]');
const { h } = block;

function error(e) { status.textContent = e.message; }

async function refresh() {
  try {
    const { sessions } = await block.call('list');
    const query = filter.value.toLowerCase();
    const rows = sessions.filter(s => [s.label, s.title, s.id, s.workingDirectory]
      .some(value => value?.toLowerCase().includes(query)));
    status.textContent = rows.length ? '' : 'No matching sessions';
    list.replaceChildren(...rows.map(s => h('button', {
      onclick: () => block.call('focus', { id: s.id }).catch(error),
    }, h('strong', s.label || s.title || s.id), h('small', s.workingDirectory))));
  } catch (e) { error(e); }
}

filter.oninput = () => {
  block.call('state.save', { query: filter.value }).catch(error);
  refresh();
};
block.on('commandFinished', refresh);
block.call('state.load').then(state => {
  filter.value = state.query || '';
  refresh();
}).catch(error);
