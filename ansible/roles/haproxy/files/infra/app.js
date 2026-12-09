// Infrastructure map (phase 15). Static data, kept in step with
// infra/proxmox/cts.list by tests/phase-15.sh (every CT must appear here).
"use strict";
const Z = {
  infra: {t: "Infrastructure (100-109)", c: "--z-infra"},
  corp: {t: "Corporate (110-119)", c: "--z-corp"},
  shop: {t: "Boutique (120-129)", c: "--z-shop"},
  dev: {t: "Dev (130-139)", c: "--z-dev"},
  mon: {t: "Supervision (140-149)", c: "--z-mon"},
};
// [ctid, name, zone, vCPU, RAM MB, disk GB, role]
const CTS = [
  [100, "test-01", "infra", 1, 512, 8, "Client de test : siege, nmap (SSH via :24132)"],
  [101, "dns-01", "infra", 1, 256, 4, "Unbound, zone nexicloud.sio (vues interne / maison)"],
  [102, "ansible-01", "infra", 1, 1024, 8, "Contrôleur Ansible, go-passbolt-cli"],
  [103, "passbolt-01", "infra", 2, 1536, 8, "Passbolt CE + MariaDB (Docker)"],
  [115, "corp-lb-01", "corp", 1, 256, 4, "HAProxy + Keepalived MASTER, TLS, fail2ban"],
  [116, "corp-lb-02", "corp", 1, 256, 4, "HAProxy + Keepalived BACKUP"],
  [111, "corp-web-01", "corp", 1, 256, 4, "Nginx, site Corporate statique"],
  [112, "corp-web-02", "corp", 1, 256, 4, "Nginx, site Corporate statique"],
  [113, "corp-web-03", "corp", 1, 256, 4, "Nginx, site Corporate statique"],
  [114, "corp-web-04", "corp", 1, 256, 4, "Nginx, site Corporate statique"],
  [123, "shop-web-01", "shop", 1, 768, 8, "Nginx + PHP-FPM, WooCommerce"],
  [124, "shop-web-02", "shop", 1, 768, 8, "Nginx + PHP-FPM, WooCommerce"],
  [121, "shop-db-master", "shop", 1, 768, 8, "MariaDB maître, binlogs GTID"],
  [122, "shop-db-slave", "shop", 1, 768, 8, "MariaDB esclave read_only, dumps"],
  [131, "git-01", "dev", 1, 512, 8, "Gitea (web :3000, SSH :2222)"],
  [132, "ci-01", "dev", 2, 1024, 10, "Gitea act_runner (mode host)"],
  [133, "staging-01", "dev", 2, 2048, 16, "Docker compose : nginx, php, mariadb"],
  [141, "monitor-01", "mon", 2, 1536, 16, "Prometheus, Alertmanager, blackbox, Grafana"],
  [142, "stress-01", "mon", 4, 1536, 8, "Banc de stress : console, Traefik, workers"],
];
const VHOSTS = [
  ["www.nexicloud.sio", "corp-web-01..04 :80 (round-robin)", "public"],
  ["boutique.nexicloud.sio", "shop-web-01/02 :80 (sessions collantes)", "public"],
  ["git.nexicloud.sio", "git-01 :3000 (+ SSH TCP :31913)", "public"],
  ["staging.nexicloud.sio", "staging-01 :80", "LAN + interne"],
  ["monitor.nexicloud.sio", "monitor-01 :3000 (Grafana)", "LAN + interne"],
  ["passbolt.nexicloud.sio", "passbolt-01 :8080", "LAN + interne"],
  ["stress.nexicloud.sio", "stress-01 :8000", "LAN + interne"],
  ["infra.nexicloud.sio", "cette page (servie par HAProxy)", "LAN + interne, mot de passe"],
];
const NAT = [
  ["80, 443 /tcp", "VIP 10.10.10.110", "Sites HTTP(S) via HAProxy"],
  ["53 /tcp+udp", "dns-01 10.10.10.101", "DNS, vue « maison »"],
  ["12256 /tcp", "VIP :8404", "Stats HAProxy (TLS, mot de passe)"],
  ["31913 /tcp", "VIP :31913", "Git SSH (Gitea)"],
  ["24132 /tcp", "test-01 :22", "SSH du CT de test"],
  ["8006 /tcp", "host", "Interface Proxmox VE"],
];
const STO = [
  ["local-lvm", "LVM-thin", "Disques des CT", "52 Gio"],
  ["local", "dir", "Templates, ISO", "34 Gio"],
  ["backup", "dir (/dev/sdb)", "vzdump, dumps MariaDB, binlogs", "63 Gio"],
];

