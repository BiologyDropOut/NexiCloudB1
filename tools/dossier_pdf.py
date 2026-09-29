#!/usr/bin/env python3
"""Dossier technique complet du PoC NexiCloud (PDF), généré depuis le dépôt Git.

Usage : tools/dossier_pdf.sh [fichier.pdf]   (le wrapper fournit ReportLab)
Contenu : README, architecture, déroulé et correctifs par phase (TASKS.md et
rapports de tests), sécurité et RGPD, runbooks, commandes, historique Git et
code source intégral. Le vault chiffré n'est jamais reproduit.
"""
import re
import subprocess
import sys
from datetime import date
from pathlib import Path
from xml.sax.saxutils import escape

from reportlab.lib import colors
from reportlab.lib.enums import TA_CENTER
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (BaseDocTemplate, Frame, KeepTogether, PageBreak, PageTemplate,
                                Paragraph, Preformatted, Spacer, Table, TableStyle)
from reportlab.platypus.tableofcontents import TableOfContents

REPO = Path(__file__).resolve().parents[1]
OUT = Path(sys.argv[1] if len(sys.argv) > 1 else "NexiCloud-dossier-technique.pdf")
F = "/usr/share/fonts/truetype/dejavu/"
pdfmetrics.registerFont(TTFont("Sans", F + "DejaVuSans.ttf"))
pdfmetrics.registerFont(TTFont("Sans-Bold", F + "DejaVuSans-Bold.ttf"))
pdfmetrics.registerFont(TTFont("Mono", F + "DejaVuSansMono.ttf"))
pdfmetrics.registerFont(TTFont("Mono-Bold", F + "DejaVuSansMono-Bold.ttf"))
pdfmetrics.registerFontFamily("Sans", normal="Sans", bold="Sans-Bold", italic="Sans", boldItalic="Sans-Bold")
pdfmetrics.registerFontFamily("Mono", normal="Mono", bold="Mono-Bold", italic="Mono", boldItalic="Mono-Bold")

ACCENT = colors.HexColor("#1f4e8c")
GREY = colors.HexColor("#f2f4f7")
BORDER = colors.HexColor("#c9d1dc")
S = {
    "body": ParagraphStyle("body", fontName="Sans", fontSize=8.8, leading=12, spaceAfter=4),
    "li": ParagraphStyle("li", fontName="Sans", fontSize=8.8, leading=11.5, leftIndent=12, bulletIndent=3, spaceAfter=1.5),
    "quote": ParagraphStyle("quote", fontName="Sans", fontSize=8.5, leading=11.5, leftIndent=10, textColor=colors.HexColor("#444444"),
                            borderPadding=4, backColor=colors.HexColor("#f7f7f2"), spaceAfter=5),
    "cell": ParagraphStyle("cell", fontName="Sans", fontSize=7, leading=8.8),
    "cellh": ParagraphStyle("cellh", fontName="Sans-Bold", fontSize=7, leading=8.8, textColor=colors.white),
    "code": ParagraphStyle("code", fontName="Mono", fontSize=6.6, leading=8, backColor=GREY, borderColor=BORDER,
                           borderWidth=0.4, borderPadding=3, spaceBefore=2, spaceAfter=6),
    "src": ParagraphStyle("src", fontName="Mono", fontSize=6.3, leading=7.6),
    "part": ParagraphStyle("part", fontName="Sans-Bold", fontSize=22, leading=28, textColor=ACCENT, spaceBefore=60, spaceAfter=18),
    "h1": ParagraphStyle("h1", fontName="Sans-Bold", fontSize=15, leading=19, textColor=ACCENT, spaceBefore=6, spaceAfter=8),
    "h2": ParagraphStyle("h2", fontName="Sans-Bold", fontSize=11.5, leading=15, textColor=ACCENT, spaceBefore=9, spaceAfter=4),
    "h3": ParagraphStyle("h3", fontName="Sans-Bold", fontSize=9.8, leading=13, spaceBefore=7, spaceAfter=3),
    "h4": ParagraphStyle("h4", fontName="Sans-Bold", fontSize=9, leading=12, spaceBefore=5, spaceAfter=2),
    "file": ParagraphStyle("file", fontName="Mono-Bold", fontSize=8.5, leading=11, textColor=colors.white, backColor=ACCENT,
                           borderPadding=(3, 4, 3, 4), spaceBefore=8, spaceAfter=3),
    "note": ParagraphStyle("note", fontName="Sans", fontSize=7.5, leading=10, textColor=colors.HexColor("#555555"), spaceAfter=6),
    "title": ParagraphStyle("title", fontName="Sans-Bold", fontSize=28, leading=34, alignment=TA_CENTER, textColor=ACCENT),
    "subtitle": ParagraphStyle("subtitle", fontName="Sans", fontSize=13, leading=18, alignment=TA_CENTER),
    "center": ParagraphStyle("center", fontName="Sans", fontSize=9.5, leading=14, alignment=TA_CENTER),
    "toc0": ParagraphStyle("toc0", fontName="Sans-Bold", fontSize=10, leading=15, spaceBefore=6),
    "toc1": ParagraphStyle("toc1", fontName="Sans", fontSize=8.5, leading=11, leftIndent=14),
}
WIDTH = A4[0] - 36 * mm

