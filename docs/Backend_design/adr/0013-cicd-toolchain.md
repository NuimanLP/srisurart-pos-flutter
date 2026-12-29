# ADR-0013 — toolchain ของ CI/CD และการ deploy: GitHub Actions + GHCR + Ansible + etcd + Monitoring (Prometheus + Grafana + Node Exporter)

* **สถานะ:** Accepted — 2026-09-10 (พิจารณาปฏิเสธ Wazuh/ELK จากข้อจำกัด RAM: 2026-09-15) ·
  addendum **2026-09-15** *"Actions เข้าถึง VM อย่างไร"* — แถว Config & Deploy เปลี่ยนจาก "SSH เข้า VM" เป็น
  **self-hosted runner บน VM** (ดูหัวข้อท้ายไฟล์) · addendum **2026-09-21** *"auto-deploy ผ่าน required
  reviewer"* (#366) — เคาะข้อขัดแย้งกับ #335 D9 ด้วย option 3: auto trigger เดิมอยู่ แต่ `deploy` job
  ต้องผ่าน required reviewer ของ GitHub Environment `demo` ก่อนถึง VM (ดูหัวข้อท้ายไฟล์)
* **ผู้ตัดสิน:** เจ้าของโปรเจกต์ (grill 2 รอบ, 19 ข้อ) — บันทึกการสัมภาษณ์อยู่ใน `docs/handoff_log/`
* **เอกสารเจ้าของเรื่องนี้:** [`07_CICD_DEPLOY.md`](../07_CICD_DEPLOY.md)

## บริบท

ตั้งแต่ `ec24f79` เรื่อง deployment/hosting **ไม่มีเอกสารเจ้าของ** และ CI ที่มีอยู่ (`flutter.yml`,
`server.yml`) หยุดที่ "artefact บน main สีเขียว ไม่ deploy" โดยตั้งใจ เพราะยังไม่เลือก production host

คอร์สกำหนด **ตารางบล็อกกระบวนการ DevOps** ที่ต้องแมปเครื่องมือให้ครบ 7 บล็อก (Code & SCM ·
Build & Test · Security Scan · Package/Storage · Config & Deploy · KV Storage · Monitoring) และให้
ทุกคนในทีมแตะ CI/CD · เอกสารประกอบคอร์สที่มี (`docs/boat_CI_CD.md`) เป็นเรื่อง **Jenkins** ของ
อีกโปรเจกต์หนึ่ง

## การตัดสินใจ

| บล็อก | เลือก | ทำไม |
|---|---|---|
| Code & SCM | Git / GitHub | มีอยู่แล้ว |
| Build & Test | **GitHub Actions** (vitest ฝั่ง server, `flutter test` ฝั่ง client) | workflow 2 ไฟล์ทำงานอยู่แล้ว · **ไม่เพิ่ม Jenkins** — เครื่องยนต์ที่สองสำหรับงานเดียวกัน และต้องมีเครื่องรัน Jenkins เพิ่มบน VM 6 GB |
| Security Scan | **Trivy** (fs + **image**) + `pnpm audit` + OSV | Trivy สแกน image **บล็อก** การ push ขึ้น registry · ทำให้ผ่านได้ด้วยการ **ถอด npm ออกจาก runtime stage** + pin base ด้วย digest + `apk upgrade` เฉพาะแพ็กเกจ OS (reproducibility มาจาก digest pin) · **ไม่มี `.trivyignore`** (gate ปลอม) |
| Package / Storage | **Docker + GHCR** (package public) | repo เป็น public อยู่แล้ว · VM ดึงได้โดยไม่ต้องจัดการ token · **ยกเลิก tarball artefact** ให้เหลือทางปล่อยทางเดียว · ทั้ง server และ **web** เป็น image (web = ไฟล์ static ล้วน copy ลง volume ให้ Nginx เดิมอ่าน — **ไม่** bake nginx.conf ลง image ฝั่ง client) จะได้ใช้กลไก pull เดียวกันและ rollback ด้วย SHA เดียว |
| Config & Deploy | **Ansible** → SSH เข้า VM คณะ (environment `demo`) **อัตโนมัติทุก main สีเขียว** | playbook ตั้งเครื่องเปล่าได้ = "เลือก production host ทีหลัง" เป็นจริง (แค่เพิ่ม inventory + เปิดอนุมัติ) · ไม่ใช้ Kubernetes — 1 VM, 4 vCPU |
| KV Storage | **etcd** — เก็บเฉพาะ **dynamic config ที่ไม่ใช่ความลับ** | ให้ etcd มีงานจริง (แอปอ่านตอน boot + watch) โดย**ไม่แตะ data model** · **ห้ามเก็บข้อมูลธุรกิจ** — PostgreSQL ยังเป็น source of truth · แอปต้อง boot ได้แม้ไม่มี etcd (fallback ไป env) |
| Monitoring | **Node Exporter + Prometheus + Grafana (Monitoring)** บน VM เดียวกัน ผูก loopback | dashboard เดียว provision จาก JSON ใน repo · **ไม่มี Alertmanager** · **ปฏิเสธ Wazuh และ ELK stack** — สแต็กความปลอดภัย/Log หนักเหล่านี้ต้องการ RAM 4–5 GB (OpenSearch/Elasticsearch heap) ซึ่งจะทำให้ VM คณะ 6 GB เกิด Out-Of-Memory (OOM) ชนกับ POS stack (~3.4 GB) ทันที · เลือกชุดเล็กที่คุมงบ RAM รวมได้ ~832 MB · เข้าถึงผ่าน SSH tunnel แบบเดียวกับ Bull-Board — ไม่เปิดของใหม่ออกอินเทอร์เน็ตบนเครื่องที่มีข้อมูลลูกค้า |

