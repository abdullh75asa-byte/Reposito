const $ = (id) => document.getElementById(id);

function post(name, body) {
    return fetch(`https://${GetParentResourceName()}/${name}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json; charset=UTF-8' },
        body: JSON.stringify(body || {})
    });
}

function esc(s) {
    return String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function money(n) { return '$' + (Number(n) || 0).toLocaleString('en-US'); }

// ============================================================================
//  الحالة
// ============================================================================
let L = null;               // آخر بيانات وصلت من السيرفر
let mode = 'battle';        // الوضع المختار قبل إنشاء الفعالية
let hostPlays = false;
let b2bType = 'MT';        // MT | OL
let b2bTimer = null;
let b2bOpen = false;       // دعوات للكل
let b2bBoxMode = 'replace'; // add | replace
let replacingId = null;    // المتقاتل اللي الأدمن يبي يستبدله
let pendingHosts = [];      // co-hosts مختارين قبل الإنشاء: { id, name }
let nearbyOpen = false;

const MODE_LABEL = { battle: 'Battle Royale', deathmatch: 'Deathmatch', b2b: 'Back to Back' };

// ============================================================================
//  رسائل من اللعبة
// ============================================================================
window.addEventListener('message', function (event) {
    const item = event.data;

    switch (item.action) {
        case 'openLobby':
            $('players-container').classList.add('hidden');
            $('lobby').classList.remove('hidden');
            L = item.data;
            if (L.event) mode = L.event.mode;
            render();
            break;

        case 'lobbyUpdate':
            L = item.data;
            render();
            break;

        case 'lookupResult':
            onLookup(item.result);
            break;

        case 'nearbyResult':
            renderNearby(item.list || []);
            break;

        case 'showNotification': {
            const dm = item.eventType === 'deathmatch';
            const box = $('notification-container');
            box.classList.toggle('deathmatch', dm);
            $('display-title').innerText = dm ? 'DEATHMATCH EVENT' : (item.eventType === 'b2b' ? 'BACK TO BACK EVENT' : 'BATTLE ROYALE EVENT');
            $('display-name').innerText = item.name + ' (' + item.max + ' لاعب)' + (item.money > 0 ? ' | الجائزة: ' + money(item.money) : '');
            box.classList.remove('hidden');
            break;
        }
        case 'hideNotification':
            $('notification-container').classList.add('hidden');
            break;

        case 'fightCountdown': {
            const ov = $('fight-overlay');
            ov.classList.remove('hidden', 'go');
            $('fight-number').innerText = item.seconds;
            break;
        }
        case 'fightStart': {
            const ov = $('fight-overlay');
            ov.classList.remove('hidden');
            ov.classList.add('go');
            $('fight-number').innerText = 'FIGHT!';
            setTimeout(function () { ov.classList.add('hidden'); ov.classList.remove('go'); }, 2000);
            break;
        }
        case 'hideFight':
            $('fight-overlay').classList.add('hidden');
            $('b2b-overlay').classList.add('hidden');
            break;

        case 'storm':
            $('storm-overlay').classList.toggle('hidden', !item.on);
            break;

        case 'dmHud':    onDmHud(item.data); break;
        case 'dmZone':   onDmZone(item.meters); break;
        case 'dmEnd':    onDmEnd(item.data); break;
        case 'results':  onResults(item.data); break;
        case 'killFeed': onKillFeed(item.data); break;
        case 'hudOff':   hudOff(); break;

        case 'b2bCall': {
            const ov = $('b2b-overlay');
            const el = $('b2b-call');
            clearTimeout(b2bTimer);
            $('fight-overlay').classList.add('hidden');
            el.innerText = item.label;
            el.classList.remove('pop', 'last');
            void el.offsetWidth; // يعيد تشغيل الانميشن
            el.classList.add('pop');
            el.classList.toggle('last', !!item.last);
            ov.classList.remove('hidden');
            if (item.last) b2bTimer = setTimeout(function () { ov.classList.add('hidden'); }, 1500);
            break;
        }

        case 'eventStatus':
            renderBadges(item);
            break;

        case 'showCustomAlert':
            createCustomAlert(item.type, item.text);
            break;

        case 'openPlayersPanel':
            $('lobby').classList.add('hidden');
            $('players-container').classList.remove('hidden');
            allPlayersData = item.players || [];
            renderPlayersList(allPlayersData);
            break;

        case 'updatePlayersPanel':
            allPlayersData = item.players || [];
            renderPlayersList(allPlayersData, $('players-search').value);
            break;
    }
});

// ============================================================================
//  الرسم
// ============================================================================
function render() {
    if (!L) return;
    const active = L.active;
    const ev = L.event;
    if (active) pendingHosts = [];

    $('online-count').innerText = L.online + ' players online';

    // التبويبات
    const shownMode = active ? ev.mode : mode;
    document.querySelectorAll('.mode-tab').forEach(b => {
        b.classList.toggle('active', b.dataset.mode === shownMode);
        b.disabled = active && b.dataset.mode !== shownMode;
    });

    // نموذج الإنشاء
    const isDM = shownMode === 'deathmatch';
    const isB2B = shownMode === 'b2b';
    $('killlimit-wrap').classList.toggle('hidden', !isDM);
    $('duration-wrap').classList.toggle('hidden', !isDM);
    $('zone-shrink').classList.remove('hidden');
    $('fightin-wrap').classList.toggle('hidden', isDM || isB2B);
    $('b2b-wrap').classList.toggle('hidden', !isB2B);
    $('zone-card').classList.toggle('hidden', isB2B);
    $('host-plays-row').classList.toggle('hidden', isB2B);
    $('b2b-open-switch').classList.toggle('on', active ? !!ev.openJoin : b2bOpen);
    $('b2b-open-sub').innerText = (active ? !!ev.openJoin : b2bOpen)
        ? 'On: everyone gets an invitation (F5) for the free slots.'
        : 'Off: only players you add by ID can enter.';
    $('b2b-p1').disabled = active;
    $('b2b-p2').disabled = active;
    $('b2b-hint').innerText = 'You pick MT or OL with the buttons once the event is created.';
    $('zone-hint').innerText = isDM
        ? 'The zone shrinks during the match (shrink time is capped at the duration) and respawns move closer to the center as it shrinks. Shrink time 0 = fixed zone. Radius 0 = no limit.'
        : 'The zone shrinks from the radius to the final radius after combat starts. Shrink time 0 = fixed zone.';
    $('event-name').placeholder = isB2B ? 'Back to Back' : (isDM ? 'Friday Deathmatch' : 'Friday Battle Royale');
    $('rule-text').innerText = isB2B
        ? 'Last fighter standing wins. Death removes the player.'
        : isDM
            ? 'Players respawn until the time ends. When time is up the event ends and the player with the most kills wins.'
            : 'Last player standing wins. Death removes the player.';
    $('host-plays-sub').innerText = hostPlays
        ? 'On: you fight as a regular player and can be eliminated.'
        : 'Off: you organize without fighting or being hurt.';
    $('host-plays-switch').classList.toggle('on', hostPlays);
    $('budget-text').innerText = money(L.budget.remaining) + ' left in the budget · ' + money(L.budget.max) + ' max per event';

    const btn = $('btn-setup');
    btn.disabled = active;
    btn.innerText = active ? 'Event in progress' : 'Set up ' + MODE_LABEL[shownMode];
    ['event-name', 'event-max', 'event-duration', 'event-killlimit', 'event-fightin', 'event-prize', 'zone-radius', 'zone-final', 'zone-time'].forEach(id => $(id).disabled = active);

    renderStatus();
    renderTiles();
    renderHosts();
}

function renderStatus() {
    const ev = L.event;
    const badge = $('state-badge');
    const live = $('status-live');

    if (!L.active) {
        badge.className = 'state-badge';
        badge.innerText = 'Idle';
        $('status-title').innerText = 'NO EVENT ACTIVE';
        $('status-desc').style.display = '';
        $('status-desc').innerText = 'Pick a mode, stand where the event should spawn, and press Set up event. Everyone online receives an invitation and combat stays locked until you start.';
        live.classList.add('hidden');
        return;
    }

    const isB2BEvent = ev.mode === 'b2b';
    const stateName = { lobby: 'Lobby', countdown: 'Starting', live: 'Live', ended: 'Ended' }[ev.state] || ev.state;
    badge.className = 'state-badge st-' + ev.state;
    badge.innerText = stateName;
    $('status-title').innerText = ev.name;
    $('status-desc').style.display = '';
    $('status-desc').innerText = {
        lobby: isB2BEvent ? 'Waiting for fighters. Press MT or OL to start the G calls.' : 'Waiting for players. Combat stays locked until you press Start.',
        countdown: 'Combat unlocks when the countdown ends.',
        live: isB2BEvent ? 'The event is live. Press MT or OL to run the G calls again.' : (ev.mode === 'deathmatch' ? 'The event is live. It ends when the timer reaches zero. Restart resets kills, timer and zone.' : 'The event is live.'),
        ended: 'Time is up. Showing the results, the event closes in a few seconds.'
    }[ev.state];

    live.classList.remove('hidden');
    $('chip-players').innerText = ev.current + '/' + ev.max;
    $('chip-mode').innerText = MODE_LABEL[ev.mode] + (ev.mode === 'b2b' && ev.state !== 'lobby' && ev.b2bType ? ' · ' + ev.b2bType : '');
    $('chip-prize').innerText = ev.prize > 0 ? money(ev.prize) : '—';

    const start = $('btn-start');
    const dmLive = (ev.mode === 'deathmatch' && ev.state === 'live');
    start.style.display = ((ev.state === 'lobby' && !isB2BEvent) || dmLive) ? '' : 'none';
    if (!dmLive) { start.dataset.confirm = ''; }
    start.innerText = dmLive ? (start.dataset.confirm === '1' ? 'Click again to confirm' : 'Restart event') : 'Start event';
    const canCall = (isB2BEvent && (ev.state === 'lobby' || ev.state === 'live')) || (ev.mode === 'battle' && ev.state === 'lobby');
    $('b2b-start-row').classList.toggle('hidden', !canCall);
    $('b2b-start-hint').style.display = canCall ? '' : 'none';
    $('b2b-start-hint').innerText = (ev.mode === 'battle' ? 'Start event = Fight in countdown. Or start with G calls instead — ' : '') +
        'MT: G1 → 2.5s → G2, then shooting opens. OL: G1 → G2 → G3 (2.5s each), then shooting opens.';
    start.parentElement.classList.toggle('single', ev.state !== 'lobby');

    // صندوق الاستبدال (باك تو باك)
    const isB2B = ev.mode === 'b2b';
    const target = isB2B ? ev.players.find(p => p.id === replacingId) : null;
    if (!target) replacingId = null;
    const needFighters = isB2B && ev.players.length < ev.max;
    b2bBoxMode = needFighters ? 'add' : 'replace';
    $('b2b-replace').classList.toggle('hidden', !(needFighters || target));
    $('b2b-replace-ok').innerText = needFighters ? 'Add' : 'Replace';
    if (needFighters) {
        $('b2b-replace-label').innerText = 'Add a fighter (' + ev.players.length + '/' + ev.max + ') — enter player ID:';
    } else if (target) {
        $('b2b-replace-label').innerText = 'Replace [' + target.id + '] ' + target.name + ' with:';
    }

    $('fire-bulk').classList.toggle('hidden', ev.mode === 'deathmatch' || !ev.players.length);
    const list = $('player-list');
    if (!ev.players.length) {
        list.innerHTML = '<div class="mini-empty">No players joined yet</div>';
    } else {
        list.innerHTML = ev.players.map(p => `
            <div class="mini-row">
                <span>[${p.id}] ${esc(p.name)}</span>
                ${ev.mode === 'deathmatch' ? `<span class="kills">${p.kills} kills</span>` : ''}
                ${ev.mode !== 'deathmatch' ? `<button class="btn-fire ${p.canFire ? 'on' : 'off'}" data-fire="${p.id}" data-state="${p.canFire ? 1 : 0}">${p.canFire ? 'Fire ✓' : 'No fire ✕'}</button>` : ''}
                ${ev.mode === 'b2b' ? `<button class="btn-replace" data-replace="${p.id}">Replace</button>` : ''}
                <button class="btn-kick" data-kick="${p.id}">Kick</button>
            </div>`).join('');
    }
}

function renderTiles() {
    const ev = L.event;
    const active = L.active;
    const setTile = (tileId, subId, titleId, onLabel, offLabel, isOn, onTitle, offTitle) => {
        const t = $(tileId);
        t.classList.toggle('disabled', !active);
        t.classList.toggle('on', active && isOn);
        if (titleId) $(titleId).innerText = active && isOn ? onTitle : offTitle;
        $(subId).innerText = !active ? 'Set up an event first' : (isOn ? onLabel : offLabel);
    };
    setTile('tile-mute', 'tile-mute-sub', 'tile-mute-title', 'Everyone is muted · tap to release', 'Silence everyone in the event', active && ev.muteAll, 'UNMUTE ALL', 'MUTE ALL');
    setTile('tile-freeze', 'tile-freeze-sub', 'tile-freeze-title', 'Everyone is frozen · tap to release', 'Freeze everyone in place', active && ev.freezeAll, 'UNFREEZE ALL', 'FREEZE ALL');
    setTile('tile-bring', 'tile-bring-sub', null, '', 'Pull everyone to you', false, '', '');
}

function renderHosts() {
    const ev = L.event;
    const max = L.maxHosts;
    let rows = '';
    let coCount = 0;

    if (L.active) {
        ev.hosts.forEach(h => {
            if (h.main) {
                rows += `<div class="host-row"><span>${esc(h.name)} [${h.id}]</span><span class="host-tag">HOST</span></div>`;
            } else {
                coCount++;
                rows += `<div class="host-row co"><span>${esc(h.name)} [${h.id}]</span>
                    <span class="host-right"><span class="host-tag">CO-HOST</span><button class="host-remove" data-remove-host="${h.id}">✕</button></span></div>`;
            }
        });
    } else {
        rows += `<div class="host-row"><span>${esc(L.me.name)} [${L.me.id}]</span><span class="host-tag">HOST</span></div>`;
        pendingHosts.forEach(h => {
            coCount++;
            rows += `<div class="host-row co"><span>${esc(h.name)} [${h.id}]</span>
                <span class="host-right"><span class="host-tag">CO-HOST</span><button class="host-remove" data-remove-pending="${h.id}">✕</button></span></div>`;
        });
    }
    $('hosts-list').innerHTML = rows;
    $('hosts-sub').innerText = coCount + ' of ' + max + ' co-hosts picked · ' + (L.active
        ? 'organizers can talk, move and are never hurt.'
        : 'they join as organizers the moment you set up the event.');
}

function renderNearby(list) {
    const box = $('nearby-list');
    const taken = new Set(pendingHosts.map(h => h.id));
    if (L && L.active) L.event.hosts.forEach(h => taken.add(h.id));
    const avail = list.filter(p => !taken.has(p.id));
    if (!avail.length) {
        box.innerHTML = '<div class="mini-empty" style="width:100%">No players nearby</div>';
    } else {
        box.innerHTML = avail.map(p => `<button class="nearby-chip" data-nearby="${p.id}" data-name="${esc(p.name)}">${esc(p.name)} [${p.id}]<small>${p.dist}m</small></button>`).join('');
    }
    box.classList.remove('hidden');
    nearbyOpen = true;
}

function renderBadges(s) {
    const show = (id, v) => $(id).classList.toggle('hidden', !v);
    show('badge-host', s.inEvent && s.host);
    show('badge-muted', s.inEvent && s.muted);
    show('badge-frozen', s.inEvent && s.frozen);
    show('badge-locked', s.inEvent && s.locked && !s.host);
    $('status-badges').classList.toggle('hidden', !(s.inEvent && (s.host || s.muted || s.frozen || s.locked)));
}

// ============================================================================
//  الأحداث (الأزرار)
// ============================================================================
document.querySelectorAll('.mode-tab').forEach(btn => {
    btn.addEventListener('click', function () {
        if (L && L.active) return;
        mode = btn.dataset.mode;
        render();
    });
});

$('b2b-open-row').addEventListener('click', function () {
    if (L && L.active) return;
    b2bOpen = !b2bOpen;
    render();
});

$('host-plays-row').addEventListener('click', function () {
    if (L && L.active) return;
    hostPlays = !hostPlays;
    render();
});

$('btn-setup').addEventListener('click', function () {
    if (!L || L.active) return;
    const prize = Math.max(0, parseInt($('event-prize').value) || 0);
    if (prize > L.budget.max) return createCustomAlert('error', 'أقصى جائزة للفعالية ' + money(L.budget.max));
    if (prize > L.budget.remaining) return createCustomAlert('error', 'الميزانية المتبقية ما تكفي');

    const max = parseInt($('event-max').value) || 32;
    let p1 = 0, p2 = 0;
    if (mode === 'b2b') {
        p1 = parseInt($('b2b-p1').value) || 0;
        p2 = parseInt($('b2b-p2').value) || 0;
        if (p1 && p1 === p2) return createCustomAlert('error', 'لازم يكون اللاعبين مختلفين');
        if (pendingHosts.some(h => (p1 && h.id === p1) || (p2 && h.id === p2))) return createCustomAlert('error', 'المتقاتل ما يكون منظم');
    }
    if (max < 2) return createCustomAlert('error', 'أقل عدد لاعبين 2');

    post('setupEvent', {
        mode: mode,
        name: $('event-name').value.trim(),
        max: max,
        prize: prize,
        hostPlays: hostPlays,
        p1: p1,
        p2: p2,
        b2bType: b2bType,
        openJoin: b2bOpen,
        killLimit: Math.max(0, parseInt($('event-killlimit').value) || 0),
        duration: Math.max(1, parseInt($('event-duration').value) || L.defaults.duration || 10),
        fightIn: Math.max(0, parseInt($('event-fightin').value) || 0),
        zone: {
            radius: parseInt($('zone-radius').value) || 0,
            finalRadius: parseInt($('zone-final').value) || 0,
            time: parseInt($('zone-time').value) || 0
        },
        hosts: pendingHosts.map(h => h.id)
    });
    $('event-name').value = '';
    $('event-prize').value = '';
    $('b2b-p1').value = '';
    $('b2b-p2').value = '';
});

$('btn-start').addEventListener('click', function () {
    const btn = this;
    // ريستارت الديثماتش اللايف: ضغطتين للتأكيد
    if (btn.innerText === 'Restart event') {
        btn.dataset.confirm = '1';
        btn.innerText = 'Click again to confirm';
        setTimeout(() => { if (btn.dataset.confirm === '1') { btn.dataset.confirm = ''; btn.innerText = 'Restart event'; } }, 3000);
        return;
    }
    btn.dataset.confirm = '';
    post('startEvent');
});
$('btn-end').addEventListener('click', () => post('endEvent'));

$('tile-mute').addEventListener('click', function () {
    if (!L || !L.active) return;
    post('setMute', { state: !L.event.muteAll });
});
$('tile-freeze').addEventListener('click', function () {
    if (!L || !L.active) return;
    post('setFreeze', { state: !L.event.freezeAll });
});
$('tile-bring').addEventListener('click', function () {
    if (!L || !L.active) return;
    post('bringAll');
});

// kick + إزالة هوست (event delegation)
document.addEventListener('click', function (e) {
    const t = e.target;
    if (t.dataset.b2bstart) post('startEvent', { type: t.dataset.b2bstart });
    if (t.dataset.fire) post('setCanFire', { id: Number(t.dataset.fire), state: t.dataset.state !== '1' });
    if (t.dataset.fireall) post('setAllCanFire', { state: t.dataset.fireall === '1' });
    if (t.dataset.kick) post('kickPlayer', { id: Number(t.dataset.kick) });
    if (t.dataset.replace) {
        replacingId = Number(t.dataset.replace);
        renderStatus();
        $('b2b-replace-id').focus();
    }
    if (t.dataset.removeHost) post('removeHost', { id: Number(t.dataset.removeHost) });
    if (t.dataset.removePending) {
        pendingHosts = pendingHosts.filter(h => h.id !== Number(t.dataset.removePending));
        render();
    }
    const chip = t.closest && t.closest('.nearby-chip');
    if (chip) addHostById(Number(chip.dataset.nearby), chip.dataset.name);
});

$('b2b-replace-ok').addEventListener('click', function () {
    const newId = parseInt($('b2b-replace-id').value);
    if (!newId) return createCustomAlert('error', 'اكتب ID اللاعب');
    if (b2bBoxMode === 'add') {
        post('addFighter', { id: newId });
        $('b2b-replace-id').value = '';
        return;
    }
    if (!replacingId) return;
    post('replaceFighter', { oldId: replacingId, newId: newId });
    $('b2b-replace-id').value = '';
    replacingId = null;
    $('b2b-replace').classList.add('hidden');
});
$('b2b-replace-id').addEventListener('keydown', function (e) {
    if (e.key === 'Enter') $('b2b-replace-ok').click();
});
$('b2b-replace-cancel').addEventListener('click', function () {
    replacingId = null;
    $('b2b-replace-id').value = '';
    if (b2bBoxMode === 'replace') $('b2b-replace').classList.add('hidden');
});

// إضافة co-host
function hostCount() {
    return L.active ? L.event.hosts.filter(h => !h.main).length : pendingHosts.length;
}

function addHostById(id, knownName) {
    if (!L || !id) return;
    if (id === L.me.id) return createCustomAlert('error', 'أنت المنظم الرئيسي أصلاً');
    if (hostCount() >= L.maxHosts) return createCustomAlert('error', 'وصلت للحد الأقصى من المنظمين');
    const dup = L.active ? L.event.hosts.some(h => h.id === id) : pendingHosts.some(h => h.id === id);
    if (dup) return createCustomAlert('error', 'اللاعب مضاف أصلاً');

    if (L.active) {
        post('addHost', { id: id });
    } else if (knownName) {
        pendingHosts.push({ id: id, name: knownName });
        render();
        renderNearbyRefresh();
    } else {
        post('lookupPlayer', { id: id });
    }
}

function renderNearbyRefresh() {
    // نشيل اللي انضاف من قائمة Nearby
    document.querySelectorAll('.nearby-chip').forEach(c => {
        if (pendingHosts.some(h => h.id === Number(c.dataset.nearby))) c.remove();
    });
}

function onLookup(res) {
    if (!res || !res.ok) return createCustomAlert('error', 'اللاعب غير متصل بالسيرفر');
    if (L && !L.active && !pendingHosts.some(h => h.id === res.id)) {
        pendingHosts.push({ id: res.id, name: res.name });
        render();
    }
}

$('btn-host-add').addEventListener('click', function () {
    const id = parseInt($('host-id').value);
    if (!id) return;
    addHostById(id);
    $('host-id').value = '';
});
$('host-id').addEventListener('keydown', function (e) {
    if (e.key === 'Enter') $('btn-host-add').click();
});

$('btn-host-nearby').addEventListener('click', function () {
    if (nearbyOpen) {
        $('nearby-list').classList.add('hidden');
        nearbyOpen = false;
        return;
    }
    post('nearby');
});

// ============================================================================
//  لوحة الصلاحيات (/events manager)
// ============================================================================
let allPlayersData = [];

function renderPlayersList(players, filter) {
    const listEl = $('players-list');
    filter = (filter || '').trim().toLowerCase();

    let filtered = players;
    if (filter !== '') {
        filtered = players.filter(p => p.name.toLowerCase().includes(filter) || String(p.id).includes(filter));
    }
    if (!filtered || filtered.length === 0) {
        listEl.innerHTML = '<div class="mini-empty">لا يوجد لاعبين متصلين حالياً</div>';
        return;
    }
    listEl.innerHTML = filtered.map(p => p.hasAccess
        ? `<div class="mini-row access-granted">
               <span>[${p.id}] ${esc(p.name)} <span class="tag-access">✔ لديه صلاحية</span></span>
               <button class="btn-revoke" onclick="toggleAccess(${p.id}, false)">سحب الصلاحية</button>
           </div>`
        : `<div class="mini-row">
               <span>[${p.id}] ${esc(p.name)}</span>
               <button class="btn-grant" onclick="toggleAccess(${p.id}, true)">منح صلاحية ✅</button>
           </div>`).join('');
}

window.toggleAccess = function (playerId, grant) {
    post('togglePlayerAccess', { id: playerId, grant: grant });
};

$('players-search').addEventListener('input', e => renderPlayersList(allPlayersData, e.target.value));
$('btn-refresh-players').addEventListener('click', () => post('refreshPlayers'));
$('btn-close-players-x').addEventListener('click', closeAll);

// ============================================================================
//  إشعارات سريعة + إغلاق
// ============================================================================
function createCustomAlert(type, text) {
    const wrapper = $('alert-wrapper');
    if (!wrapper) return;
    const el = document.createElement('div');
    el.className = 'custom-alert ' + type;
    el.innerText = text;
    wrapper.appendChild(el);
    setTimeout(() => {
        el.classList.add('hide');
        setTimeout(() => el.remove(), 300);
    }, 4000);
}

$('btn-close').addEventListener('click', closeAll);

window.addEventListener('keydown', function (e) {
    if (e.key === 'Escape') closeAll();
});

function closeAll() {
    post('closeMenu');
    $('lobby').classList.add('hidden');
    $('players-container').classList.add('hidden');
    $('nearby-list').classList.add('hidden');
    nearbyOpen = false;
}


// ============================================================================
//  Deathmatch HUD  |  كيل فيد  |  المتصدرين  |  شاشة النهاية
// ============================================================================
function fmtTime(sec) {
    sec = Math.max(0, Math.floor(sec));
    return String(Math.floor(sec / 60)).padStart(2, '0') + ':' + String(sec % 60).padStart(2, '0');
}

function showHud() {
    $('dm-hud').classList.remove('hidden');
    $('dm-right').classList.remove('hidden');
    document.body.classList.add('hud-on');
}

function hudOff() {
    stopHudTick();
    $('dm-hud').classList.add('hidden');
    $('dm-right').classList.add('hidden');
    $('leaders').classList.add('hidden');
    $('dm-end').classList.add('hidden');
    $('dm-hud').classList.remove('br');
    $('killfeed').replaceChildren();
    document.body.classList.remove('hud-on');
}

function renderRows(box, leaders, myName) {
    box.replaceChildren();
    leaders.forEach((l, i) => {
        const row = document.createElement('div');
        row.className = 'ld-row r' + (i + 1) + (myName && l.name === myName ? ' me' : '');
        const rk = document.createElement('span'); rk.className = 'rk'; rk.textContent = i + 1;
        const nm = document.createElement('span'); nm.className = 'nm'; nm.textContent = l.name;
        const kl = document.createElement('span'); kl.className = 'kl'; kl.textContent = l.kills;
        row.append(rk, nm, kl);
        box.append(row);
    });
}

let hudTick = null, hudEndAt = 0, hudTotal = 0;
function stopHudTick() { if (hudTick) { clearInterval(hudTick); hudTick = null; } }
function paintTimer() {
    const left = Math.max(0, Math.ceil((hudEndAt - Date.now()) / 1000));
    const t = $('dm-timer');
    t.textContent = fmtTime(left);
    t.classList.toggle('low', left <= 30);
    $('dm-bar-fill').style.width = (hudTotal > 0 ? Math.max(0, Math.min(100, left / hudTotal * 100)) : 0) + '%';
    if (left <= 0) stopHudTick();
}

function onDmHud(d) {
    if (!d) return;
    showHud();
    $('dm-end').classList.add('hidden');
    const br = d.mode === 'battle';
    $('dm-hud').classList.toggle('br', br);
    $('dm-title').textContent = br ? 'BATTLE ROYALE' : 'DEATHMATCH';
    $('dm-players-lbl').textContent = br ? 'ALIVE' : 'PLAYERS';
    $('dm-kills').textContent = d.kills || 0;
    if (br) {
        // باتل رويال: LIVE + الأحياء / العدد الأصلي + القتلات (بدون تايمر ولا متصدرين)
        $('dm-players').textContent = (d.alive ?? 0) + ' / ' + (d.aliveTotal ?? d.alive ?? 0);
        $('leaders').classList.add('hidden');
        return;
    }
    // التايمر يتعدّ محلياً بالـ NUI (السيرفر يرسل مرة وحدة بس)
    stopHudTick();
    hudEndAt = Date.now() + d.left * 1000;
    hudTotal = d.total;
    paintTimer();
    if (d.running && d.left > 0) hudTick = setInterval(paintTimer, 1000);
    $('dm-players').textContent = d.players;
    const leaders = d.leaders || [];
    $('leaders').classList.toggle('hidden', leaders.length === 0);
    renderRows($('ld-rows'), leaders);
}

function onDmZone(m) {
    const box = $('dm-zone'), val = $('dm-zone-m');
    if (m === null || m === undefined) { val.textContent = '--'; box.classList.remove('out'); return; }
    box.classList.toggle('out', m < 0);
    val.textContent = m < 0 ? 'OUT ' + Math.abs(m) + 'M' : m + 'M';
}

function onKillFeed(d) {
    if (!d) return;
    showHud();
    const feed = $('killfeed');
    const el = document.createElement('div');
    el.className = 'kf' + (d.killerMe ? ' me-kill' : '') + (d.victimMe ? ' me-dead' : '');
    const mk = (cls, txt) => { const s = document.createElement('span'); s.className = cls; s.textContent = txt; return s; };
    if (d.died) el.append(mk('vi', d.victim), mk('tx', 'DIED'));
    else el.append(mk('by', d.killer), mk('tx', 'ELIMINATED'), mk('vi', d.victim));
    feed.prepend(el);
    while (feed.children.length > 5) feed.lastChild.remove();
    setTimeout(() => { el.classList.add('out'); setTimeout(() => el.remove(), 420); }, 6000);
}

function onDmEnd(d) {
    if (!d) return;
    const box = $('dm-end');
    $('end-winner').innerHTML = '';
    if (d.winner) {
        $('end-winner').append('WINNER ', Object.assign(document.createElement('b'), { textContent: d.winner }));
    } else {
        $('end-winner').textContent = 'NO WINNER';
    }
    renderRows($('end-rows'), d.leaders || []);
    box.classList.remove('hidden');
    $('dm-zone').classList.remove('out');
}


// ============================================================================
//  شاشة النتائج النهائية: كل اللي لعبوا (الترتيب / القتلات / المركز)
// ============================================================================
let resultsTimer = null;
function onResults(d) {
    if (!d) return;
    $('rs-mode').textContent = d.mode || '';
    $('rs-title').textContent = d.winner ? d.winner + ' WINS' : 'NO WINNER';
    $('rs-sub').textContent = (d.sub || '') + (d.prize ? ' · Prize: $' + Number(d.prize).toLocaleString('en-US') : '');
    const box = $('rs-rows');
    box.replaceChildren();
    const rows = d.rows || [];
    $('results').classList.toggle('compact', rows.length > 10);
    rows.forEach((r) => {
        const row = document.createElement('div');
        row.className = 'rs-row' + (r.place === 1 && d.winner ? ' win' : '') + (r.id === d.me ? ' me' : '');
        const mk = (cls, txt) => { const s = document.createElement('span'); s.className = cls; s.textContent = txt; return s; };
        row.append(mk('c-rk', '#' + r.place), mk('c-nm', r.name), mk('c-kl', r.kills),
            mk('c-pl', r.place === 1 && d.winner ? 'WIN' : '#' + r.place));
        box.append(row);
    });
    $('results').classList.remove('hidden');
    clearTimeout(resultsTimer);
    resultsTimer = setTimeout(() => $('results').classList.add('hidden'), (d.seconds || 12) * 1000);
}