# Emojis absent from DejaVu: replaced by glyphs it has.
EMOJI = {"✅": "✔", "⚠️": "⚠", "⚠": "⚠", "🔒": "[filtré]", "⬜": "☐", "🔄": "…", "🔴": "●", "🟠": "●", "🟡": "●",
         "❌": "✘", "🤖": "", "️": ""}


def clean(t):
    for k, v in EMOJI.items():
        t = t.replace(k, v)
    return re.sub(r"[\U0001F000-\U0001FFFF]", "", t)


def inline(t):
    """Markdown inline -> ReportLab mini-HTML."""
    t = clean(t)
    t = re.sub(r"!\[([^\]]*)\]\([^)]*\)", r"[image : \1]", t)
    t = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1", t)
    parts = re.split(r"(`[^`]+`)", t)
    out = []
    for p in parts:
        if p.startswith("`") and p.endswith("`") and len(p) > 1:
            out.append('<font name="Mono" size="7.6" color="#8a1f3d">' + escape(p[1:-1]) + "</font>")
            continue
        p = escape(p)
        p = re.sub(r"!\[([^\]]*)\]\([^)]*\)", r"[image : \1]", p)
        p = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1", p)
        p = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", p)
        p = re.sub(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])", r"<i>\1</i>", p)
        out.append(p)
    return "".join(out)


def wrap_lines(text, width):
    lines = []
    for line in clean(text).expandtabs(4).split("\n"):
        while len(line) > width:
            lines.append(line[:width])
            line = "  ↪ " + line[width:]
        lines.append(line)
    return "\n".join(lines)


def code_block(text, width=128, style="code"):
    return Preformatted(wrap_lines(text.rstrip("\n"), width), S[style])


def md_table(rows):
    def cells(r):
        r = r.strip()
        if r.startswith("|"):
            r = r[1:]
        if r.endswith("|"):
            r = r[:-1]
        return [c.strip() for c in re.split(r"(?<!\\)\|", r)]
    head = cells(rows[0])
    body = [cells(r) for r in rows[2:]]
    n = len(head)
    body = [(b + [""] * n)[:n] for b in body]
    lens = [max([len(head[i])] + [len(b[i]) for b in body]) for i in range(n)]
    # Width by content, but never narrower than the longest word of the column.
    words = [max([len(w) for c in [head[i]] + [b[i] for b in body] for w in re.sub(r"[`*]", "", c).split()] or [4])
             for i in range(n)]
    want = [max(min(L, 55), min(words[i], 28) * 1.35) + 6 for i, L in enumerate(lens)]
    widths = [WIDTH * w / sum(want) for w in want]
    data = [[Paragraph(inline(c), S["cellh"]) for c in head]]
    data += [[Paragraph(inline(c), S["cell"]) for c in b] for b in body]
    tbl = Table(data, colWidths=widths, repeatRows=1)
    tbl.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, 0), ACCENT), ("VALIGN", (0, 0), (-1, -1), "TOP"),
        ("GRID", (0, 0), (-1, -1), 0.3, BORDER), ("ROWBACKGROUNDS", (0, 1), (-1, -1), [colors.white, GREY]),
        ("LEFTPADDING", (0, 0), (-1, -1), 3), ("RIGHTPADDING", (0, 0), (-1, -1), 3),
        ("TOPPADDING", (0, 0), (-1, -1), 2), ("BOTTOMPADDING", (0, 0), (-1, -1), 2)]))
    return [tbl, Spacer(1, 6)]


