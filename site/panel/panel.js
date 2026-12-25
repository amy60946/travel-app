// TravelApp yönetim paneli. Kütüphane yok: Supabase'e doğrudan istek.
// Giriş Supabase'in kendi sayfasıyla (Google ya da e-posta bağlantısı);
// veriler yalnızca yönetici fonksiyonlarından (admin_*) gelir ve sunucu
// her istekte girişin yönetici e-postasına ait olduğunu denetler.
"use strict";

const CONFIG = window.TRAVELAPP_CONFIG || {};
const SESSION_KEY = "travelapp.admin.session";
const state = { session: null, tab: "overview", days: 30, dashboard: null, config: null };

// Google'ın ücretsiz aylık sınırları (2025 Mart'tan beri her SKU ayrı;
// Essentials 10.000, Pro 5.000, Enterprise 1.000). Uygulama puan, yorum,
// saat gibi alanlar istediği için en düşük (Enterprise) sınır alındı.
const QUOTAS = [
  { key: "google.details", name: "Google yer bilgisi (puan, yorum, saatler)", limit: 1000, period: "month" },
  { key: "google.search", name: "Google yer arama", limit: 1000, period: "month" },
  { key: "google.nearby", name: "Google yakındaki restoran ve kafeler", limit: 1000, period: "month" },
  { key: "google.photo", name: "Google fotoğrafları", limit: 1000, period: "month" },
  { key: "google.routes", name: "Google yol tarifi", limit: 10000, period: "month" },
  { key: "voice.chars", name: "Google sesi (Chirp 3 HD), harf", limit: 1000000, period: "month" },
  { key: "geoapify.credits", name: "Geoapify kredisi (günlük, bugün)", limit: 3000, period: "day" },
];

const EVENT_NAMES = {
  app_open: "Uygulama açıldı",
  trip_created: "Gezi oluşturuldu",
  place_added: "Yer eklendi",
  collection_created: "Koleksiyon oluşturuldu",
  import_done: "Veri aktarıldı",
  walk_started: "Yürüyüş başladı",
  narration_played: "Anlatım dinlendi",
  trip_shared: "Gezi paylaşıldı",
  trip_copied: "Paylaşılan gezi kopyalandı",
  trip_reported: "Gezi bildirildi",
  feedback_sent: "Geri bildirim gönderildi",
  usage: "Günlük sayaç raporu",
  error: "Servis hatası",
};

const CONFIG_INFO = {
  google: { title: "Google (yer bilgisi, arama, yol tarifi)", fields: { nearby_daily: "Yakındaki yemek araması, telefon başına günde" } },
  cloud_voice: { title: "Google sesi (anlatım)", fields: { daily_chars: "Telefon başına günde harf", monthly_chars: "Telefon başına ayda harf" } },
  geoapify: { title: "Geoapify (yakındaki yerler, yürüme süreleri)", fields: { daily_credits: "Telefon başına günde kredi" } },
  ai: { title: "Yapay zekâ (Gemini, Groq)", fields: {} },
};

// ---------------------------------------------------------------------------
// Yardımcılar

