"use strict";
const $ = id => document.getElementById(id);
const el = (tag, text, cls) => { const e = document.createElement(tag); if (text) e.textContent = text; if (cls) e.className = cls; return e; };
const put = (id, text) => { if ($(id).textContent !== text) $(id).textContent = text; };

async function api(path, body) {
  const r = await fetch(path, body === undefined ? {} : {
    method: "POST", headers: { "Content-Type": "application/json", "X-SHH": "1" }, body: JSON.stringify(body) });
  const d = await r.json().catch(() => ({}));
  if (r.status === 401) { location.reload(); throw new Error("Signed out"); }
  if (!r.ok) throw new Error(d.error || "Something went wrong");
  return d;
}

if ($("login")) {
  $("login").addEventListener("submit", async e => {
    e.preventDefault(); put("msg", "");
    try { await api("/api/login", { password: $("pw").value }); location.reload(); }
    catch (err) { put("msg", err.message); $("pw").select(); }
  });
} else {
  let last = null, timer = null, myJob = null, importJob = null, slotKey = "", listKey = "";

  const ago = s => s < 0 ? "never" : s < 90 ? s + " seconds ago" : s < 5400 ? Math.round(s / 60) + " minutes ago" : Math.round(s / 3600) + " hours ago";
  const when = at => {
    const t = new Date(at * 1000), day = t.toDateString(), now = new Date();
    return (day === now.toDateString() ? "today" : day === new Date(now - 864e5).toDateString() ? "yesterday" : t.toLocaleDateString("en-GB", { day: "numeric", month: "short" }))
      + " at " + t.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
  };
  const cap = s => s.charAt(0).toUpperCase() + s.slice(1);

  function describe(d) {
    const s = d.status, w = d.where;
    if (d.job && d.job.running) return ["wait", "Working on it", d.job.label + "."];
    if (!s) return ["bad", "Can't tell", d.error || "wgswap didn't answer."];
    if (s.off) return ["off", "VPN off", cap(d.devices) + " will use your normal connection until you turn it back on, or the gateway reboots."];
    if (!(d.tunnels || []).length) return ["bad", "No tunnels yet", "Add your first conf below."];
    if (!s.up) return ["bad", "No tunnel up", "The two-minute check should start one shortly."];
    if (!s.traffic) return ["bad", "Not getting through", s.up + " is up but nothing is coming back. The two-minute check will try another tunnel."];
    if (!s.rules) return ["bad", "Nearly there", "The tunnel works but the firewall rules are missing. The two-minute check will put them back."];
    if (!s.forwarding) return ["bad", "Not forwarding", "IP forwarding is turned off on the gateway, so nothing else can use the tunnel."];
    const place = w && [w.city, w.country].filter(Boolean).join(", ");
    return ["ok", "All quiet", place ? "Coming out in " + place + "." : "Traffic is going through " + s.up + "."];
  }

  function render(d) {
    last = d;
    const s = d.status || {}, j = d.job, busy = !!(j && j.running), [state, title, detail] = describe(d);
    $("hero").dataset.state = state; put("state", title); put("detail", detail);
    const facts = [];
    if (s.up && !busy) {
      facts.push(["Tunnel", s.up]);
      if (d.where && d.where.mullvad_exit_ip_hostname) facts.push(["Server", d.where.mullvad_exit_ip_hostname]);
      facts.push(["Last handshake", ago(s.handshake_age), s.handshake_age < 0], ["Starts at boot", s.boot || "none", !s.boot]);
    }
    $("facts").replaceChildren(...facts.map(([k, v, bad]) => { const w = el("div"); w.append(el("dt", k), el("dd", v, bad ? "bad" : "")); return w; }));
    put("power", s.off ? "Turn VPN on" : "Turn VPN off");
    $("power").className = s.off ? "primary" : "";
    $("refresh").hidden = !!s.off || !s.up;
    const dead = (d.tunnels || []).filter(t => !t.up && t.test === "fail").map(t => t.name), notes = [];
    if (dead.length) notes.push(dead.join(" and ") + " failed the last test, so don't count on " + (dead.length > 1 ? "them" : "it") + ". Test again, or replace the conf.");
    if (s.shared_server) notes.push("Two of these use the same server, so if it goes down they both do.");
    $("shared").hidden = !notes.length; put("shared", notes.join("\n"));
    $("testall").hidden = (d.tunnels || []).filter(t => !t.up).length < 2;

    const show = j && (busy || j.id === myJob);
    $("job").hidden = !show;
    if (show) {
      $("job").dataset.s = busy ? "run" : j.ok ? "ok" : "bad";
      put("job", busy ? j.label + "…" : j.text || (j.ok ? "Done" : "That didn't work"));
      if (!busy && j.id === importJob) { importJob = null; if (j.ok) { $("import").reset(); slotKey = ""; } }
    }

    const list = d.tunnels || [], lk = JSON.stringify(list);
    if (lk !== listKey) {
      listKey = lk;
      $("tunnels").replaceChildren(...list.map(t => {
        const li = el("li"), info = el("div");
        info.append(el("strong", t.name), el("small", [t.source, t.server, t.device].filter(Boolean).join(" · ")));
        if (!t.up) info.append(t.test ? el("small", "Last test: " + (t.test === "ok" ? "working" : "failed") + ", " + when(t.test_at), t.test) : el("small", "Not tested yet"));
        li.append(info); if (t.up) li.className = "up";
        if (t.up) { li.append(el("span", "In use", "inuse")); return li; }
        const b = el("button", "Switch"); b.setAttribute("aria-label", "Switch to " + t.name);
        b.onclick = () => run("/api/switch", { name: t.name });
        const c = el("button", "Test"); c.setAttribute("aria-label", "Test " + t.name);
        c.onclick = () => run("/api/test", { name: t.name });
        li.append(b, c);
        if (list.length > 1) {
          const x = el("button", "Remove", "quiet"); x.setAttribute("aria-label", "Remove " + t.name);
          x.onclick = () => confirm("Remove " + t.name + "? A backup is kept on the gateway.") && run("/api/remove", { name: t.name });
          li.append(x);
        }
        return li;
      }));
    }
    const key = list.map(t => t.name + t.up).join() + "|";
    if (key !== slotKey) {
      const first = !slotKey, keep = $("slot").value, idle = list.find(t => !t.up);
      slotKey = key;
      $("slot").replaceChildren(...list.map(t => new Option("Replace " + t.name + (t.up ? " (in use)" : ""), t.name)), new Option("Add a new tunnel", "+"));
      $("slot").value = !first && [...$("slot").options].some(o => o.value === keep) ? keep : idle ? idle.name : "+";
      slotChange();
    }
    $("events").replaceChildren(...(d.events || []).slice(0, 20).map(line => {
      const m = line.match(/^(\S+) (\d\d:\d\d):\d\d (.*)$/), li = el("li");
      const day = m && new Date(m[1] + "T12:00").toLocaleDateString("en-GB", { day: "numeric", month: "short" });
      li.append(el("time", m ? day + " " + m[2] : ""), el("span", m ? m[3] : line)); return li;
    }));
    document.querySelectorAll("main button").forEach(b => b.disabled = busy);
  }

  async function poll() {
    clearTimeout(timer);
    try { render(await api("/api/state")); }
    catch (e) {
      $("hero").dataset.state = "bad"; put("state", "Can't reach it");
      put("detail", "The gateway isn't answering. If it's rebooting, this will come back by itself.");
    }
    clearTimeout(timer);
    timer = setTimeout(poll, last && last.job && last.job.running ? 1500 : 10000);
  }

  async function run(path, body) {
    const isImport = path === "/api/import";
    put("msg", "");
    try {
      myJob = (await api(path, body || {})).job;
      if (isImport) importJob = myJob;
      await poll(); window.scrollTo({ top: 0 });
    } catch (e) {
      if (isImport) return put("msg", e.message);
      $("job").hidden = false; $("job").dataset.s = "bad"; put("job", e.message);
    }
  }

  function slotChange() {
    const t = (last.tunnels || []).find(t => t.name === $("slot").value), inUse = !!(t && t.up);
    $("newrow").hidden = $("slot").value !== "+";
    $("test").disabled = inUse; if (inUse) $("test").checked = true;
    put("testnote", inUse ? "This one is in use, so it's always tested. If the new conf doesn't work, the old one goes back."
      : "Cuts the VPN for a few seconds. If it doesn't work, nothing is changed.");
  }

  $("slot").onchange = slotChange;
  $("testbtn").onclick = () => run("/api/test", { all: true });
  $("refresh").onclick = () => run("/api/refresh");
  $("power").onclick = () => last.status && last.status.off ? run("/api/on")
    : confirm("Turn the VPN off? " + cap(last.devices) + " will use your normal connection.") && run("/api/off");
  $("logout").onclick = async () => { await api("/api/logout", {}); location.reload(); };
  $("import").onsubmit = async e => {
    e.preventDefault();
    const f = $("file").files[0];
    if (f && f.size > 16000) return put("msg", "That file is too big to be a WireGuard conf");
    const name = $("slot").value === "+" ? $("newname").value.trim().toLowerCase().replace(/\s+/g, "-") : $("slot").value;
    run("/api/import", { name, filename: f ? f.name : "", conf: f ? await f.text() : $("conf").value, test: $("test").checked });
  };
  document.addEventListener("visibilitychange", () => { if (!document.hidden) poll(); });
  poll();
}