def markdown(text, shift=0, toc_level=None):
    """Mini Markdown renderer: headings, paragraphs, lists, quotes, code, tables."""
    story, para, lines = [], [], text.split("\n")
    first_heading = True

    def flush():
        if para:
            story.append(Paragraph(inline(" ".join(para)), S["body"]))
            para.clear()
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith("```"):
            flush()
            lang = line[3:].strip()
            j = i + 1
            while j < len(lines) and not lines[j].startswith("```"):
                j += 1
            if lang == "mermaid":
                story.append(Paragraph("<i>Diagramme Mermaid (source, rendu graphique dans GitHub) :</i>", S["note"]))
            story.append(code_block("\n".join(lines[i + 1:j])))
            i = j + 1
            continue
        m = re.match(r"^(#{1,4})\s+(.*)", line)
        if m:
            flush()
            lvl = min(len(m.group(1)) + shift, 4)
            txt = inline(m.group(2))
            p = Paragraph(txt, S[f"h{lvl}"])
            if toc_level is not None and first_heading:
                p.toc_level = toc_level
                first_heading = False
            story.append(p)
            i += 1
            continue
        if line.strip().startswith("|") and i + 1 < len(lines) and re.match(r"^\s*\|?\s*:?-{2,}", lines[i + 1]):
            flush()
            j = i
            while j < len(lines) and lines[j].strip().startswith("|"):
                j += 1
            story += md_table(lines[i:j])
            i = j
            continue
        m = re.match(r"^(\s*)([-*]|\d+\.)\s+(.*)", line)
        if m:
            flush()
            indent = len(m.group(1)) // 2
            item = m.group(3)
            j = i + 1
            while j < len(lines) and lines[j].startswith("   ") and not re.match(r"^\s*([-*]|\d+\.)\s", lines[j]) \
                    and not lines[j].strip().startswith("```") and lines[j].strip():
                item += " " + lines[j].strip()
                j += 1
            bullet = "•" if m.group(2) in "-*" else m.group(2)
            st = ParagraphStyle("li%d" % indent, parent=S["li"], leftIndent=12 + 12 * indent, bulletIndent=3 + 12 * indent)
            story.append(Paragraph(inline(item), st, bulletText=bullet))
            i = j
            continue
        if line.startswith(">"):
            flush()
            q = []
            while i < len(lines) and lines[i].startswith(">"):
                q.append(lines[i].lstrip("> "))
                i += 1
            story.append(Paragraph(inline(" ".join(q)), S["quote"]))
            continue
        if not line.strip():
            flush()
        else:
            para.append(line.strip())
        i += 1
    flush()
    return story


def git(*args):
    return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True, check=True).stdout


def part(title):
    p = Paragraph(title, S["part"])
    p.toc_level = 0
    return [PageBreak(), p]


def chapter_file(rel, shift=0):
    text = (REPO / rel).read_text(encoding="utf-8")
    story = [Paragraph(f"Source : {escape(rel)}", S["note"])]
    return markdown(text, shift=shift, toc_level=1) + story