**ข้อที่ตั้งใจให้ต่างจากที่คนมักคาดหวัง:**

* ~~**deploy อัตโนมัติ ไม่มีคนกดอนุมัติ** บน `demo` — เพื่อสาธิต CD ของจริง · production จะเปิดอนุมัติ~~ —
  **แก้ 2026-09-21 (#366):** `demo` **คือ** production ตัวเดียวตั้งแต่ #242 (ดู addendum รอบ 2 ด้านล่าง)
  จึงเปิด required reviewer บน `demo` แล้ว ไม่รอ "production" อีกสภาพแวดล้อม — ดูหัวข้อ *auto-deploy ผ่าน
  required reviewer* ท้ายไฟล์
* **branch protection ใช้ `status` job ที่รันเสมอ** ต่อ workflow แทน `paths:` ระดับ workflow —
  เพราะ PR ที่แตะแค่ `server/` จะไม่รัน workflow ฝั่ง Flutter เลย ทำให้ required check ค้างตลอดกาล (#39) ·
  ผลพลอยได้: ทุก push ขึ้น `main` ได้ image ครบทั้งสองฝั่งสำหรับ SHA เดียว (ปิด AC4 ของ #40)
* **job integration รันทุก PR ไม่ดู path** — เป็น job ที่ถือ test อ่านข้ามร้าน (กติกา multi-tenant ข้อ 6)
* ~~**TLS self-signed ต่อไป** — ไม่มี DNS name ชี้ VM, Let's Encrypt ไม่ออก cert ให้ IP~~ — **แทนด้วย private CA** (addendum 2026-10-03 ท้ายไฟล์)
* **rollback = deploy SHA ก่อนหน้า ไม่มี down-migration**

## ผลที่ตามมา

* `server/Dockerfile` runtime stage ไม่มี npm/npx, base pin ด้วย digest · `docker-compose.yml` คง `nginx:1.30.9-alpine` (เดิม 1.29 จนถึง 2026-10-21, #743 · 1.30.6 จนถึง 2026-12-29) +
  mount conf แต่เพิ่ม volume `web` (เติมโดย one-shot `web-sync` แบบ `certgen`) · เพิ่ม service `etcd` · overlay monitoring แยกไฟล์
* ระหว่าง scrutinize พบบั๊กเดิม: `location /platform/` ใน Nginx ไม่มีทางถูกเรียกถึงเพราะ global prefix `api/v1` — ต้องแก้เป็น `/api/v1/platform/` พร้อม allowlist (07 §9)
* โฟลเดอร์ใหม่ `deploy/` ที่ root (Ansible, overlay, web Dockerfile) — ADR-0011 ยังใช้: repo เดียว
* GitHub Environment `demo` ถือ secret ทั้งหมด (SSH + ค่าใน `server/.env`) · เปิด secret scanning + push protection
* งบ RAM บน VM (6 GB): ต้องใส่ `mem_limit` ให้ etcd (256m) / Prometheus (512m) / Grafana (256m) / node-exporter (64m) ทุกตัว รวม monitoring overlay ~832m อยู่ในงบรวม ~4.2 GB / 6 GB อย่างปลอดภัย ไม่เพิ่ม Wazuh/ELK ที่กิน RAM 4–5 GB จนเสี่ยง OOM คิล Postgres/API

## ยังไม่เคาะ

* **key ใน etcd มีตัวเดียว (`log_level`)** — ค่า rate limit ถูกตัดออกเพราะไม่มีผู้ใช้ (ADR-0006 เก็บโควตาใน `tenants.plan`)
* **maintenance mode ใน etcd** — ต้องมีข้อความไทยหน้าเคาน์เตอร์ใหม่ ซึ่ง `CLAUDE.md` ห้ามแต่งเอง รอร้าน
* ~~**production host** — ยังไม่เลือก (ครบกำหนดก่อน `q4`) · เมื่อเลือก: inventory ที่สอง + required reviewer~~ — **เคาะ 2026-09-15 (#242): `mob04` production เดียว** (addendum ด้านล่าง)
* ~~**ชื่อโดเมน** — ถ้ามีเมื่อไร ค่อยเปลี่ยน self-signed เป็น certbot~~ — **เคาะ 2026-10-03:** ได้โดเมนเมื่อไร เปลี่ยนเป็น certbot และเลิก bundle CA ในแอป (addendum ท้ายไฟล์)
* **retention ของ image บน GHCR** — ยังไม่ตั้งนโยบายลบ tag เก่า · (addendum 2026-09-15: rollback อัตโนมัติ
  ต้องการ image ของ release ก่อนหน้า — นโยบายลบ tag ต้องไม่ลบ tag ที่ `.current_sha` ชี้อยู่)

## Actions เข้าถึง VM อย่างไร — addendum 2026-09-15 (#67, เจ้าของโปรเจกต์)

**ปัญหาที่พบ:** แถว Config & Deploy เขียนว่า "Ansible → SSH เข้า VM" โดยให้ job ของ GitHub Actions เป็นคน SSH
แต่ตอนลง deploy จริงครั้งแรก (#184) พบว่า VM `demo` (`mob04`, `172.30.58.20`) เป็น **address ภายในมหาวิทยาลัย** —
runner ของ GitHub (GitHub-hosted) ต่อเข้าไม่ได้ และที่ `07 §5` บันทึกว่า "รับ inbound จากนอกมหาวิทยาลัยได้"
ก็ไม่เคยมี public address/port ใดถูกบันทึกไว้จริง · ขาออกของ VM ออกผ่าน NAT ได้ปกติ

**การตัดสินใจ (เจ้าของโปรเจกต์ 2026-09-15 — ตัวเลือก 2 ของ handoff `session-2026-09-15-phase1-closeout.md` §6):**
ติดตั้ง **GitHub Actions self-hosted runner บน VM `demo` เอง** — runner ต่อ**ขาออก** (HTTPS 443) ไปหา GitHub
แล้วรอรับ job ไม่มี port ใหม่เปิดเข้า (ufw ยังเป็น 22/80/443 ตามเดิม)

| หัวข้อ | ค่าที่เคาะ |
|---|---|
| งานที่ runner รับ | job `deploy` ของ `.github/workflows/deploy.yml` **job เดียว** · label เฉพาะ `srisurart-demo-deploy` · job อื่นทุกตัว (CI, build image, การเช็ค tag บน GHCR ก่อน deploy) ยังรันบน GitHub-hosted |
| runner เรียก deploy อย่างไร | job มีขั้นเดียว: `sudo -n -u deploy /usr/local/bin/pos-deploy auto\|manual <sha>` (`deploy/scripts/pos-deploy.sh`) ซึ่ง **fetch `main` เอง** ลง clone ของ `deploy`, ปฏิเสธ commit ที่ไม่อยู่บน `main` หรือเก่ากว่า #233, checkout SHA นั้นแล้วรัน **`deploy/ansible/deploy.yml` ตัวเดิม** ด้วย `ansible_connection=local` — **ไม่**เขียนขั้น deploy ซ้ำใน workflow · เหตุผล: ADR นี้เลือก Ansible เป็นเครื่องมือของบล็อก Config & Deploy และ playbook เป็นขั้นตอน deploy **ชุดเดียว**ที่คนรันด้วยมือก็ใช้ (07 §6) — ถ้าย้ายขั้นไปไว้ใน YAML ของ workflow จะมีสองชุดที่ต้องแก้คู่กันและเพี้ยนกันในที่สุด · เปลี่ยนแค่ "ต่อเครื่องอย่างไร" (SSH → local) ไม่เปลี่ยน "ทำอะไร" · ไฟล์ที่รันมาจาก `main` บน GitHub **ไม่ใช่** จาก workspace ของ job |
| user ของ runner | **`gha-runner`** (สร้างใหม่, ไม่อยู่ใน group `docker`, ไม่มี sudo ยกเว้น**กฎเดียว** `gha-runner ALL=(deploy) NOPASSWD: /usr/local/bin/pos-deploy`) · wrapper เป็นไฟล์ของ root แก้ไม่ได้จาก `deploy` หรือ `gha-runner` · ผล: job ที่หลุดมาถึง runner **อ่าน `/opt/pos/.env` ไม่ได้ สั่ง docker ไม่ได้** ทำได้แค่ deploy commit ที่อยู่บน `main` อยู่แล้ว · (ฉบับแรกของ addendum นี้ให้ runner รันเป็น `deploy` ด้วยเหตุผลว่า "user แยกได้อำนาจเท่ากัน" — ผิด: sudo ที่จำกัดเหลือคำสั่งเดียวซึ่งตรวจ argument เอง แคบกว่า group `docker` มาก; แก้ใน review ของ PR #237) |
| job-started hook | `ACTIONS_RUNNER_HOOK_JOB_STARTED` ชี้ `deploy/scripts/runner-job-started.sh` (ติดตั้งเป็นไฟล์ของ root) — job ที่ไม่ใช่ `NuimanLP/srisurart-pos-flutter/.github/workflows/deploy.yml@refs/heads/main` หรือ event ไม่ใช่ `workflow_run`/`workflow_dispatch` **fail ก่อนขั้นแรกจะรัน** · fail-closed: ตัวแปรที่ runner ไม่ส่งมาถือว่าไม่ผ่าน · 🔴 ยังไม่ได้พิสูจน์กับ runner จริงว่าตัวแปรทั้งสามเห็นได้ใน hook — เจ้าของตรวจ log ของ run แรก (07 §6.2) |
| secret | workflow **ไม่ใช้ secret เลย** — `.env` ยังวางโดย `provision.yml` ที่คนรัน (ต้อง sudo) · `DEMO_SSH_HOST/USER/KEY` ไม่จำเป็นต่อ deploy อัตโนมัติอีกต่อไป จึง**ไม่ต้อง**เก็บ private key ของ VM ไว้ใน GitHub · Environment `demo` ยังต้องมี เพื่อบังคับ deployment branch = `main` และเก็บประวัติ deploy · ข้อนี้**แทน**บรรทัด "GitHub Environment `demo` ถือ secret ทั้งหมด" ใน *ผลที่ตามมา* ข้างบน |
| rollback | **อัตโนมัติ**เมื่อ playbook fail (หรือเกิน 20 นาทีต่อรอบ): deploy SHA ใน `.current_sha` ซ้ำด้วย `-e force_redeploy=true` — playbook เขียนไฟล์นี้หลัง `/health/ready` ผ่านเท่านั้น ตอน fail จึงยังเป็น release ก่อนหน้า · **ห้ามลบ `.current_sha` เพื่อบังคับ** — ถ้า rollback fail ด้วยเหตุเดียวกัน VM จะไม่เหลือบันทึกว่ารันอะไรอยู่ · **มือ**: `workflow_dispatch` รับ SHA · schema ไม่ถอยเหมือนเดิม · run ที่ rollback แล้วยังเป็น**สีแดง** · ไม่ deploy/rollback ไปก่อน #233 (`ROLLBACK_FLOOR`) |

**ตัวเลือกที่ปฏิเสธ:**

1. **public IP / port forward มาที่ SSH ของ VM** — คงแบบเดิมของ ADR นี้ได้ครบ แต่ต้องขอคณะเปิด port และทำให้
   SSH ของเครื่องอยู่บนอินเทอร์เน็ต ขัดกับหลัก "ไม่เปิดของใหม่ออกอินเทอร์เน็ต" ของแถว Monitoring · และ GitHub-hosted
   runner ไม่มี IP คงที่ จึงทำ allowlist ต้นทางไม่ได้ ต้องเปิดให้ทั้งโลก
2. **Tailscale บน VM + runner** — ไม่เปิด port เหมือนตัวเลือกที่เลือก แต่เพิ่มบัญชี/บริการภายนอกอีกตัว, auth key ที่ต้อง
   เก็บเป็น secret และหมุน, และ daemon อีกตัวบน VM ที่ RAM จำกัด (07 §5) · ได้สิ่งที่ runner ขาออกให้อยู่แล้ว
   แลกกับชิ้นส่วนเพิ่ม

**ข้อบังคับความปลอดภัย (repo เป็น public — self-hosted runner บน repo public คือความเสี่ยงที่ GitHub เตือนไว้เอง):**

* 🔴 **workflow ที่ใช้ label ของ runner ต้องไม่มีทาง trigger จาก `pull_request` / `pull_request_target`** —
  `deploy.yml` รับเฉพาะ `workflow_run` (ของ push บน `main` ใน repo นี้, conclusion success) กับ `workflow_dispatch`
  บน `main` · ทั้งสอง job มี `if:` เช็ค event + `github.repository` + branch · job `resolve` เช็คอีกชั้นว่า commit อยู่บน
  ประวัติของ `main` (กัน SHA ของ fork ที่ GitHub เสิร์ฟผ่าน `refs/pull/*`) · ห้าม workflow อื่นใช้ label นี้
* 🔴 **`if:` กันได้แค่ไฟล์นี้** — workflow อื่นที่ตั้ง `runs-on` label นี้เอง (branch ที่คนมีสิทธิ์ write push ขึ้นมา, dispatch
  ของ `deploy.yml` ฉบับแก้จาก branch อื่น, PR จาก fork) ไม่ผ่าน `if:` ของเราเลย · ตัวกันมีสามชั้น: (1) **job-started hook**
  รับเฉพาะ `deploy.yml@refs/heads/main` (2) user `gha-runner` ไม่มี docker/`.env` ทำได้แค่ `pos-deploy` ซึ่งรับเฉพาะ commit
  บน `main` (3) setting **"Require approval for all external contributors"** ซึ่ง**ต้อง**ตั้งก่อนลงทะเบียน runner · ห้ามกด
  อนุมัติ run ของ fork ที่แตะ `.github/`
* `permissions: contents: read` ระดับไฟล์ · ค่าจาก input/event ส่งเข้า shell ผ่าน `env:` และตรวจรูปแบบก่อนใช้ ไม่ interpolate
  `${{ }}` ลง script · job บน runner ไม่ checkout อะไรเลย
* runner ลงทะเบียนกับ **repo นี้เท่านั้น** (ไม่ใช่ระดับ account) · runner ไม่ใช้รันงานอื่น · แก้ `pos-deploy.sh` /
  `runner-job-started.sh` ใน repo **ไม่มีผลกับ VM** จนกว่าเจ้าของจะติดตั้งใหม่ (ตั้งใจ — ไฟล์ของ root ต้องผ่านคน)
* **ความเสี่ยงที่ยอมรับ (แก้ 2026-09-15 ใน review PR #237 — ฉบับแรกเขียนว่า "ใครที่เอา commit ขึ้น `main` ได้" ซึ่งไม่ครบ:
  runner ตอนนั้นรับ job จาก branch ใดก็ได้ของคนที่มีสิทธิ์ write):**
  * คนที่เอา commit ขึ้น `main` ได้ (PR ตาม branch protection 07 §4 — approval 0, admin ไม่ถูกบังคับ) กำหนด playbook ที่รันใน
    สิทธิ์ `deploy` = group `docker` = root บน VM `demo` · เป็นอำนาจที่ deploy อัตโนมัติต้องมีไม่ว่าจะต่อด้วยวิธีไหน
  * คนที่มีสิทธิ์ write สั่ง `workflow_dispatch` ได้ = deploy/rollback ไป commit ใดก็ได้บน `main` ที่ใหม่กว่า #233 — ไม่มีอะไรมากกว่านั้น
  * ถ้า hook ไม่ทำงาน (เช่นตัวแปรไม่ถูกส่ง — fail-closed จะทำให้ **ทุก** deploy ถูกปฏิเสธ ไม่ใช่ทุก job ผ่าน) job ที่หลุดมาจะรันโค้ดใน
    สิทธิ์ `gha-runner` บน VM ที่อยู่ในเครือข่ายมหาวิทยาลัยได้ แต่แตะ docker/`.env` ไม่ได้
  * ยอมรับได้บน `demo` ที่ไม่มีข้อมูลร้านจริง · **production host ต้องทบทวนใหม่**: required reviewer ของ Environment และ runner แบบ
    ephemeral/JIT ที่ถูกสร้างต่อ job

**ผลที่ตามมา:**

* `.github/workflows/deploy.yml` (ใหม่) + `.github/actionlint.yaml` ประกาศ label · `deploy/scripts/pos-deploy.sh` +
  `deploy/scripts/runner-job-started.sh` (ใหม่, ติดตั้งบน VM โดยเจ้าของ) · ขั้นตั้ง runner อยู่ใน `07_CICD_DEPLOY.md §6.2`
* VM ต้องมี `ansible-core` + `git` เพิ่ม (playbook รันบนเครื่องตัวเอง)
* `deploy/ansible/deploy.yml` แก้แค่ `force_redeploy` ที่ duplicate-release check · inventory override จาก `pos-deploy` ด้วย
  `-i 'vm-demo,' -e ansible_connection=local` · การรันด้วยมือผ่าน SSH (handoff 2026-09-15 §5) ยังใช้ได้เหมือนเดิม
* `deploy/scripts/verify-ghcr-tags.sh` แยก exit 1 (ยังไม่มี image) ออกจาก 2 (ถาม registry ไม่ได้) — 2 ทำให้ run แดง

## Addendum 2026-09-15 — owner round 2 on #240 (E11) + #242

| # | ตัดสิน | ผลกับ ADR นี้ |
|---|---|---|
| #242 | host = VM ของภาค **`mob04`** · **สภาพแวดล้อมเดียว และเป็น production** · ไม่มี demo แยก · cutover ร้านจริงจากนอกมหาวิทยาลัย = เฟสถัดไป | environment ที่ ADR นี้และ `07_CICD_DEPLOY.md` เรียก `demo` คือ production ตัวเดียว (ชื่อ environment ใน GitHub แก้ใน #67) |
| ~~E11~~ | ~~deploy ด้วย **self-hosted GitHub Actions runner บน `mob04`** · รันเฉพาะ job `deploy` บน `main` ผ่าน protected environment · **ห้ามรัน workflow ของ PR** (repo public)~~ | ~~แทน "Actions → SSH → Ansible" จาก GitHub-hosted runner ซึ่งเข้า VM ในเครือข่ายมหาวิทยาลัยไม่ได้ · Ansible playbook ยังใช้ แต่รันจาก runner บนเครื่องเอง~~ ~~**(แทนที่โดย F4 รอบ 3)**~~ **(F4′: runner ที่ใช้จริงคือของ #237 — ดูหัวข้อ *Actions เข้าถึง VM อย่างไร* ด้านบน)** |

รายละเอียด: [`08_PHASE2_SPEC.md §17`](../08_PHASE2_SPEC.md) · ticket #67

## ~~Addendum 2026-09-15 (รอบ 3) — owner round 3 on #240 (F4)~~ — ถูกกลับโดย F4′

| # | ตัดสิน | ผลกับ ADR นี้ |
|---|---|---|
| ~~F4~~ | ~~**deploy แบบ pull**: systemd timer บน `mob04` อ่าน digest ของ image `main` บน GHCR (server + web) · เปลี่ยน → อ่าน sha จาก label `org.opencontainers.image.revision` → รัน `deploy.yml` ในเครื่อง (rollback เดิม) · lock กันรันซ้อน · **ไม่มี self-hosted runner**~~ | ~~แทน E11 และ "Actions → SSH → Ansible" · repo public — runner ที่ fork PR เรียกได้ = รันโค้ดบน production · ไม่ต้องมี inbound · GitHub Actions เหลือ build + scan + push image~~ |

รายละเอียด: [`08_PHASE2_SPEC.md §17`](../08_PHASE2_SPEC.md) · ticket #67

## Addendum 2026-09-15 (รอบ 4) — owner F4′ on #240

**F4′ แทน F4:** ใช้ **self-hosted runner ที่ PR #237 merge แล้ว** (job-started hook รับเฉพาะ `deploy.yml@refs/heads/main` fail-closed · user `gha-runner` ไม่มี docker/`.env` · sudoers คำสั่งเดียว `pos-deploy` deploy เฉพาะ commit บน `main` · workflow ไม่ใช้ secret) · **ไม่สร้าง pull-based timer** · รายละเอียดทั้งหมดอยู่ในหัวข้อ *Actions เข้าถึง VM อย่างไร* ด้านบน — ไม่คัดลอกซ้ำ · ความเสี่ยง fork PR ที่ review รอบ 2 ของ PR #254 ยกขึ้นปิดด้วย hook + wrapper · run จริงบน VM = #67 · 08 §17

## Addendum 2026-09-21 — owner option 3 on #366 (auto-deploy ผ่าน required reviewer)

**ปัญหา:** `.github/workflows/deploy.yml` trigger ด้วย `workflow_run` ทุก green `main` ตาม ADR นี้/#67
แต่ #335 D9 เขียนว่า *"deploy ด้วย Ansible ด้วยมือ"* — สองข้อความขัดกัน (#366)

**การตัดสินใจ (เจ้าของโปรเจกต์ 2026-09-21 — ตัวเลือกที่ 3 จาก 3 ตัวเลือกที่ #366 เสนอ):** คง auto-trigger
เดิมของ ADR นี้/#67 ไว้ทั้งหมด แต่เพิ่ม **GitHub Environment protection — required reviewer** บน
environment `demo` (= production ตัวเดียวตาม #242 ด้านบน) ก่อนที่ job `deploy` จะถูกส่งให้ runner ใด ๆ

| หัวข้อ | ค่าที่เคาะ |
|---|---|
| กลไกกัน deploy ทับเดโม | required reviewer เดียว (`NuimanLP`) บน environment `demo` — เปิดจริงแล้ว (`gh api PUT repos/NuimanLP/srisurart-pos-flutter/environments/demo`, ตรวจแล้ว 2026-09-21: `protection_rules: [{"type":"required_reviewers","reviewers":[{"login":"NuimanLP"}]}]`, `deployment_branch_policy` ไม่เปลี่ยน — ยังเป็น `null` เหมือนก่อนแก้) · job `deploy` เข้าสถานะ **Waiting** ทันทีที่ `resolve` ส่งต่อมา — ไม่ถูกส่งให้ runner จนกว่าจะมีคนกด approve ใน Actions UI · ระหว่างเดโม ผู้อนุมัติแค่ไม่กด — นี่คือกลไกทั้งหมด ไม่มีขั้นอื่น |
| ผลกับ `deploy.yml` | `environment: demo` **มีอยู่แล้ว** ในไฟล์ (ใส่ไว้ตั้งแต่ addendum 2026-09-15 เพื่อบังคับ deployment branch เท่านั้น ตอนนั้นยังไม่มี required reviewer) — **ไม่ต้องแก้ trigger/`if:` ใด ๆ เพิ่ม** เพราะ required reviewer เป็นคุณสมบัติของ environment ไม่ใช่ของ trigger; `workflow_run` ยังกว้างเท่าเดิมโดยตั้งใจ ความแคบอยู่ที่ environment ไม่ใช่ event · เพิ่มแค่คอมเมนต์อธิบายที่หัวไฟล์และข้าง `environment: demo` |
| D9 (#335) | **ไม่ขัดกันจริง หลังตีความใหม่:** D9 เป็น runbook เฉพาะกิจของ #335 (เดโม HITL ที่แตะ VM ตอน runner ของ #67 ยังไม่ติดตั้ง) ไม่ใช่นโยบาย trigger ของ pipeline — มันคือ **ทางสำรองที่ `07_CICD_DEPLOY.md` §6.1 บันทึกไว้อยู่แล้ว** ("ถ้า runner offline … รัน playbook ด้วยมือ") ไม่ใช่กติกาใหม่ · ตอบกลับใน #335 ด้วยคอมเมนต์ ไม่แก้ body ของ D9 — D9 เป็นคำตัดสินของเจ้าของ ไม่ใช่ที่ของ agent จะเขียนทับ |
| ทดสอบได้แค่ไหนตอนนี้ | **Addendum 2026-09-30 (สถานะ ไม่ใช่การตัดสินใจใหม่):** runner `mob04-demo` ติดตั้งแล้ว, FortiGate เลิกตัด `ghcr.io` 2026-09-29, deploy จริง `e50f4fa` → `ca2fef1`, rollback พิสูจน์ทั้ง `workflow_dispatch` (run `36687687309`) และอัตโนมัติ (run `36720675552`), #67 ปิด 2026-09-30 — ข้อความ 2026-09-21 ต่อไปนี้เป็นสถานะ ณ ตอนนั้น · 🔴 runner ของ #67 **ยังไม่ติดตั้งบน `mob04`** และ CD ทั้งเส้นยังบล็อกอยู่จาก FortiGate SSL inspection ของเครือข่ายคณะ (ดู `docs/handoff_log/handoff_demo-335-merge-and-cd-blocked_21_09_2026.md`) — สองเรื่องนี้เป็นเหตุคนละอันจากใบนี้ ไม่ใช่ผลของการเปลี่ยนแปลงนี้ อย่าอ้างว่าใบนี้แก้สองเรื่องนั้นด้วย · **สิ่งที่พิสูจน์ได้จริงตอนนี้โดยไม่ต้องมี runner**: job `deploy` เข้าสถานะ *Waiting for review* ได้ เพราะ required-reviewer gate ทำงานที่ระดับ job scheduling ก่อนถึงขั้นหา runner ให้จับคู่ — เจ้าของ trigger `workflow_dispatch` เพื่อดูสถานะนี้เองได้ (ไม่ trigger จริงในใบนี้ เพื่อไม่ทิ้ง run ค้างรอ approve ที่ยังไม่มี runner จะรับต่อ) |
| ข้อที่ยังไม่พิสูจน์ (🔴) | ถ้ามีสอง SHA ไปถึง `deploy` job คนละรอบ (เช่น commit A ผ่าน CI ก่อน commit B merge เสร็จ แล้ว B ก็ผ่าน CI ภายหลัง) `concurrency: {group: deploy-demo, cancel-in-progress: false}` ที่มีอยู่เดิมบอกว่า "run ที่*รอ*อยู่ถูกแทนด้วย run ใหม่ได้ (ตัวที่*กำลังรัน*ไม่ถูกแตะ)" (07 §6.1) — **ยังไม่ยืนยันว่ากติกานี้ครอบคลุมสถานะ "รอ required reviewer approve" เหมือนกับ "รอ runner ว่าง" หรือไม่**, เพราะก่อนหน้านี้สถานะรอมักสั้น (แค่รอ runner รับงาน) ไม่เคยค้างเป็นชั่วโมง/วันแบบรออนุมัติมาก่อน · ผลเสียที่แย่สุดถ้ากติกานี้ใช้ไม่ได้กับสถานะรออนุมัติ: มี pending approval ซ้อนกันสองอัน (SHA เก่ากับใหม่) ต้องกด approve สองครั้งแทนที่จะเป็นครั้งเดียว แล้ว deploy เรียงกันสองรอบ (SHA ใหม่ทับ SHA เก่าอยู่ดี ผลสุดท้ายถูกต้อง) — **ไม่เกิด concurrent deploy สอง SHA พร้อมกันบน VM** เพราะ `concurrency` ยังคุม "run ที่กำลังทำงาน" ไม่ให้เกินหนึ่งตัวเสมอ ต่างกันแค่ความสะดวกของคนกด approve ไม่ใช่ความถูกต้องของสถานะ VM · ยังไม่เพิ่มโค้ดกันเรื่องนี้เพราะพิสูจน์ไม่ได้ตอนนี้ (ไม่มี runner ให้ทดสอบจริง) และผลเสียที่แย่สุดมีขอบเขตจำกัดตามที่เขียนไว้ — จะยืนยันเมื่อ #67 ติดตั้ง runner แล้วลองจริง |

**ผลที่ตามมา:** `.github/workflows/deploy.yml` (คอมเมนต์ 2 จุด, ไม่แก้ trigger/`if:`) · GitHub Environment
`demo` (repo settings — เปิด required reviewer จริงแล้วผ่าน `gh api`, ไม่ใช่แค่เอกสาร) ·
`07_CICD_DEPLOY.md` §5, §6.2 ข้อ 2 (runbook การติดตั้ง runner ต้องไม่ทำ `gh api PUT` ที่ไม่ใส่ `reviewers`
อีกต่อไป — เสี่ยงลบ required reviewer ทิ้งถ้า endpoint ตีความ key ที่ขาดว่า "ล้างค่า" แทนที่จะ "คงเดิม")
· คอมเมนต์ปิดของ #335 (D9) · #366

## Addendum 2026-10-03 — TLS ด้วย private CA (PR #552, เจ้าของโปรเจกต์)

**เหตุ:** APK Android (PR #551) ต่อ `https://172.30.58.20` ไม่ได้ด้วย cert self-signed เดิม — Android/Dart
ไม่เชื่อ cert ที่ไม่มีใครเซ็น และต้องตรง IP SAN · การปิดตรวจ cert (`badCertificateCallback`) ห้ามใช้

**ตัดสินใจ (owner ตอบ 2026-10-03):**
* **แทน "TLS self-signed ต่อไป" ด้วย private CA** — one-shot `certgen` (`server/docker/certgen/certgen.sh`)
  เก็บ CA ใน volume `certs-ca` (CA อายุ **3650 วัน** ตามค่าใน `certgen.sh`) และออก leaf ใหม่ (825 วัน, SAN
  `localhost`/`127.0.0.1`/`172.30.58.20`) เมื่อ leaf หาย, ไม่ได้เซ็นโดย CA นี้, SAN ไม่ตรง หรือเหลือ < 30 วัน ·
  แอป bundle `frontend/assets/certs/pos-ca.crt` แล้วเชื่อผ่าน `HttpOverrides` (ยังเชื่อ system roots ด้วย) ·
  การติดตั้งครั้งแรกตาม runbook `07_CICD_DEPLOY.md` §5 "TLS"
* **ไม่สำรอง `ca.key` ออกนอก VM** — key อยู่ใน `certs-ca` ที่เดียว · ถ้า CA หาย (volume ถูกลบ / VM พัง) =
  ออก CA ใหม่ → commit `pos-ca.crt` ใหม่ → build APK แจกใหม่ · ยอมรับได้เพราะเป็น demo และ key ไม่หลุดออกจาก VM ·
  ห้าม `down -v` หรือลบ `certs-ca` เด็ดขาด (APK ที่แจกไปแล้วต่อไม่ได้ทันที)
* **อายุ CA คงค่าเดิมใน `certgen.sh`** — ไม่มีแผนหมุน CA: `mob04` เป็น VM ของรายวิชาและคาดว่าจะ**ถูกคืนราว
  เดือน 2026-11 เมื่อจบวิชา** อายุ CA จึงไม่ใช่ข้อจำกัดในทางปฏิบัติ · โฮสต์ใหม่ใดๆ หลังจากนั้น = CA ใหม่ + APK ใหม่
  (หรือ certbot ถ้ามีโดเมน ตามข้อถัดไป)
* **ได้โดเมนจริงเมื่อไร → certbot / Let's Encrypt** และเลิก bundle CA ในแอป

**ผลที่ตามมา:** `server/docker/certgen/certgen.sh` · volume `certs-ca` · `nginx.conf` ของ platform-ui
(`proxy_ssl_trusted_certificate`) · `deploy/ansible/deploy.yml` (task "Issue the TLS certificate (certgen)") ·
`frontend/lib/core/network/pos_trust*.dart` · `07_CICD_DEPLOY.md` §5 · กติกาใน `CLAUDE.md` (CI/CD) ·
VM เปลี่ยน IP = แก้ SAN ใน `certgen.sh`

## Addendum 2026-10-13 — SAST ด้วย Semgrep + action pin ด้วย SHA (สถานะ: **Accepted** — เจ้าของรับรอง 2026-10-18)

**เหตุ:** รายงานเปรียบเทียบ DevOps ของรายวิชาพบว่า pipeline นี้ไม่มี SAST (มีแค่ SCA: `pnpm audit`/OSV/Trivy และ
secret scan: gitleaks) · action ของ third-party อ้างด้วย tag ที่ย้ายได้ — `aquasecurity/trivy-action` เคยถูกยึด tag
(2026-03-19, CVE-2026-33634)

**ข้อเสนอ (ค่าตั้งต้นของ orchestrator — เจ้าของเปลี่ยนได้):**
* **Semgrep = ด่านบังคับ (blocking) ที่ระดับ ERROR** — job `sast` ใน `server.yml` ไม่ดู path, `server-ci-status`
  ต้องการ `success`, `build-image` รอมัน · engine เป็น image `semgrep/semgrep` pin ด้วย digest (`--metrics=off`,
  ไม่ login, ไม่ส่งผลออก) · กฎจาก `semgrep/semgrep-rules` pin ด้วย commit เฉพาะโฟลเดอร์ที่ตรงกับ code ของ repo ·
  WARNING/INFO ขึ้น code scanning ผ่าน SARIF เท่านั้น · false positive ปิดเฉพาะจุดด้วย `nosemgrep: rule-id -- reason`
  (ไม่มีเหตุผล = ล้ม) · `.semgrepignore` เฉพาะ vendored/generated และบน PR อ่านจาก base
* **CodeQL default setup = advisory เท่านั้น** — ถ้าเจ้าของจะเปิด ให้เปิดเองใน repo settings (agent ไม่แก้ settings
  ผ่าน API) และไม่ทำให้เป็น required check
* **action ของ third-party pin ด้วย commit SHA** พร้อม comment `# vX` · binary ของ trivy pin ผ่าน input `version:`
  ด้วย · `actions/*` (first-party ของ GitHub — `checkout`/`setup-*`/`cache`/`upload-artifact`) **ใช้ tag โดยตั้งใจ ไม่ pin SHA**
  (เจ้าของเดียวกับ runner ที่เราเชื่ออยู่แล้ว · ตัวที่ต้อง pin คือ third-party) · Dependabot ของ `github-actions` ยังปิด (limit 0) — bump ด้วยมือ
  ตามกติกา "เวอร์ชันอายุ ≥ 2 สัปดาห์"

**ที่ปฏิเสธ:** Semgrep Cloud / `semgrep ci` (ต้องมี token และส่งผลออกนอก repo) · `p/secrets` (ซ้ำกับ gitleaks) ·
`--baseline-commit` (ทำให้ finding เดิมที่มีอยู่ไม่ถูกบังคับ — triage ครั้งแรกแก้ ERROR ทั้งหมดแทน)

**ผลที่ตามมา:** `.github/workflows/server.yml` (job `sast`), `.semgrepignore`, ทุก workflow (pin SHA) ·
`07_CICD_DEPLOY.md` §1 และ §2c · `CLAUDE.md` (CI/CD)

## Addendum 2026-10-13 — alerting → Discord + Gatus แทน Healthchecks.io (**Accepted** — เจ้าของรับรอง 2026-10-18)

**เหตุ:** รายงานเปรียบเทียบ DevOps ของรายวิชาชี้ว่าเรา "ไม่มี alerting" — dashboard มี แต่ไม่มีใครถูกเรียกเมื่อของพัง ·
heartbeat Healthchecks.io (PR #596, 2026-10-04) ใช้บัญชีที่ไม่ใช่ของทีม (owner 2026-10-13) จึงต้องเลิก

**ข้อเสนอ (defaults ของ orchestrator — owner เปลี่ยนได้):**
* **Grafana alerting ในตัว** (provision จากไฟล์ `deploy/grafana/provisioning/alerting/pos-alerts.yml`) → **Discord webhook** ·
  **Alertmanager ยังปฏิเสธเหมือนเดิม** (service เพิ่ม + config อีกชุด สำหรับงานที่ Grafana ทำได้อยู่แล้ว)
* **Gatus** (`twinproduction/gatus` pin digest, amd64 + arm64, binary `GOAMD64=v1` ตรวจใน CI) เฝ้า HTTP/TCP ของสแต็ก + อายุใบ TLS →
  Discord · ใช้ได้ทั้ง `mob04` (amd64 `qemu64`) และ Pi 5 (arm64) · 64m
* **Healthchecks.io ปลด** — script/test/cron ถูกลบ (`provision.yml` ลบ cron + ไฟล์บน VM)
* **ข้อจำกัดที่ยอมรับ (ไม่ได้อ้างว่าแก้แล้ว):** ทุกตัวเฝ้ารันบนเครื่องเดียวกับที่มันเฝ้า — **เครื่องดับทั้งเครื่อง ไม่มีใครรู้** จนกว่าจะมีเครื่องที่สอง
  (Pi 5) เฝ้าข้ามเครื่อง
* **egress:** webhook ต้องออกผ่าน FortiGate ของคณะไป `discord.com` — owner ตรวจด้วย `curl -v https://discord.com/api/v10/gateway`
  ก่อนเปิด (issuer ต้องไม่ใช่ FortiGate) · **payload มีแค่ชื่อ rule/endpoint, ชื่อ container และ summary — ไม่มีข้อมูล tenant/ลูกค้า/บิล**
* webhook เป็นความลับใน `/opt/pos/.env` (ผ่าน `DEMO_ENV_FILE`) เท่านั้น · ไม่ตั้ง = placeholder ส่งไม่ถึงใคร + `provision.yml` เตือน
  (เงียบแต่ซื่อสัตย์ — กฎเดียวกับ offsite backup ที่ยังไม่ตั้ง)

**ผลที่ตามมา:** `deploy/compose/monitoring.yml` (service `gatus`, node-exporter textfile collector, env ของ Grafana) ·
`deploy/gatus/` + `deploy/gatus-ca/` · `deploy/prometheus/prometheus.yml` (job `gatus`) · `deploy/scripts/backup-db.sh`
(gauge `pos_backup_last_success_timestamp_seconds`) · `deploy/ansible/{deploy,provision}.yml` ·
`deploy/scripts/test/monitoring-alerting.test.sh` (CI `nginx-check`) · `07_CICD_DEPLOY.md` §10.5 (ขั้นตอนบน `mob04`) ·
RAM monitoring 832m → 896m

## Addendum 2026-12-29 — image ที่เราไม่ได้ build: scan แล้วบอกเหตุผล ไม่ใช่ซ่อน

**เหตุ:** Trivy ดูแค่ image ของเราเอง · nginx 1.30.6 ที่หน้าร้านรันมีช่องโหว่ที่ตั้งค่าของเราเข้าเงื่อนไข (HTTP/2, TLS 1.3) และไม่มีด่านไหนบอก

**การตัดสินใจ:**
* job `image-scan` (`deploy/scripts/scan-images.sh`) ดูทุก image ที่ pin ใน compose ทั้งสองไฟล์ เฉพาะทางไป `main` และทุกอาทิตย์
* **image ของเราเอง: กฎเดิม** — ไม่มี `.trivyignore` ไม่มีข้อยกเว้น แก้ที่ image
* **image ของคนอื่น:** เราแก้ package ข้างในไม่ได้ ได้แค่รอ build ใหม่ ถ้าแดงทุกอาทิตย์จะไม่มีใครดู · จึงผ่านได้ด้วย
  `deploy/image-findings.txt` ซึ่งทุกบรรทัดต้องมี **เหตุผลว่าทำไมมาไม่ถึงเรา** และ **วันที่ต้องกลับมาดู** · CRITICAL ระบุทีละ CVE ·
  nginx (ตัวเดียวที่เครือข่ายเข้าถึง) ไม่มี `*`
* วันที่ที่เลยแล้วแดงเฉพาะใน `weekly.yml` — ปฏิทินต้องไม่หยุดการปล่อยของร้าน
