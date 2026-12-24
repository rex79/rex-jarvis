// Modulo cucina: timer e lista della spesa. I timer stanno sul Mac mini; la pagina conta da sola fino a
// zero e suona anche se in quel momento la rete non c'è. I nomi sono sempre inseriti come testo.
(() => {
  const { api, log, addView, onStatus, busy } = window.Jarvis;
  const view = addView({ id: 'cucina', title: 'Cucina' });
  const RING_MS = 5 * 60 * 1000; // poi il suono smette, l'avviso resta
  const AWAKE_MS = 3 * 60 * 60 * 1000;

  const el = (tag, className, text) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  const btn = (text, action, className) => {
    const node = el('button', className, text);
    node.type = 'button';
    node.addEventListener('click', action);
    return node;
  };

  async function send(action, body = {}) {
    try {
      render(await api(`/api/modules/cucina/${action}`, body));
      return true;
    } catch (e) {
      log('Cucina', e.message, 'err');
      return false;
    }
  }

  // --- Timer ---
  let timers = []; // { id, name, end }
  let shopping = [];
  const silenced = new Set(); // fermati qui, anche se il Mac mini non lo sa ancora

  const left = (timer) => timer.end - Date.now();
  const clock = (ms) => {
    const s = Math.max(0, Math.ceil(ms / 1000));
    const pad = (n) => String(n).padStart(2, '0');
    return s >= 3600 ? `${Math.floor(s / 3600)}:${pad(Math.floor(s / 60) % 60)}:${pad(s % 60)}` : `${Math.floor(s / 60)}:${pad(s % 60)}`;
  };

  function syncTimers(list) {
    timers = list.map((t) => {
      const end = Date.now() + t.remaining * 1000;
      const known = timers.find((x) => x.id === t.id);
      if (t.remaining > 0) silenced.delete(t.id); // allungato da qualcun altro
      // Il ritardo della rete sposterebbe il conto di qualche decimo a ogni aggiornamento.
      return { id: t.id, name: t.name, end: known && Math.abs(known.end - end) < 1500 ? known.end : end };
    }).filter((t) => !silenced.has(t.id));
    for (const id of silenced) if (!list.some((t) => t.id === id)) silenced.delete(id);
    drawTimers();
  }

  async function stop(timer) {
    silenced.add(timer.id);
    timers = timers.filter((t) => t !== timer);
    drawTimers();
    await send('ferma', { id: timer.id });
  }

  async function extend(timer, seconds) {
    if (await send('allunga', { id: timer.id, secondi: seconds })) silenced.delete(timer.id);
  }

  // Suono: tre note e una pausa. Il browser lo permette solo dopo un tocco sulla pagina.
  let audio = null;
  let lastRing = 0;
  function unlockAudio() {
    const Context = window.AudioContext || window.webkitAudioContext;
    if (!Context) return;
    audio = audio || new Context();
    if (audio.state !== 'running') audio.resume().then(tick).catch(() => {});
  }
  document.addEventListener('pointerdown', unlockAudio);
  document.addEventListener('keydown', unlockAudio);

  function ring() {
    if (!audio || audio.state !== 'running' || Date.now() - lastRing < 3000) return;
    lastRing = Date.now();
    [0, 0.25, 0.5].forEach((delay, i) => {
      const at = audio.currentTime + delay;
      const tone = audio.createOscillator();
      const volume = audio.createGain();
      tone.type = 'triangle';
      tone.frequency.value = [880, 1109, 1319][i];
      volume.gain.setValueAtTime(0.0001, at);
      volume.gain.exponentialRampToValueAtTime(0.8, at + 0.02);
      volume.gain.exponentialRampToValueAtTime(0.0001, at + 0.22);
      tone.connect(volume).connect(audio.destination);
      tone.start(at);
      tone.stop(at + 0.24);
    });
  }

  const timerBox = el('div', 'cucina-timers');
  const quick = el('div', 'cucina-quick');
  [1, 3, 5, 10, 15, 30].forEach((minutes) => {
    quick.append(btn(`${minutes}′`, () => { send('avvia', { secondi: minutes * 60, nome: nameInput.value }); nameInput.value = ''; }));
  });
  const custom = el('form', 'cucina-form');
  custom.autocomplete = 'off';
  const nameInput = el('input');
  nameInput.maxLength = 40;
  nameInput.placeholder = 'Nome (es. pasta)';
  nameInput.setAttribute('aria-label', 'Nome del timer');
  const minutesInput = el('input', 'cucina-minutes');
  Object.assign(minutesInput, { type: 'number', min: 1, max: 1440, inputMode: 'numeric', placeholder: 'min' });
  minutesInput.setAttribute('aria-label', 'Minuti');
  const go = el('button', '', 'Avvia');
  go.type = 'submit';
  custom.append(nameInput, minutesInput, go);
  custom.addEventListener('submit', async (event) => {
    event.preventDefault();
    const minutes = Number(minutesInput.value);
    if (!minutes) { minutesInput.focus(); return; }
    if (await send('avvia', { secondi: Math.round(minutes * 60), nome: nameInput.value })) { nameInput.value = ''; minutesInput.value = ''; }
  });

  // Barra sempre visibile, anche sopra una ricetta di Cookidoo; avviso a tutto schermo quando scade.
  const bar = el('div', 'cucina-bar');
  const alarm = el('div', 'cucina-alarm');
  alarm.setAttribute('role', 'alertdialog');
  alarm.setAttribute('aria-label', 'Timer scaduto');
  bar.hidden = true;
  alarm.hidden = true;
  document.body.append(bar, alarm);
  let clocks = []; // [timer, elemento con il conto]
  let drawnRinging = '';

  function drawTimers() {
    clocks = [];
    const face = (timer) => {
      const node = el('b', 'cucina-clock');
      clocks.push([timer, node]);
      return node;
    };
    const active = timers.filter((t) => left(t) > 0).sort((a, b) => a.end - b.end);
    const ringing = timers.filter((t) => left(t) <= 0);
    drawnRinging = ringing.map((t) => t.id).join();
    timerBox.replaceChildren(...active.map((timer) => {
      const row = el('div', 'cucina-timer');
      row.append(el('span', '', timer.name || 'Timer'), face(timer), btn('+1′', () => extend(timer, 60)), btn('Ferma', () => stop(timer)));
      return row;
    }));
    bar.replaceChildren(...active.slice(0, 3).map((timer) => {
      const chip = el('span', 'cucina-chip');
      chip.append(el('span', '', timer.name || 'Timer'), face(timer));
      return chip;
    }));
    if (active.length > 3) bar.append(el('span', 'cucina-chip', `+${active.length - 3}`));
    if (active.length && !(audio && audio.state === 'running')) bar.append(el('span', 'cucina-chip mute', 'Tocca lo schermo per attivare il suono'));
    bar.hidden = !active.length;
    alarm.replaceChildren(...ringing.map((timer) => {
      const box = el('div', 'cucina-ring');
      const actions = el('div', 'cucina-ring-actions');
      actions.append(btn('Ferma', () => stop(timer), 'main'), btn('+1 minuto', () => extend(timer, 60)), btn('+5 minuti', () => extend(timer, 300)));
      box.append(el('p', 'cucina-ring-name', timer.name || 'Timer'), el('p', 'cucina-ring-text', 'Tempo scaduto'), actions);
      return box;
    }));
    alarm.hidden = !ringing.length;
    busy(timers.length > 0, 'timer');
    tick();
  }

  function tick() {
    if (timers.filter((t) => left(t) <= 0).map((t) => t.id).join() !== drawnRinging) { drawTimers(); return; }
    if (audio && audio.state === 'running') bar.querySelectorAll('.mute').forEach((node) => node.remove());
    clocks.forEach(([timer, node]) => { node.textContent = clock(left(timer)); });
    if (timers.some((t) => left(t) <= 0 && left(t) > -RING_MS)) ring();
    drawTile();
  }
  setInterval(() => { if (timers.length) tick(); }, 250);

  function drawTile() {
    const next = [...timers].sort((a, b) => a.end - b.end)[0];
    const text = [next ? `${next.name || 'Timer'} ${clock(left(next))}` : 'Nessun timer',
      `Spesa: ${shopping.length || 'niente da comprare'}`].join('\n');
    if (view.tile.textContent !== text) view.tile.textContent = text;
  }

  // --- Schermo acceso anche senza timer, per seguire una ricetta ---
  let awakeTimeout = null;
  const awake = btn('', () => setAwake(!awakeTimeout), 'cucina-awake');
  function setAwake(on) {
    clearTimeout(awakeTimeout);
    awakeTimeout = on ? setTimeout(() => setAwake(false), AWAKE_MS) : null;
    busy(on, 'cucina');
    awake.setAttribute('aria-pressed', String(on));
    awake.textContent = on ? 'Schermo acceso: sì (per 3 ore)' : 'Tieni acceso lo schermo';
  }
  setAwake(false);

  // --- Domanda di Jarvis ("Aggiungo il latte alla lista?"): si risponde a voce o qui ---
  const question = el('div', 'cucina-question');
  question.hidden = true;
  document.body.append(question);
  function drawQuestion(q) {
    question.hidden = !q;
    if (!q) return;
    question.replaceChildren(el('p', '', q.text), btn('Sì', () => send('rispondi', { id: q.id, si: true }), 'main'),
      btn('No', () => send('rispondi', { id: q.id, si: false })));
  }
  document.addEventListener('jarvis:dispensa-tolto', (event) => send('proponi', { nome: event.detail }));

  // --- Lista della spesa ---
  const shopTitle = el('h3', '', 'Lista della spesa');
  const shopList = el('ul', 'list cucina-shop');
  const shopForm = el('form', 'cucina-form');
  shopForm.autocomplete = 'off';
  const shopInput = el('input');
  shopInput.maxLength = 200;
  shopInput.placeholder = 'Aggiungi alla lista…';
  shopInput.setAttribute('aria-label', 'Aggiungi alla lista della spesa');
  const shopAdd = el('button', '', '+');
  shopAdd.type = 'submit';
  shopForm.append(shopInput, shopAdd);
  shopForm.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (shopInput.value.trim() && await send('aggiungi', { testo: shopInput.value })) shopInput.value = '';
  });
  let clearArmed = null;
  const clear = btn('Svuota la lista', () => {
    if (!clearArmed) {
      clear.textContent = 'Tocca ancora per svuotare';
      clear.classList.add('armed');
      clearArmed = setTimeout(disarm, 4000);
      return;
    }
    disarm();
    send('svuota');
  });
  function disarm() {
    clearTimeout(clearArmed);
    clearArmed = null;
    clear.textContent = 'Svuota la lista';
    clear.classList.remove('armed');
  }

  let places = [];
  let open = ''; // la voce toccata, che mostra dove metterla
  function drawShopping() {
    shopTitle.textContent = `Lista della spesa · ${shopping.length}`;
    clear.hidden = !shopping.length;
    if (!shopping.includes(open)) open = '';
    shopList.replaceChildren(...shopping.map((name) => {
      const li = el('li');
      li.append(btn(name, () => { open = open === name ? '' : name; drawShopping(); }, open === name ? 'open' : ''));
      if (open === name) {
        const row = el('div', 'cucina-places');
        if (places.length) row.append(el('span', 'dim small', 'Comprato, va in:'));
        places.forEach((place) => row.append(btn(place.label, () => send('comprato', { nome: name, posto: place.id }))));
        row.append(btn(places.length ? 'Solo togli' : 'Togli', () => send('togli', { nome: name })));
        li.append(row);
      }
      return li;
    }));
    if (!shopping.length) shopList.append(el('li', 'dim', 'Niente da comprare'));
  }

  const body = el('div', 'cucina');
  body.append(el('h3', '', 'Timer'), timerBox, quick, custom, awake, shopTitle, shopForm, shopList, clear);
  view.panel.append(body);

  let lastShop = '';
  function render(data) {
    if (!data || data.error) {
      view.tile.textContent = 'Non disponibile';
      return;
    }
    shopping = data.shopping;
    places = data.places;
    const now = JSON.stringify([shopping, places]);
    if (now !== lastShop) { lastShop = now; drawShopping(); }
    drawQuestion(data.question);
    syncTimers(data.timers);
    drawTile();
  }
  onStatus((s) => render(s.modules && s.modules.cucina));
})();