class Doc(BaseDocTemplate):
    def __init__(self, path, **kw):
        super().__init__(str(path), pagesize=A4, leftMargin=18 * mm, rightMargin=18 * mm, topMargin=18 * mm,
                         bottomMargin=16 * mm, title="NexiCloud : dossier technique complet du PoC",
                         author="ArchiSIO", subject="PoC d'infrastructure NexiCloud", **kw)
        frame = Frame(self.leftMargin, self.bottomMargin, self.width, self.height, id="f")
        self.addPageTemplates([PageTemplate(id="p", frames=[frame], onPage=self.decorate)])

    def decorate(self, canv, doc):
        if doc.page == 1:
            return
        canv.saveState()
        canv.setFont("Sans", 7)
        canv.setFillColor(colors.HexColor("#777777"))
        canv.drawString(18 * mm, A4[1] - 11 * mm, "NexiCloud : dossier technique complet du PoC (ArchiSIO)")
        canv.drawRightString(A4[0] - 18 * mm, A4[1] - 11 * mm, f"v1.0 · {date.today():%d/%m/%Y}")
        canv.drawRightString(A4[0] - 18 * mm, 9 * mm, f"Page {doc.page}")
        canv.setStrokeColor(BORDER)
        canv.line(18 * mm, A4[1] - 12.5 * mm, A4[0] - 18 * mm, A4[1] - 12.5 * mm)
        canv.restoreState()

    def afterFlowable(self, f):
        lvl = getattr(f, "toc_level", None)
        if lvl is not None:
            text = re.sub(r"<[^>]+>", "", f.getPlainText())
            key = f"h{id(f)}"
            self.canv.bookmarkPage(key)
            self.canv.addOutlineEntry(text, key, level=lvl, closed=lvl > 0)
            self.notify("TOCEntry", (lvl, text, self.page, key))


def cover():
    head = git("log", "-1", "--format=%h %cd", "--date=format:%d/%m/%Y %H:%M").strip()
    tags = git("tag", "--list", "--sort=creatordate").split()
    n_commits = git("rev-list", "--count", "HEAD").strip()
    files = [f for f in git("ls-files").split("\n") if f]
    return [
        Spacer(1, 55 * mm), Paragraph("NexiCloud", S["title"]), Spacer(1, 6),
        Paragraph("Proof of Concept d'infrastructure", S["subtitle"]),
        Paragraph("Dossier technique complet : architecture, déroulé, correctifs, commandes et code source", S["subtitle"]),
        Spacer(1, 25 * mm),
        Paragraph("Réalisé par <b>ArchiSIO</b> pour <b>NexiCloud</b> · node Proxmox VE 9 unique · 17 conteneurs LXC", S["center"]),
        Paragraph(f"Dépôt BiologyDropOut/NexiCloudB1 · release <b>v1.0</b> · commit {escape(head)}", S["center"]),
        Paragraph(f"{n_commits} commits · {len(files)} fichiers versionnés · tags : {', '.join(tags)}", S["center"]),
        Spacer(1, 25 * mm),
        Paragraph(f"Généré le {date.today():%d/%m/%Y} depuis le dépôt Git. Les secrets (vault Ansible chiffré, mots de passe, "
                  "tokens) ne figurent pas dans ce document.", S["note"]),
    ]


def reading_guide():
    return [PageBreak(), Paragraph("Guide de lecture", S["h1"]), *markdown("""
Ce dossier rassemble **tout ce qui a été mis en place** pour le PoC NexiCloud. Il est généré automatiquement à partir du dépôt Git, qui reste la source de vérité.

| Partie | Contenu |
|---|---|
| 1. Présentation | README : besoins, architecture en bref, prérequis, déploiement, services et URL |
| 2. Architecture et conception | Schémas et matrice des flux, plan d'adressage, audit initial du node, choix du serveur Git |
| 3. Déroulé du projet, phase par phase | Pour chaque phase : tâches et critères d'acceptation (`TASKS.md`), puis rapport de tests avec **les incidents rencontrés et les correctifs apportés** |
| 4. Sécurité, RGPD et performance | Audit de sécurité (nmap, lynis) et plan de remédiation, correspondance RGPD, rapport de montée en charge |
| 5. Exploitation (runbooks) | Procédures : bascule, promotion de la base, sauvegarde et restauration, HTTPS, anti-DDoS, ajout d'une boutique… |
| 6. Commandes | Commandes de déploiement et d'exploitation, et interventions manuelles faites sur le node en dehors des scripts |
| 7. Historique Git | Les commits, avec leur message complet et les fichiers modifiés : chaque correctif y est tracé |
| 8. Code source | L'intégralité des fichiers versionnés : scripts, rôles et playbooks Ansible, templates, Docker, tests |

Les diagrammes Mermaid sont reproduits sous forme de source : ils sont rendus graphiquement sur GitHub, et une version modifiable existe dans `docs/architecture.drawio`. Les graphiques SVG du test de charge ne sont pas intégrés, mais leurs données chiffrées figurent dans les tableaux du rapport.
""")]