const NS = "http://www.w3.org/2000/svg";
const svg = document.getElementById("map");
const col = v => `var(${v})`;
function el(tag, attrs, parent = svg, text) {
  const e = document.createElementNS(NS, tag);
  // var() is only reliable in CSS, not in SVG presentation attributes.
  for (const k in attrs) (k === "fill" || k === "stroke") ? e.style.setProperty(k, attrs[k]) : e.setAttribute(k, attrs[k]);
  if (text !== undefined) e.textContent = text;
  parent.appendChild(e);
  return e;
}
function box(x, y, w, h, stroke, fill = "var(--card)", r = 8, dash) {
  return el("rect", {x, y, width: w, height: h, rx: r, fill, stroke, "stroke-width": 1.5, ...(dash ? {"stroke-dasharray": dash} : {})});
}
function label(x, y, t, size = 13, weight = 600, fill) {
  return el("text", {x, y, "font-size": size, "font-weight": weight, ...(fill ? {style: `fill:${fill}`} : {})}, svg, t);
}
function card(x, y, w, h, title, lines, stroke) {
  box(x, y, w, h, stroke);
  label(x + 12, y + 20, title, 13, 700);
  lines.forEach((l, i) => label(x + 12, y + 38 + i * 16, l, 11.5, 400, "var(--ink2)"));
}
function edge(d, dash) {
  el("path", {d, fill: "none", stroke: "var(--edge)", "stroke-width": 1.6, "marker-end": "url(#arr)", ...(dash ? {"stroke-dasharray": "5 4"} : {})});
}
const defs = el("defs", {});
const m = el("marker", {id: "arr", viewBox: "0 0 10 10", refX: 9, refY: 5, markerWidth: 7, markerHeight: 7, orient: "auto-start-reverse"}, defs);
el("path", {d: "M0,0 L10,5 L0,10 z", fill: "var(--edge)"}, m);

// Home LAN / remote access.
box(20, 14, 1160, 64, "var(--line)", "transparent", 10, "6 4");
label(36, 36, "Réseau maison 192.168.1.0/24 (passerelle 192.168.1.1)", 13, 700);
label(36, 56, "Accès distant au node : Tailscale (100.67.158.62), Hamachi (25.3.194.86)", 11.5, 400, "var(--ink2)");
card(820, 22, 200, 48, "Poste client", ["navigateur, git, DNS"], "var(--z-host)");

// Proxmox node.
box(20, 96, 1160, 770, "var(--z-host)", "transparent", 12);
label(36, 120, "Node Proxmox « pve » · 192.168.1.222 · 8 vCPU · 9,7 Gio RAM · PVE 9", 14, 700);
card(36, 134, 360, 150, "nftables (table portfw)", ["DNAT 80, 443 → VIP 10.10.10.110", "DNAT 53 tcp/udp → dns-01", "DNAT 12256 → VIP:8404 (stats HAProxy)", "DNAT 31913 → VIP (Git SSH), 24132 → test-01:22", "MASQUERADE 10.10.10.0/24 → vmbr0", "pveproxy :8006, SSH :22"], "var(--z-host)");
card(420, 134, 360, 150, "Bridges", ["vmbr0 192.168.1.222/24 ← nic0 (LAN)", "vmbr1 10.10.10.1/24 · réseau interne PoC", "        (sans port physique, NAT par le host)", "vmbr2 172.16.1.1/16 · inutilisé", "tailscale0, ham0 · accès distant"], "var(--z-host)");
card(804, 134, 360, 150, "Services et stockage du host", ["local-lvm (LVM-thin) : disques des CT", "backup : /dev/sdb → /mnt/pve-backup", "vzdump 01:00 (critiques) + dumps MariaDB", "node_exporter 10.10.10.1:9100, chrony", "Uploads boutique : bind mount /srv/nexicloud"], "var(--z-host)");
edge("M920,70 C920,100 300,100 250,132");

