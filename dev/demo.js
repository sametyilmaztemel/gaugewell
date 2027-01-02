// Stands in for the app behind the panel.
{
const now = Date.now() / 1000, pad = (n) => String(n).padStart(2, "0"), day = (ago) => { const d = new Date(Date.now() - ago * 864e5); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; };
const t = (m) => ({ input: m * 900, output: m * 9000, cacheRead: m * 930000, cacheWrite: m * 60000, messages: m });
const empty = location.search.includes("empty");
const names = ["work@example.com", "me@example.com"], days = [];
for (let i = 119; i >= 0; i--) { if ((i * 7) % 11 > 2 || i === 0) days.push({ day: day(i), account: names[0], tokens: t((i * 37 + 121) % 210 + 20) }); if (i < 60 && (i % 3 || i === 0)) days.push({ day: day(i), account: names[1], tokens: t((i * 53 + 90) % 320) }); }
const plus = (a, b) => Object.fromEntries(Object.keys(a).map((k) => [k, a[k] + b[k]]));
const period = (count) => { const out = {}; for (const d of days) if (count === null || d.day > day(count)) { const a = out[d.account] ??= { tokens: t(0), models: {} }; a.tokens = plus(a.tokens, d.tokens); const part = (f) => Object.fromEntries(Object.entries(a.tokens).map(([k, v]) => [k, Math.round(v * f)])); a.models = { "claude-opus-5-6": part(0.71), "claude-sonnet-5-6": part(0.25), "claude-haiku-5-5": part(0.04) }; } return out; };
const windows = (a, b) => [{ title: "5 hours", used: a, resetsAt: now + 9000, duration: 18000 }, { title: "Week", used: b, resetsAt: now + 260000, duration: 604800 }];
const account = (id, kind, title, name, limits, more) => ({ id, kind, title, name, limits: limits && { plan: null, amounts: [], windows: [], readAt: now - 60, ...limits }, problem: null, needsLogin: false, existing: false, organization: null, usesKey: false, fast: [false, true, false], ...more });
const update = { checking: false, version: null, progress: null, installing: false, problem: null, isLatest: false };
if (location.search.includes("update")) update.version = "9.9.9";
// The limits read so far: none on the days when this computer was off.
const past = (account, kind, title, used) => ({ id: JSON.stringify([kind, account, null, title]), kind, account, part: null, partName: null, title, days: Object.fromEntries(Array.from({ length: 45 }, (_, i) => i).filter((i) => i % 13 !== 5).map((i) => [day(i), { used: used(i), at: now - i * 86400 - 3000 }])) });
const limitDays = empty ? [] : names.flatMap((name, n) => [past(name, "claude", "5 hours", (i) => [37, 64, 100, 0, 82, 91, 45, 12, 100, 58][(i + n * 3) % 10]), past(name, "claude", "Week", (i) => Math.min(100, 15 * (7 - (i + n) % 7)))]).concat(past("me@example.com", "codex", "Week", (i) => 12 * (7 - i % 7)), past("OpenCode Go", "opencodeGo", "Month", (i) => Math.max(54 - i, 0)));
let state = { limitDays, version: "0.2.0", update, system: "windows", server: null, desktop: null, autostart: false, now, today: day(0), scanning: false, scannedAt: now, problems: [], settings: { period: "today", chartDays: 14, showsChart: true, sortsByUse: false, chartLimit: "", names: {}, hidden: [], knowsTray: !empty, looksForUpdates: true, showsProviders: true, showsProfiles: true, menuBar: "today", syncsSsh: false, serverHost: "", typedEmails: {}, lastVersion: location.search.includes("new") ? "0.1.0" : "0.2.0" },
  summary: empty ? { periods: { today: {}, week: {}, month: {}, all: {} }, days: [] } : { periods: { today: period(1), week: period(7), month: period(30), all: period(null) }, days },
  linked: empty ? [] : [account("1", "claude", "Claude", names[0], { plan: "Max", windows: windows(37, 64) }, { existing: true }), account("2", "codex", "Codex", "me@example.com", { plan: "Plus", windows: windows(95, 7) }),
    account("3", "opencodeGo", "OpenCode Go", "OpenCode Go", { windows: [...windows(0, 0), { title: "Month", used: 54, resetsAt: now + 1e6, duration: 2678400 }] }, { usesKey: true, fast: [] }), account("4", "deepseek", "DeepSeek", "DeepSeek", { amounts: [{ title: "Balance", value: 4.2, currency: "USD" }] }, { usesKey: true, problem: "Could not reach DeepSeek" })] };
if (location.search.includes("mac") || location.search.includes("server")) {
  state.system = "macos";
  const profile = (id, account, running) => ({ id, label: id === 1 ? "Main" : `Account${id}`, account, running, version: running ? "20.1" : null, needsRestart: false, limits: null });
  state.desktop = { profiles: [profile(1, names[0], true), profile(2, names[1], true), profile(3, null, false)], installed: "20.1", pending: location.search.includes("pending") ? "20.2" : null, stage: null, notice: null, checking: false };
}
if (location.search.includes("server")) {
  const use = (m) => ({ total: m * 1e6, messages: m, roles: [{ name: "implement", total: m * 6e5 }, { name: "review", total: m * 4e5 }], models: [{ name: "claude-opus-5-6", total: m * 1e6 }] });
  const w = (slot, email, running, m) => ({ slot, email, running, needsLogin: false, loginDays: slot === 2 ? 3 : null, limits: { windows: windows(20 * slot, 15), amounts: [], readAt: now }, fast: [], usage: { today: use(m), week: use(m * 4), month: use(m * 9) } });
  const p = (m, cost) => ({ workers: t(m), api: t(m * 2), apiShown: t(m * 2), cost, models: [{ name: "claude-opus-5-6", total: m * 2e6 }] });
  state.settings.serverHost = "build-box";
  state.server = { host: "build-box", problem: null, hasApi: true, credit: null, periods: { today: p(40, 31), week: p(160, 120), month: p(400, 300), all: p(420, 310) }, days: [{ day: day(0), account: "server:workers", tokens: t(40) }, { day: day(0), account: "server:api", tokens: t(80) }],
    status: { workers: 1, workerLimit: 4, paused: false, accounts: [w(1, names[0], 1, 25), w(2, "w2@example.com", 0, 15)], readAt: now, counts: true, apiRead: true, unpriced: [], lead: { running: 1, needsLogin: false } } };
  // The lead with an account of its own instead of an API key.
  if (location.search.includes("lead")) { state.server.status.lead = null; state.server.status.accounts.push({ ...w(0, "lead@example.com", 3, 30), isLead: true }); }
}
let changed = () => {};
window.__TAURI__ = { event: { listen: (_, f) => { changed = f; } }, core: { invoke: async (name, data) => {
  if (name === "snapshot") return structuredClone(state);
  if (name === "change_settings") Object.assign(state.settings, data.part);
  if (name === "set_server") state.settings.serverHost = data.host;
  if (name === "type_email") throw "This is not an email address";
  if (name === "set_credit") { await new Promise((r) => setTimeout(r, 200)); state.server.credit = data.amount ? { amount: Number(data.amount), left: Number(data.amount) * 0.74, enteredAt: now } : null; }
  if (name === "close_profile") { state.desktop.stage = "Closing Claude…"; changed(); await new Promise((r) => setTimeout(r, 400)); state.desktop.stage = null; state.desktop.profiles.find((p) => p.id === data.id).running = false; }
  if (name === "open_profile") state.desktop.profiles.find((p) => p.id === data.id).running = true;
  if (name === "check_claude") state.desktop.notice = "Claude is up to date: 20.1.";
  if (name === "dismiss_notice") state.desktop.notice = null;
  if (/profile|claude|notice/.test(name)) changed();
  if (name === "autostart") state.autostart = data.on;
  if (name === "add_key") { await new Promise((r) => setTimeout(r, 300)); if (data.key.length < 4) throw "The API key was rejected"; return "OpenRouter"; }
  if (name === "sign_in") { await new Promise((r) => setTimeout(r, 1500)); throw "Sign-in was not completed"; }
  if (name === "remove_account") state.linked = state.linked.filter((a) => a.id !== data.id);
  if (name === "look_for_update") { state.update = { ...update, checking: true }; changed(); await new Promise((r) => setTimeout(r, 400)); state.update = { ...update, isLatest: true }; changed(); }
  if (name === "install_update") { for (let p = 0; p <= 100; p += 20) { state.update = { ...update, progress: p }; changed(); await new Promise((r) => setTimeout(r, 80)); } state.update = { ...update, installing: true }; changed(); }
  (window.calls ??= []).push([name, data]);
} } };
// For the pictures in the README: `?shot=panel` is everything, `chart`, `history`, `models` and `limits` show one part each.
const shot = new URLSearchParams(location.search).get("shot");
if (shot) {
  const claude = [["work@example.com", "Max", windows(37, 41)], ["me@example.com", "Pro", windows(12, 64)]].map(([name, plan, w], i) => account(`c${i}`, "claude", "Claude", name, { plan, windows: w }, { existing: !i, fast: [false, i === 1, false] }));
  const rest = state.linked.slice(1).map((a) => ({ ...a, problem: null }));
  rest[0].limits.windows = windows(28, 17);
  rest[0].fast = [];
  state.linked = [...claude, ...rest];
  state.settings = { ...state.settings, names: { "work@example.com": "Work", "me@example.com": "Personal" }, chartDays: shot === "chart" || shot === "history" ? 30 : 14, chartLimit: shot === "history" ? limitDays[1].id : "", period: shot === "models" ? "month" : "today" };
  document.documentElement.classList.add("shot");
  addEventListener("load", () => setTimeout(() => {
    const button = (text) => [...document.querySelectorAll("button")].find((b) => b.textContent.includes(text));
    if (shot === "models") button("Work").click();
    const [header, periods, accounts, daily, providers] = document.querySelector("#content").children, gone = { chart: [header, periods, providers], history: [header, periods, providers], models: [header, daily, providers, accounts.children[0]], limits: [header, periods, daily] }[shot] ?? [];
    for (const part of gone) part.style.display = "none";
    if (gone.length) document.querySelector("#footer").style.display = "none";
    if (shot === "chart" || shot === "history") { const box = document.querySelector(".chart svg").getBoundingClientRect(); document.querySelector(".chart").dispatchEvent(new PointerEvent("pointermove", { bubbles: true, clientX: box.left + box.width * 0.58, clientY: box.top + 50 })); }
    document.documentElement.dataset.height = Math.ceil(document.body.getBoundingClientRect().bottom + 34);
  }, 300));
}
}