MANUAL = """
# Commandes de déploiement et d'exploitation

Tout le PoC se déploie et se vérifie depuis le host Proxmox, en root, à la racine du dépôt :

```bash
cd /root/NexiCloudB1
DEPLOY_NETWORK=1 make deploy     # 1er déploiement (crée aussi vmbr1, le NAT et les redirections)
make deploy                      # relance idempotente : ne reconstruit que ce qui manque
make test                        # non-régression complète (tests/run_all.sh, ≈ 17 min)
make lint                        # pre-commit (gitleaks, shellcheck, yamllint, hadolint) + ansible-lint
make audit                       # lynis et fichiers en écriture à tous sur les 17 CT
infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml              # ré-appliquer la configuration
infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml --limit shop_web
tests/phase-05.sh                # une phase de test
tests/load/charge.sh             # test de montée en charge (manuel)
systemd-run --unit=nexicloud-run-all --working-directory=$PWD tests/run_all.sh   # sans dépendre du terminal
```

Étapes enchaînées par `make deploy` (`infra/proxmox/deploy.sh`) :

```bash
infra/proxmox/install_tools.sh          # outillage du host
infra/proxmox/setup_time.sh             # chrony (horloge commune aux CT)
infra/proxmox/setup_network.sh          # vmbr1 + NAT + redirections (DEPLOY_NETWORK=1 seulement)
infra/proxmox/create_api_token.sh       # pool nexicloud, agent@pve et token API
infra/proxmox/create_ct.sh 101 dns-01 256 4 --nameserver 1.1.1.1
infra/proxmox/bootstrap_ansible.sh      # contrôleur ansible-01 (dépôt monté en lecture seule)
ansible-playbook playbooks/site.yml --limit dns-01          # DNS d'abord
infra/proxmox/create_ct.sh <ctid> <hostname> <ram> <disk> [options]   # pour chaque ligne de cts.list
infra/proxmox/setup_shop_storage.sh     # uploads partagés de la boutique
ansible-playbook playbooks/bootstrap.yml --limit <nouveaux CT>
infra/proxmox/create_ca.sh              # CA interne (réutilisée si déjà dans le dépôt et le vault)
infra/proxmox/setup_host_monitoring.sh  # node_exporter du host
ansible-playbook playbooks/site.yml     # configuration complète des 17 CT
infra/proxmox/setup_backup.sh           # jobs vzdump, dumps, binlogs, uploads
```

# Interventions manuelles sur le node (hors scripts)

Ces actions ont été faites à la main, par l'agent ou avec l'humain, pendant les phases 9 à 12. Elles sont listées ici pour être complètes. Les phases 0 à 8 ont été menées lors de sessions précédentes : leurs actions sont décrites dans les rapports de tests de la partie 3 et dans l'historique Git (partie 7).

## Disque de sauvegarde (phase 9, validé par l'humain)

```bash
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL ; wipefs -n /dev/sdb ; blkid /dev/sdb   # disque vide ?
cp /etc/fstab backups/fstab-<date>
mkfs.ext4 -q -L pve-backup /dev/sdb
mkdir -p /mnt/pve-backup
echo 'LABEL=pve-backup /mnt/pve-backup ext4 defaults,nofail 0 2' >> /etc/fstab
systemctl daemon-reload && mount /mnt/pve-backup
pvesm add dir backup --path /mnt/pve-backup --content backup --is_mountpoint yes
# vérification après redémarrage du node (fait par l'humain)
findmnt /mnt/pve-backup ; pvesm status | grep backup
```

## Snapshots avant chaque tâche (boucle de CLAUDE.md)

```bash
pct snapshot 121 pre-9-1-backup ; pct snapshot 122 pre-9-1-backup
for ct in 115 116 131 132 133 141; do pct snapshot $ct pre-10-1-https; done
for ct in 115 116 100; do pct snapshot $ct pre-10-2-antiddos; done
for ct in 101 102 111 115 116 121 122 123 124 131 132 133 141 100; do pct snapshot $ct pre-10-4-audit; done
pct snapshot 121 pre-fix-crash-safety ; pct snapshot 122 pre-fix-crash-safety ; pct snapshot 121 pre-12-1-hpos
```

## Sauvegardes et restauration (phase 9)

```bash
infra/proxmox/setup_backup.sh                       # deux fois : la 2e ne change rien
systemctl start nexicloud-backup-{db,binlogs,files}.service
vzdump 121,122,131,101,102,111,112,113,114,115,116,123,124,132,133,141 --storage backup --mode snapshot \\
  --compress zstd --notes-template '{{guestname}}'  # 1re sauvegarde complète : 7,0 Gio en 4 min 20 s
pct restore 149 <vzdump de 121> --storage local-lvm --pool nexicloud   # mesure du RTO : 8 s, CT jamais démarré
ansible-playbook playbooks/monitoring.yml           # règles BackupTooOld et BinlogArchiveLate
```

## HTTPS et port 443 (phase 10.1, ouverture validée par l'humain)

```bash
infra/proxmox/create_ca.sh                          # CA interne, clé ajoutée au vault
chmod 0644 ansible/group_vars/all/vault.yml         # ansible-vault l'avait réécrit en 0600
iptables-save > backups/iptables-<date>.rules ; nft list ruleset > backups/nft-ruleset-<date>.nft
infra/proxmox/nat/nft-portfw.sh -y add tcp 10.10.10.110 443 443 && infra/proxmox/nat/nft-portfw.sh apply
curl --cacert ansible/pki/nexicloud-ca.pem --resolve www.nexicloud.sio:443:192.168.1.222 https://www.nexicloud.sio/
openssl s_client -connect 192.168.1.222:443 -servername www.nexicloud.sio -tls1_1   # refusé
```

## Anti-DDoS et charge (phases 10.2 et 10.3)

```bash
pct exec 100 -- siege -c 200 -t 30S -b https://www.nexicloud.sio/      # attaque simulée
pct exec 115 -- fail2ban-client status haproxy-ratelimit
pct exec 115 -- fail2ban-client set haproxy-ratelimit unbanip 10.10.10.100
fail2ban-regex /tmp/hap.log /etc/fail2ban/filter.d/haproxy-ratelimit.conf   # mise au point du filtre
echo "add acl /etc/haproxy/trusted_src.acl 10.10.10.100" | socat stdio /run/haproxy/admin.sock   # exemption à chaud
echo "set server be_corp_web/corp-web-04 state maint" | socat stdio /run/haproxy/admin.sock      # « avant scale-out »
pct set 100 --cores 4 ; ... ; pct set 100 --cores 1    # client de charge, rétabli après le test
```

## Audit de sécurité (phase 10.4)

```bash
pct exec 100 -- nmap -Pn -sS -p- --min-rate 3000 -T4 --open 192.168.1.222
pct exec 100 -- nmap -Pn -sU --top-ports 30 -T4 --open 192.168.1.222
pct exec 100 -- nmap -Pn -sS -p- --min-rate 3000 -T4 --open 10.10.10.1,100-149
infra/proxmox/ansible.sh ansible-playbook playbooks/audit.yml           # avant et après correction
```

## Réparation après la coupure brutale du node (2026-09-28)

```bash
pct exec 122 -- mariadb -e 'SHOW SLAVE STATUS\\G'              # relay log tronqué, réplication arrêtée
pct exec 122 -- mariadb -e "STOP SLAVE; RESET SLAVE; START SLAVE;"   # repart de gtid_slave_pos (InnoDB)
for t in wp_posts wp_postmeta wp_options wp_users; do          # contrôle maître / esclave
  pct exec 121 -- mariadb -Nse "CHECKSUM TABLE wordpress.$t"; pct exec 122 -- mariadb -Nse "CHECKSUM TABLE wordpress.$t"
done
vzdump 121,122,131 ... ; vzdump 101,102,111,... ...           # sauvegardes manquées pendant que le node était éteint
```

## Reconstruction depuis zéro (phase 12.1, validée par l'humain)

```bash
vzdump <les 16 CT> --storage backup --mode snapshot --compress zstd --notes-template 'avant-12.1 {{guestname}}'
for ct in 100 101 111 112 113 114 115 116 121 122 123 124 131 132 133 141; do
  pct stop $ct ; pct destroy $ct --purge 1
done
systemd-run --unit=nexicloud-rebuild4 --working-directory=/root/NexiCloudB1 make deploy   # 4 tentatives
# reprise de l'essai 3 : vraie clé SSH de Gitea lue dans git-01 (canal de confiance) puis épinglée
key=$(pct exec 131 -- cat /var/lib/gitea/data/ssh/gitea.ed25519.pub | awk '{print $1, $2}')
pct exec 102 -- su - nexiadmin -c "ssh-keygen -R '[git.nexicloud.sio]:31913'; echo '[git.nexicloud.sio]:31913 $key' >> ~/.ssh/known_hosts"
systemd-run --unit=nexicloud-run-all --working-directory=/root/NexiCloudB1 make test    # vert (17 min 42 s)
git tag -a v1.0 -m "NexiCloud PoC v1.0" && git push origin v1.0
gh release create v1.0 --title "NexiCloud PoC v1.0" --notes-file release-notes.md   # refusé : droits du token gh
```
"""