// Internal network and zones.
box(30, 300, 1140, 552, "var(--line)", "transparent", 10);
label(46, 322, "vmbr1 · réseau interne 10.10.10.0/24 · passerelle 10.10.10.1 · DNS dns-01", 13, 700);
const ZX = {infra: 42, corp: 268, shop: 494, dev: 720, mon: 946}, ZW = 212, ZY = 336, NW = 188, NH = 50, STEP = 60;
const pos = {};
for (const z in ZX) {
  box(ZX[z], ZY, ZW, 504, col(Z[z].c), `color-mix(in srgb, ${col(Z[z].c)} 6%, transparent)`, 10);
  label(ZX[z] + 12, ZY + 22, Z[z].t, 12.5, 700, col(Z[z].c));
}
const row = {infra: 0, corp: 1, shop: 0, dev: 0, mon: 0};
function node(x, y, name, ip, role, color, ctid) {
  const g = el("g", {style: "cursor:pointer", "data-ct": ctid ?? ""});
  el("title", {}, g, `${name} · ${ip}\n${role}`);
  el("rect", {x, y, width: NW, height: NH, rx: 7, fill: "var(--card)", stroke: color, "stroke-width": 1.6}, g);
  el("rect", {x, y: y + 6, width: 4, height: NH - 12, rx: 2, fill: color}, g);
  el("text", {x: x + 12, y: y + 20, "font-size": 12.5, "font-weight": 700}, g, name);
  el("text", {x: x + NW - 8, y: y + 20, "font-size": 11, "text-anchor": "end", style: "fill:var(--ink2)"}, g, ip);
  el("text", {x: x + 12, y: y + 38, "font-size": 10.5, style: "fill:var(--ink2)"}, g, role.length > 31 ? role.slice(0, 30) + "…" : role);
  if (ctid) g.addEventListener("click", () => select(ctid));
  return g;
}
for (const [id, name, z, , , , role] of CTS) {
  const x = ZX[z] + 12, y = ZY + 34 + row[z]++ * STEP;
  pos[name] = {x, y};
  node(x, y, name, "." + id, role, col(Z[z].c), id);
}
// VRRP VIP at the top of the corporate zone.
node(ZX.corp + 12, ZY + 34, "VIP corp-vip", ".110", "VRRP, bascule < 5 s", col(Z.corp.c));
pos.vip = {x: ZX.corp + 12, y: ZY + 34};