const $ = (sel, root = document) => root.querySelector(sel);
const esc = (value) => String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const fmt = (n) => (n == null ? "–" : Number(n).toLocaleString("tr-TR"));
const fmtDate = (text) => new Date(text).toLocaleString("tr-TR", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const fmtDay = (text) => new Date(text + "T00:00:00Z").toLocaleDateString("tr-TR", { day: "numeric", month: "short", timeZone: "UTC" });
const bytes = (n) => (n > 1e6 ? (n / 1e6).toFixed(1) + " MB" : Math.round(n / 1e3) + " KB");

function toast(text) {
  const el = document.createElement("div");
  el.className = "toast";
  el.textContent = text;
  document.body.append(el);
  setTimeout(() => el.remove(), 2600);
}

// ---------------------------------------------------------------------------
// Giriş

function redirectURL() {
  return location.origin + location.pathname;
}

function readSessionFromHash() {
  if (!location.hash.includes("access_token") && !location.hash.includes("error")) return;
  const params = new URLSearchParams(location.hash.slice(1));
  history.replaceState(null, "", location.pathname);
  if (params.get("error")) {
    $("#login-msg").textContent = "Giriş olmadı: " + (params.get("error_description") || params.get("error"));
    return;
  }
  saveSession({
    access_token: params.get("access_token"),
    refresh_token: params.get("refresh_token"),
    expires_at: Math.floor(Date.now() / 1000) + Number(params.get("expires_in") || 3600),
  });
}

function saveSession(session) {
  state.session = session;
  if (session) sessionStorage.setItem(SESSION_KEY, JSON.stringify(session));
  else sessionStorage.removeItem(SESSION_KEY);
}

async function validToken() {
  let session = state.session;
  if (!session) throw new Error("signed-out");
  if (session.expires_at - 60 > Date.now() / 1000) return session.access_token;
  const res = await fetch(`${CONFIG.supabaseUrl}/auth/v1/token?grant_type=refresh_token`, {
    method: "POST",
    headers: { apikey: CONFIG.anonKey, "Content-Type": "application/json" },
    body: JSON.stringify({ refresh_token: session.refresh_token }),
  });
  if (!res.ok) { saveSession(null); throw new Error("signed-out"); }
  const data = await res.json();
  saveSession({ access_token: data.access_token, refresh_token: data.refresh_token, expires_at: data.expires_at || Math.floor(Date.now() / 1000) + data.expires_in });
  return data.access_token;
}

async function rpc(name, args = {}) {
  const token = await validToken();
  const res = await fetch(`${CONFIG.supabaseUrl}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: { apikey: CONFIG.anonKey, Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  if (res.status === 401) { saveSession(null); showLogin("Oturumun bitti, yeniden gir."); throw new Error("signed-out"); }
  if (!res.ok) {
    const body = await res.json().catch(() => ({}));
    throw new Error(body.message || `HTTP ${res.status}`);
  }
  const text = await res.text();
  return text ? JSON.parse(text) : null;
}

function showLogin(message = "") {
  $("#shell").hidden = true;
  $("#login").hidden = false;
  $("#login-msg").textContent = message || $("#login-msg").textContent;
  $("#google").href = `${CONFIG.supabaseUrl}/auth/v1/authorize?provider=google&redirect_to=${encodeURIComponent(redirectURL())}`;
}

async function sendMagicLink(event) {
  event.preventDefault();
  const email = $("#email").value.trim();
  const button = event.target.querySelector("button");
  button.disabled = true;
  try {
    const res = await fetch(`${CONFIG.supabaseUrl}/auth/v1/otp?redirect_to=${encodeURIComponent(redirectURL())}`, {
      method: "POST",
      headers: { apikey: CONFIG.anonKey, "Content-Type": "application/json" },
      body: JSON.stringify({ email, create_user: false }),
    });
    $("#login-msg").textContent = res.ok
      ? "E-postana giriş bağlantısı gönderildi. Bağlantıyı bu bilgisayarda aç."
      : "Bağlantı gönderilemedi. Bu e-postayla uygulamada daha önce giriş yapılmış olmalı.";
  } finally {
    button.disabled = false;
  }
}

// ---------------------------------------------------------------------------
// Başlangıç

async function start() {
  if (!CONFIG.supabaseUrl || !CONFIG.anonKey) {
    document.body.innerHTML = '<div class="login"><div class="login-card"><h1>Panel ayarlanmamış</h1><p class="muted">GitHub Secrets\'ta SUPABASE_URL ve SUPABASE_ANON_KEY olmalı; sonra "Site" işi yeniden çalışır.</p></div></div>';
    return;
  }
  $("#magic").addEventListener("submit", sendMagicLink);
  readSessionFromHash();
  if (!state.session) {
    try { state.session = JSON.parse(sessionStorage.getItem(SESSION_KEY)); } catch { state.session = null; }
  }
  if (!state.session) return showLogin();
  try {
    const admin = await rpc("is_admin");
    if (admin !== true) {
      saveSession(null);
      return showLogin("Bu hesap yönetici değil. Yönetici e-postasıyla gir.");
    }
  } catch (error) {
    if (error.message !== "signed-out") showLogin("Sunucuya ulaşılamadı: " + error.message);
    return;
  }
  $("#login").hidden = true;
  $("#shell").hidden = false;
  $("#tabs").addEventListener("click", (e) => {
    const button = e.target.closest("button[data-tab]");
    if (button) selectTab(button.dataset.tab);
  });
  $("#range").addEventListener("change", (e) => { state.days = Number(e.target.value); load(); });
  $("#refresh").addEventListener("click", () => load());
  $("#logout").addEventListener("click", () => { saveSession(null); showLogin("Çıkış yapıldı."); });
  const fromHash = location.hash.slice(1);
  if (fromHash) state.tab = fromHash;
  await load();
}

function selectTab(tab) {
  state.tab = tab;
  history.replaceState(null, "", "#" + tab);
  for (const b of document.querySelectorAll("#tabs button")) b.setAttribute("aria-selected", b.dataset.tab === tab);
  render();
}

async function load() {
  try {
    state.dashboard = await rpc("admin_dashboard", { days: state.days });
    const k = state.dashboard.kpis;
    $("#b-feedback").textContent = k.feedback_new || "";
    $("#b-trips").textContent = k.reports_new || "";
    $("#b-errors").textContent = k.crashes_7 || "";
    $("#foot").textContent = `Güncellendi: ${fmtDate(state.dashboard.generated_at)} · Veritabanı ${bytes(state.dashboard.db_bytes)} / 500 MB (ücretsiz plan)`;
    selectTab(state.tab);
  } catch (error) {
    if (error.message !== "signed-out") $("#main").innerHTML = `<div class="card">Veri alınamadı: ${esc(error.message)}</div>`;
  }
}

function render() {
  const main = $("#main");
  const views = { overview, usage, quota, errors, feedback, trips, settings };
  (views[state.tab] || overview)(main);
}

// ---------------------------------------------------------------------------
// Grafikler

/** Günlük çizgi grafiği: en çok iki seri, sonlarında adları, üzerine gelince değerler. */
function lineChart(days, series) {
  const width = 900, height = 240, left = 36, right = 90, top = 12, bottom = 26;
  const max = Math.max(4, ...series.flatMap((s) => s.values));
  const step = niceStep(max);
  const yMax = Math.ceil(max / step) * step;
  const x = (i) => left + (days.length <= 1 ? 0 : (i * (width - left - right)) / (days.length - 1));
  const y = (v) => top + (height - top - bottom) * (1 - v / yMax);
  let grid = "";
  for (let v = 0; v <= yMax; v += step) {
    grid += `<line x1="${left}" x2="${width - right}" y1="${y(v)}" y2="${y(v)}"/>`;
    grid += `<text x="${left - 6}" y="${y(v) + 4}" text-anchor="end">${fmt(v)}</text>`;
  }
  const labelEvery = Math.ceil(days.length / 8);
  let xLabels = "";
  days.forEach((d, i) => {
    const nearEnd = i !== days.length - 1 && days.length - 1 - i < labelEvery * 0.6;
    if ((i % labelEvery === 0 && !nearEnd) || i === days.length - 1) xLabels += `<text x="${x(i)}" y="${height - 6}" text-anchor="middle">${fmtDay(d)}</text>`;
  });
  const lines = series.map((s) => {
    const points = s.values.map((v, i) => `${x(i)},${y(v)}`).join(" ");
    const last = s.values.length - 1;
    return `<polyline class="line" style="stroke:${s.color}" points="${points}"/>
      <circle cx="${x(last)}" cy="${y(s.values[last])}" r="4" style="fill:${s.color}" stroke="#fff" stroke-width="2"/>`;
  }).join("");
  // Sondaki adlar üst üste binmesin.
  const ends = series.map((s) => ({ s, y: y(s.values[s.values.length - 1]) })).sort((a, b) => a.y - b.y);
  for (let i = 1; i < ends.length; i++) if (ends[i].y - ends[i - 1].y < 16) ends[i].y = ends[i - 1].y + 16;
  const endLabels = ends.map((e) => `<text class="end" x="${width - right + 10}" y="${e.y + 4}">${esc(e.s.name)} ${fmt(e.s.values[e.s.values.length - 1])}</text>`).join("");
  const svg = `<svg class="chart" viewBox="0 0 ${width} ${height}" role="img" aria-label="${esc(series.map((s) => s.name).join(", "))}">
    <g class="grid axis">${grid}</g><g class="axis">${xLabels}</g>${lines}${endLabels}
    <line class="cross" x1="0" x2="0" y1="${top}" y2="${height - bottom}" visibility="hidden"/>
    <rect class="hit" x="${left}" y="${top}" width="${width - left - right}" height="${height - top - bottom}" fill="transparent"/>
  </svg>`;
  const wrap = document.createElement("div");
  wrap.innerHTML = svg;
  const el = wrap.firstElementChild;
  const cross = el.querySelector(".cross");
  const tip = $("#tooltip");
  el.querySelector(".hit").addEventListener("mousemove", (e) => {
    const box = el.getBoundingClientRect();
    const px = ((e.clientX - box.left) / box.width) * width;
    const i = Math.max(0, Math.min(days.length - 1, Math.round(((px - left) / (width - left - right)) * (days.length - 1))));
    cross.setAttribute("x1", x(i)); cross.setAttribute("x2", x(i)); cross.setAttribute("visibility", "visible");
    tip.hidden = false;
    tip.innerHTML = `<b>${fmtDay(days[i])}</b><br>` + series.map((s) => `<span style="color:${s.color}">●</span> ${esc(s.name)}: ${fmt(s.values[i])}`).join("<br>");
    tip.style.left = Math.min(window.innerWidth - 200, e.clientX + 14) + "px";
    tip.style.top = e.clientY + 14 + "px";
  });
  el.querySelector(".hit").addEventListener("mouseleave", () => { tip.hidden = true; cross.setAttribute("visibility", "hidden"); });
  return el;
}

function niceStep(max) {
  const raw = max / 4;
  const pow = 10 ** Math.floor(Math.log10(raw));
  return [1, 2, 5, 10].map((m) => m * pow).find((s) => s >= raw) || pow * 10;
}

/** Yatay çubuk listesi (tek renk; değer yazıyla da yazılı). */
function barList(items, { label = (d) => d, empty = "Henüz veri yok." } = {}) {
  if (!items || !items.length) return `<p class="empty">${esc(empty)}</p>`;
  const max = Math.max(...items.map((i) => i.value));
  return `<div class="bars">${items.map((i) => `
    <div class="bar-row" title="${esc(label(i.dim))}: ${fmt(i.value)}">
      <span class="name">${esc(label(i.dim))}</span>
      <span class="track"><span class="fill" style="display:block;width:${Math.max(1, (100 * i.value) / max)}%"></span></span>
      <span class="num">${fmt(i.value)}</span>
    </div>`).join("")}</div>`;
}

function kpi(label, value, sub = "") {
  return `<div class="card kpi"><div class="label">${esc(label)}</div><div class="value">${value}</div><div class="sub">${esc(sub)}</div></div>`;
}

function pct(value) {
  return value == null ? "–" : `%${value}`;
}

// ---------------------------------------------------------------------------
// Sekmeler

function overview(main) {
  const d = state.dashboard, k = d.kpis, r = d.retention || {};
  main.innerHTML = `
    <div class="grid kpis">
      ${kpi("Bugün aktif", fmt(k.active_today), "uygulamayı açan cihaz")}
      ${kpi("Son 7 gün aktif", fmt(k.active_7))}
      ${kpi("Son 30 gün aktif", fmt(k.active_30))}
      ${kpi("Yeni (7 gün)", fmt(k.new_7), `toplam ${fmt(k.installs)} cihaz`)}
      ${kpi("Hesap açan", fmt(k.profiles), "Apple ya da Google ile giriş")}
      ${kpi("Paylaşılan gezi", fmt(k.shared_trips), k.hidden_trips ? `${fmt(k.hidden_trips)} gizli` : "")}
    </div>
    <div class="card">
      <div class="card-head"><h2>Günlük aktif ve yeni cihazlar</h2>
        <div class="legend"><span><i style="background:var(--series-1)"></i>Aktif</span><span><i style="background:var(--series-2)"></i>Yeni</span></div>
      </div>
      <div id="daily-chart"></div>
      <details><summary>Tablo olarak göster</summary>
        <table><thead><tr><th>Gün</th><th class="num">Aktif</th><th class="num">Yeni</th></tr></thead>
        <tbody>${d.daily.slice().reverse().map((row) => `<tr><td>${fmtDay(row.day)}</td><td class="num">${fmt(row.active)}</td><td class="num">${fmt(row.new)}</td></tr>`).join("")}</tbody></table>
      </details>
    </div>
    <div class="grid two">
      <div class="card"><h2>Geri gelme oranı</h2>
        <div class="grid kpis" style="grid-template-columns:repeat(3,1fr)">
          ${kpi("1. gün", pct(r.d1))}${kpi("7. gün", pct(r.d7))}${kpi("30. gün", pct(r.d30))}
        </div>
        <p class="note">Son 60 günde ilk kez açan ${fmt(r.cohort)} cihazdan, o gün sonra yeniden açanların payı. Yeterli süre geçmeyen gruplar "–".</p>
      </div>
      <div class="card"><div class="card-head"><h2>Yapılacaklar</h2></div>
        <table><tbody>
          <tr><td>Yeni geri bildirim</td><td class="num">${fmt(k.feedback_new)}</td><td><button class="link" data-go="feedback">Aç</button></td></tr>
          <tr><td>Bildirilen gezi</td><td class="num">${fmt(k.reports_new)}</td><td><button class="link" data-go="trips">Aç</button></td></tr>
          <tr><td>Çökme (7 gün)</td><td class="num">${fmt(k.crashes_7)}</td><td><button class="link" data-go="errors">Aç</button></td></tr>
        </tbody></table>
      </div>
    </div>`;
  $("#daily-chart").append(lineChart(d.daily.map((r) => r.day), [
    { name: "Aktif", color: "var(--series-1)", values: d.daily.map((r) => r.active) },
    { name: "Yeni", color: "var(--series-2)", values: d.daily.map((r) => r.new) },
  ]));
  main.querySelectorAll("[data-go]").forEach((b) => b.addEventListener("click", () => selectTab(b.dataset.go)));
}

function usage(main) {
  const d = state.dashboard;
  const languages = { tr: "Türkçe", en: "İngilizce" };
  main.innerHTML = `
    <div class="grid two">
      <div class="card"><h2>Ne kullanılıyor (son ${d.days} gün)</h2>${barList(d.events.filter((e) => e.dim !== "usage" && e.dim !== "error"), { label: (n) => EVENT_NAMES[n] || n })}</div>
      <div class="card"><h2>En çok planlanan şehirler</h2>${barList(d.cities)}<p class="note">Gezi oluşturma ve yer ekleme olaylarındaki şehir adı.</p></div>
      <div class="card"><h2>Uygulama dili (30 gün aktif)</h2>${barList(d.langs, { label: (l) => languages[l] || l })}</div>
      <div class="card"><h2>Sürümler (30 gün aktif)</h2>${barList(d.versions)}<p class="note">Eski sürümde kalan çoksa TestFlight'tan güncellemeyi hatırlat.</p></div>
    </div>`;
}

function quota(main) {
  const d = state.dashboard;
  const month = Object.fromEntries(d.usage_month.map((u) => [u.dim, u.value]));
  const today = Object.fromEntries(d.usage_today.map((u) => [u.dim, u.value]));
  const rows = QUOTAS.map((q) => {
    const used = (q.period === "day" ? today[q.key] : month[q.key]) || 0;
    const ratio = used / q.limit;
    const level = ratio >= 0.9 ? "critical" : ratio >= 0.6 ? "warning" : "good";
    const word = { good: "✓ Güvende", warning: "! Yaklaşıyor", critical: "✕ Sınırda" }[level];
    return `<div class="meter">
      <div class="meter-top"><b>${esc(q.name)}</b><span>${fmt(used)} / ${fmt(q.limit)} <span class="status ${level}">${word}</span></span></div>
      <div class="meter-track"><div class="meter-fill ${level}" style="width:${Math.min(100, Math.max(ratio * 100, used ? 1 : 0))}%"></div></div>
    </div>`;
  }).join("");
  const ai = ["ai.gemini", "ai.groq"].map((key) => ({ dim: key === "ai.gemini" ? "Gemini" : "Groq", value: month[key] || 0 }));
  main.innerHTML = `
    <div class="card"><h2>Bu ay ücretsiz kotalar</h2>
      ${rows}
      <p class="note">Telefonların bildirdiği sayılar (dünün sayaçları ertesi açılışta gelir; "Anonim kullanım verisi"ni kapatanlar sayılmaz). Kesin rakam Google Cloud → Faturalandırma → Raporlar'da. Sınıra yaklaşırsan Ayarlar sekmesinden servisi kapatabilir ya da telefon başı sınırı düşürebilirsin.</p>
    </div>
    <div class="card"><h2>Yapay zekâ istekleri (bu ay)</h2>${barList(ai)}<p class="note">Gemini ve Groq ücretsiz katmanı: ücret çıkmaz, yalnızca dakikalık sınır var.</p></div>`;
}

async function errors(main) {
  const d = state.dashboard;
  main.innerHTML = `
    <div class="card"><h2>Servis hataları (son ${d.days} gün)</h2>${barList(d.errors, { empty: "Hata yok." })}
      <p class="note">403: anahtar ya da izin sorunu · 429: dakikalık sınır · 5xx: servis tarafında sorun.</p></div>
    <div class="card"><div class="card-head"><h2>Çökme ve donma raporları</h2></div><div id="diag"><p class="muted">Yükleniyor…</p></div>
      <p class="note">Apple raporları bir gün sonra verir; yalnızca "Anonim kullanım verisi" açık telefonlardan gelir.</p></div>`;
  const list = await rpc("admin_list", { kind: "diagnostics" }).catch((e) => ({ error: e.message }));
  const box = $("#diag");
  if (list.error) { box.textContent = list.error; return; }
  if (!list.length) { box.innerHTML = '<p class="empty">Rapor yok.</p>'; return; }
  const kinds = { crash: "Çökme", hang: "Donma", cpu: "İşlemci", disk: "Disk", launch: "Yavaş açılış" };
  box.innerHTML = `<table><thead><tr><th>Zaman</th><th>Tür</th><th>Özet</th><th>Sürüm</th><th>Cihaz</th><th></th></tr></thead><tbody>
    ${list.map((r) => `<tr class="${r.status}"><td>${fmtDate(r.created_at)}</td><td>${esc(kinds[r.kind] || r.kind)}</td>
      <td>${esc(r.summary)}<details><summary>Teknik ayrıntı</summary><pre>${esc(JSON.stringify(r.payload, null, 2))}</pre></details></td>
      <td>${esc(r.app_version)}<br><span class="muted">iOS ${esc(r.os_version)}</span></td><td>${esc(r.device)}</td>
      <td>${statusButton("diagnostics", r)}</td></tr>`).join("")}</tbody></table>`;
  bindStatus(box, () => errors(main));
}

function statusButton(kind, row) {
  return row.status === "new"
    ? `<button class="btn small" data-status="done" data-kind="${kind}" data-id="${row.id}">Tamam</button>`
    : `<button class="btn small ghost" data-status="new" data-kind="${kind}" data-id="${row.id}">Geri aç</button>`;
}

function bindStatus(root, reload) {
  root.querySelectorAll("[data-status]").forEach((b) => b.addEventListener("click", async () => {
    b.disabled = true;
    try {
      await rpc("admin_set_status", { kind: b.dataset.kind, id: Number(b.dataset.id), status: b.dataset.status });
      await refreshCounts();
      reload();
    } catch (e) { toast(e.message); b.disabled = false; }
  }));
}

async function refreshCounts() {
  state.dashboard = await rpc("admin_dashboard", { days: state.days });
  const k = state.dashboard.kpis;
  $("#b-feedback").textContent = k.feedback_new || "";
  $("#b-trips").textContent = k.reports_new || "";
  $("#b-errors").textContent = k.crashes_7 || "";
}

async function feedback(main) {
  main.innerHTML = `<div class="card"><div class="toolbar"><input id="fb-search" type="search" placeholder="Mesajlarda ara"></div><div id="fb"><p class="muted">Yükleniyor…</p></div></div>`;
  const draw = async () => {
    const list = await rpc("admin_list", { kind: "feedback", search: $("#fb-search").value }).catch((e) => ({ error: e.message }));
    const box = $("#fb");
    if (list.error) { box.textContent = list.error; return; }
    if (!list.length) { box.innerHTML = '<p class="empty">Geri bildirim yok.</p>'; return; }
    const kinds = { idea: "Öneri", bug: "Hata", other: "Diğer" };
    box.innerHTML = `<table><thead><tr><th>Zaman</th><th>Tür</th><th>Mesaj</th><th>Sürüm</th><th></th></tr></thead><tbody>
      ${list.map((f) => `<tr class="${f.status}"><td>${fmtDate(f.created_at)}</td>
        <td><span class="pill ${f.status === "new" ? "new" : ""}">${esc(kinds[f.kind] || f.kind)}</span></td>
        <td class="msg">${esc(f.message)}<div class="note">${f.signed_in ? "Girişli kullanıcı" : "Girişsiz"} · ${esc(f.lang)}</div></td>
        <td>${esc(f.app_version)}<br><span class="muted">iOS ${esc(f.os_version)}</span></td>
        <td>${statusButton("feedback", f)}</td></tr>`).join("")}</tbody></table>`;
    bindStatus(box, draw);
  };
  let timer;
  $("#fb-search").addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(draw, 300); });
  await draw();
}

async function trips(main) {
  main.innerHTML = `
    <div class="card"><h2>Bildirilen geziler</h2><div id="reports"><p class="muted">Yükleniyor…</p></div></div>
    <div class="card"><div class="card-head"><h2>Paylaşılan bütün geziler</h2></div>
      <div class="toolbar"><input id="trip-search" type="search" placeholder="Gezi adı ya da şehir"></div>
      <div id="all-trips"><p class="muted">Yükleniyor…</p></div>
      <p class="note">Gizlenen gezi uygulamada kimseye görünmez (sahibi hâlâ görür ama gizlemeyi kaldıramaz).</p></div>`;
  const reasons = { spam: "Reklam", offensive: "Rahatsız edici", private: "Kişisel bilgi", other: "Diğer" };
  const hideButton = (id, hidden) => `<button class="btn small ${hidden ? "" : "danger"}" data-hide="${hidden ? "false" : "true"}" data-trip="${esc(id)}">${hidden ? "Göster" : "Gizle"}</button>`;
  const bindHide = (root, reload) => root.querySelectorAll("[data-hide]").forEach((b) => b.addEventListener("click", async () => {
    b.disabled = true;
    try {
      await rpc("admin_hide_trip", { trip_id: b.dataset.trip, hidden: b.dataset.hide === "true" });
      await refreshCounts();
      await reload();
      toast(b.dataset.hide === "true" ? "Gezi gizlendi" : "Gezi yeniden görünür");
    } catch (e) { toast(e.message); b.disabled = false; }
  }));

  const drawReports = async () => {
    const list = await rpc("admin_list", { kind: "reports" }).catch((e) => ({ error: e.message }));
    const box = $("#reports");
    if (list.error) { box.textContent = list.error; return; }
    if (!list.length) { box.innerHTML = '<p class="empty">Bildirim yok.</p>'; return; }
    box.innerHTML = `<table><thead><tr><th>Zaman</th><th>Gezi</th><th>Neden</th><th>Not</th><th></th></tr></thead><tbody>
      ${list.map((r) => `<tr class="${r.status}"><td>${fmtDate(r.created_at)}</td>
        <td>${esc(r.title)}<div class="note">${esc(r.owner_name || "")} ${r.hidden ? '<span class="pill hidden">Gizli</span>' : ""}</div></td>
        <td>${esc(reasons[r.reason] || r.reason)}</td><td class="msg">${esc(r.note)}</td>
        <td style="white-space:nowrap">${hideButton(r.trip_id, r.hidden)} ${statusButton("reports", r)}</td></tr>`).join("")}</tbody></table>`;
    bindHide(box, async () => { await drawReports(); await drawTrips(); });
    bindStatus(box, drawReports);
  };
  const drawTrips = async () => {
    const list = await rpc("admin_list", { kind: "trips", search: $("#trip-search").value }).catch((e) => ({ error: e.message }));
    const box = $("#all-trips");
    if (list.error) { box.textContent = list.error; return; }
    if (!list.length) { box.innerHTML = '<p class="empty">Paylaşılan gezi yok.</p>'; return; }
    box.innerHTML = `<table><thead><tr><th>Gezi</th><th>Gezgin</th><th class="num">Gün</th><th class="num">Yer</th><th class="num">Bildirim</th><th>Güncellendi</th><th></th></tr></thead><tbody>
      ${list.map((t) => `<tr><td>${esc(t.title)}<div class="note">${esc((t.cities || []).join(" → "))}</div></td>
        <td>${esc(t.owner_emoji || "")} ${esc(t.owner_name || "")}</td><td class="num">${fmt(t.days)}</td><td class="num">${fmt(t.place_count)}</td>
        <td class="num">${fmt(t.reports)}</td><td>${fmtDate(t.updated_at)}</td>
        <td>${t.hidden ? '<span class="pill hidden">Gizli</span> ' : ""}${hideButton(t.id, t.hidden)}</td></tr>`).join("")}</tbody></table>`;
    bindHide(box, async () => { await drawReports(); await drawTrips(); });
  };
  let timer;
  $("#trip-search").addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(drawTrips, 300); });
  await Promise.all([drawReports(), drawTrips()]);
}

async function settings(main) {
  main.innerHTML = `<div class="card"><h2>Uzaktan ayarlar</h2><div id="cfg"><p class="muted">Yükleniyor…</p></div>
    <p class="note">Telefonlar ayarı uygulama her öne geldiğinde okur. Kapatılan servis yerine uygulama ücretsiz yolu kullanır (ör. iPhone sesi) ya da o bölümü göstermez.</p></div>`;
  const res = await fetch(`${CONFIG.supabaseUrl}/rest/v1/app_config?select=key,value,note,updated_at&order=key`, {
    headers: { apikey: CONFIG.anonKey, Authorization: `Bearer ${await validToken()}` },
  });
  const rows = res.ok ? await res.json() : [];
  const box = $("#cfg");
  if (!rows.length) { box.innerHTML = '<p class="empty">Ayar bulunamadı.</p>'; return; }
  box.innerHTML = rows.map((row) => {
    const info = CONFIG_INFO[row.key] || { title: row.key, fields: {} };
    const fields = Object.entries(info.fields).map(([field, label]) => `
      <label>${esc(label)}<input type="number" min="0" step="1" data-field="${field}" value="${esc(row.value[field] ?? "")}"></label>`).join("");
    return `<div class="setting" data-key="${esc(row.key)}">
      <div><b>${esc(info.title)}</b><div class="desc">${esc(row.note)}</div></div>
      <label class="switch" title="Açık / kapalı"><input type="checkbox" data-field="enabled" ${row.value.enabled !== false ? "checked" : ""}><span></span><span class="sr-only">Açık</span></label>
      <div class="fields">${fields}<button class="btn small primary" data-save>Kaydet</button></div>
    </div>`;
  }).join("");
  box.querySelectorAll(".setting").forEach((el) => {
    const save = async () => {
      const value = {};
      el.querySelectorAll("[data-field]").forEach((input) => {
        if (input.type === "checkbox") value.enabled = input.checked;
        else if (input.value !== "") value[input.dataset.field] = Math.max(0, Math.round(Number(input.value)));
      });
      try {
        await rpc("admin_set_config", { key: el.dataset.key, value });
        toast("Kaydedildi");
      } catch (e) { toast(e.message); }
    };
    el.querySelector("[data-save]").addEventListener("click", save);
    el.querySelector('[data-field="enabled"]').addEventListener("change", save);
  });
}

start();