def history():
    story = []
    log = git("log", "--reverse", "--format=@@@%h|%ad|%s%n%b", "--date=format:%d/%m/%Y %H:%M", "--stat=110")
    tags = {}
    for line in git("tag", "--list", "--format=%(refname:short) %(*objectname:short)%(objectname:short)").split("\n"):
        if line:
            name, sha = line.split(" ", 1)
            tags.setdefault(git("rev-parse", "--short", name + "^{}").strip(), []).append(name)
    for block in log.split("@@@")[1:]:
        head, _, rest = block.partition("\n")
        sha, when, subject = head.split("|", 2)
        tag = f"  [tag : {', '.join(tags[sha])}]" if sha in tags else ""
        body = rest.strip("\n")
        story.append(KeepTogether([
            Paragraph(f'<font name="Mono-Bold">{sha}</font> · {when} · <b>{inline(subject)}</b>'
                      f'<font color="#1f4e8c">{escape(tag)}</font>', S["h4"])]))
        if body:
            story.append(code_block(body, width=130))
    return story


def sources():
    story = []
    skip_ext = (".svg", ".drawio", ".pyc", ".png")
    files = [f for f in git("ls-files").split("\n") if f]
    rendered_md = set()  # Markdown already rendered in parts 1 to 5
    for f in files:
        if f.endswith(".md") and (f.startswith("docs/") or f in ("README.md", "TASKS.md")):
            rendered_md.add(f)
    groups = {}
    for f in files:
        if f.endswith(skip_ext) or f in rendered_md or (REPO / f).is_dir():
            continue
        top = f.split("/")[0] if "/" in f else "(racine)"
        if f.startswith("ansible/roles/"):
            top = "ansible/roles/" + f.split("/")[2]
        elif f.startswith("ansible/"):
            top = "ansible (inventaire, variables, playbooks)"
        elif f.startswith("infra/"):
            top = "infra/proxmox"
        groups.setdefault(top, []).append(f)
    order = ["(racine)", "infra/proxmox", "ansible (inventaire, variables, playbooks)"] + \
            sorted(k for k in groups if k.startswith("ansible/roles/")) + \
            [k for k in ("docker", "tests", "tools", ".github", "docs") if k in groups]
    order += [k for k in groups if k not in order]
    for g in order:
        h = Paragraph(escape(g), S["h1"])
        h.toc_level = 1
        story += [PageBreak(), h]
        for f in groups[g]:
            path = REPO / f
            story.append(Paragraph(escape(f), S["file"]))
            if f.endswith("vault.yml"):
                first = path.read_text().split("\n")[0]
                story.append(Paragraph(f"Fichier chiffré par ansible-vault (en-tête <font name='Mono'>{escape(first)}</font>, "
                                       f"{path.stat().st_size} octets) : contenu volontairement omis (secrets).", S["note"]))
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                story.append(Paragraph("Fichier binaire : omis.", S["note"]))
                continue
            numbered = "\n".join(f"{i:4d}  {l}" for i, l in enumerate(text.rstrip("\n").split("\n"), 1))
            story.append(code_block(numbered, width=132, style="src"))
    return story