const mid = (p, side) => side === "l" ? [p.x, p.y + NH / 2] : side === "r" ? [p.x + NW, p.y + NH / 2] : side === "t" ? [p.x + NW / 2, p.y] : [p.x + NW / 2, p.y + NH];
// NAT -> VIP, NAT -> dns-01, NAT -> test-01.
edge(`M330,284 C330,330 ${pos.vip.x + 60},${pos.vip.y - 40} ${pos.vip.x + 60},${pos.vip.y}`);
const dn = mid(pos["dns-01"], "r");
edge(`M250,284 C258,320 262,${dn[1]} ${dn[0] + 2},${dn[1]}`);
edge(`M110,284 C110,330 110,340 110,${pos["test-01"].y}`);
// VIP -> load-balancers (VRRP).
const v = mid(pos.vip, "l");
for (const lb of ["corp-lb-01", "corp-lb-02"]) {
  const t = mid(pos[lb], "l");
  edge(`M${v[0]},${v[1]} C${v[0] - 14},${v[1]} ${t[0] - 14},${t[1]} ${t[0]},${t[1]}`, true);
}
// HAProxy -> backends.
const lb = mid(pos["corp-lb-02"], "b");
edge(`M${lb[0]},${lb[1]} L${lb[0]},${pos["corp-web-01"].y}`);
for (const t of ["shop-web-01"]) {
  const p = mid(pos[t], "l");
  edge(`M${pos["corp-lb-01"].x + NW},${pos["corp-lb-01"].y + 26} C${p[0] - 40},${pos["corp-lb-01"].y + 26} ${p[0] - 30},${p[1]} ${p[0]},${p[1]}`);
}
const pb = mid(pos["passbolt-01"], "r");
edge(`M${pos["corp-lb-02"].x},${pos["corp-lb-02"].y + 26} C${pb[0] + 20},${pos["corp-lb-02"].y + 26} ${pb[0] + 30},${pb[1]} ${pb[0]},${pb[1]}`);
// Shop: web -> master, master -> slave (replication).
const sw = mid(pos["shop-web-02"], "b"), dm = mid(pos["shop-db-master"], "t"), db = mid(pos["shop-db-master"], "b"), ds = mid(pos["shop-db-slave"], "t");
edge(`M${sw[0]},${sw[1]} L${dm[0]},${dm[1]}`);
edge(`M${db[0]},${db[1]} L${ds[0]},${ds[1]}`, true);
// Dev: git -> ci -> staging.
for (const [a, b] of [["git-01", "ci-01"], ["ci-01", "staging-01"]]) {
  const s = mid(pos[a], "b"), t = mid(pos[b], "t");
  edge(`M${s[0]},${s[1]} L${t[0]},${t[1]}`);
}
// Notes.
const notes = [
  [ZX.corp + 12, "HAProxy route aussi git, staging,", "monitor, passbolt, stress et infra"],
  [ZX.shop + 12, "3306 depuis shop-web, réplication GTID", "vers l'esclave (pointillés)"],
  [ZX.dev + 12, "push → Gitea Actions → ci-01", "déploie staging, puis prod via Ansible"],
  [ZX.mon + 12, "Prometheus scrape :9100 de tous", "les CT, HAProxy, MariaDB, Traefik"],
];
for (const [x, a, b] of notes) {
  label(x, ZY + 470, a, 10.5, 400, "var(--ink2)");
  label(x, ZY + 486, b, 10.5, 400, "var(--ink2)");
}

// Tables.
function fill(id, rows, map) {
  const tb = document.querySelector(`#${id} tbody`);
  for (const r of rows) {
    const tr = document.createElement("tr");
    tr.innerHTML = map(r);
    tb.appendChild(tr);
  }
}
const esc = s => String(s).replace(/[&<>]/g, c => ({"&": "&amp;", "<": "&lt;", ">": "&gt;"})[c]);
fill("cts", [...CTS].sort((a, b) => a[0] - b[0]), ([id, n, z, c, r, d, role]) =>
  `<td>${id}</td><td><b>${n}</b></td><td><code>10.10.10.${id}</code></td><td><span class="dot" style="background:${col(Z[z].c)}"></span>${esc(Z[z].t.split(" (")[0])}</td><td>${esc(role)}</td><td class="n">${c}</td><td class="n">${r >= 1024 ? (r / 1024).toLocaleString("fr") + " Gio" : r + " Mio"}</td><td class="n">${d} Gio</td>`);
document.querySelectorAll("#cts tbody tr").forEach((tr, i) => tr.id = "ct-" + [...CTS].sort((a, b) => a[0] - b[0])[i][0]);
fill("vhosts", VHOSTS, r => r.map((c, i) => `<td>${i ? esc(c) : `<code>${c}</code>`}</td>`).join(""));
fill("nat", NAT, r => r.map(c => `<td>${esc(c)}</td>`).join(""));
fill("sto", STO, ([a, b, c, d]) => `<td><code>${a}</code></td><td>${b}</td><td>${c}</td><td class="n">${d}</td>`);
function select(id) {
  document.querySelectorAll("#cts tr.hl").forEach(t => t.classList.remove("hl"));
  const tr = document.getElementById("ct-" + id);
  tr.classList.add("hl");
  tr.scrollIntoView({behavior: "smooth", block: "center"});
}

// KPIs.
const sum = i => CTS.reduce((s, r) => s + r[i], 0);
const k = [[CTS.length, "conteneurs LXC"], [sum(3), "vCPU alloués (8 sur le node)"], [(sum(4) / 1024).toLocaleString("fr", {maximumFractionDigits: 1}) + " Gio", "RAM allouée (9,7 Gio)"], [sum(5) + " Gio", "disques des CT"], [VHOSTS.length, "sites via HAProxy"]];
document.getElementById("kpis").innerHTML = k.map(([v, t]) => `<div class="kpi"><b>${v}</b><span>${t}</span></div>`).join("");