def main():
    story = cover()
    toc = TableOfContents()
    toc.levelStyles = [S["toc0"], S["toc1"]]
    story += [PageBreak(), Paragraph("Sommaire", S["h1"]), toc]
    story += reading_guide()

    story += part("1. Présentation du PoC")
    story += chapter_file("README.md")
    story += part("2. Architecture et conception")
    for f in ("docs/architecture.md", "docs/ip-plan.md", "docs/00-audit.md", "docs/choix-serveur-git.md"):
        story += [PageBreak()] + chapter_file(f)

    story += part("3. Déroulé du projet, phase par phase")
    tasks = (REPO / "TASKS.md").read_text(encoding="utf-8")
    phases = re.split(r"(?m)^## ", tasks)[1:]
    for ph in phases:
        m = re.match(r"Phase (\d+)", ph)
        if not m:
            continue
        n = int(m.group(1))
        h = Paragraph(inline(ph.split("\n")[0]), S["h1"])
        h.toc_level = 1
        story += [PageBreak(), h, Paragraph("Tâches et critères d'acceptation (TASKS.md)", S["h2"])]
        story += markdown("\n".join(ph.split("\n")[1:]).replace("---", ""), shift=1)
        rep = REPO / f"docs/test-reports/phase-{n:02d}.md"
        if rep.exists():
            story += [Paragraph("Rapport de tests, incidents et correctifs", S["h2"])]
            story += markdown(rep.read_text(encoding="utf-8"), shift=1)

    story += part("4. Sécurité, RGPD et performance")
    for f in ("docs/audit-securite.md", "docs/rgpd.md", "docs/test-reports/charge.md"):
        story += [PageBreak()] + chapter_file(f)

    story += part("5. Exploitation : runbooks")
    for f in sorted((REPO / "docs/runbooks").glob("*.md")):
        story += [PageBreak()] + chapter_file(str(f.relative_to(REPO)))

    story += part("6. Commandes")
    chunks, cur, fence = [], [], False
    for line in MANUAL.strip().split("\n"):
        if line.startswith("```"):
            fence = not fence
        if not fence and line.startswith("# ") and cur:
            chunks.append("\n".join(cur))
            cur = []
        cur.append(line)
    chunks.append("\n".join(cur))
    for i, chunk in enumerate(chunks):
        story += ([PageBreak()] if i else []) + markdown(chunk, toc_level=1)

    story += part("7. Historique Git : commits et correctifs")
    h = Paragraph("Commits dans l'ordre chronologique", S["h1"])
    h.toc_level = 1
    story += [h, Paragraph("Chaque entrée : identifiant, date, titre (Conventional Commits), puis le message détaillé et les "
                           "fichiers modifiés. Le changelog de la release v1.0 (CHANGELOG.md) regroupe ces commits par phase "
                           "et par type (fonctionnalités, corrections…).", S["note"])]
    story += history()
    story += [PageBreak()] + chapter_file("CHANGELOG.md")

    story += part("8. Code source intégral")
    story += [Paragraph("Tous les fichiers versionnés du dépôt, hors documents Markdown déjà reproduits dans les parties 1 à 5, "
                        "graphiques SVG et export draw.io. Le vault Ansible, chiffré, est mentionné sans son contenu. "
                        "Les lignes trop longues sont repliées (↪).", S["note"])]
    story += sources()

    doc = Doc(OUT)
    doc.multiBuild(story)
    print(OUT)


if __name__ == "__main__":
    main()
